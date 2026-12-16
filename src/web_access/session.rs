use crate::{
    client::{
        LoginConfigHandler, LOGIN_MSG_2FA_WRONG, LOGIN_MSG_NO_PASSWORD_ACCESS,
        LOGIN_MSG_PASSWORD_EMPTY, LOGIN_MSG_PASSWORD_WRONG, REQUIRE_2FA,
    },
    common::input::{
        MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_WHEEL, MOUSE_TYPE_DOWN,
        MOUSE_TYPE_MOVE, MOUSE_TYPE_UP, MOUSE_TYPE_WHEEL,
    },
    server::{self, ConnectionMeta, ServerPtr},
};
use base::message_proto::{
    key_event, login_response, message, misc, option_message::BoolOption,
    supported_decoding::PreferCodec, Auth2FA, ControlKey, DisplayInfo, Hash, ImageQuality,
    KeyEvent, LoginRequest, Message, Misc, MouseEvent, OptionMessage, SupportedDecoding,
    VideoFrame,
};
use hbb_common::{
    anyhow::anyhow,
    bytes::Bytes,
    config::Config,
    futures_util::{SinkExt, StreamExt},
    password_security::{self, ApproveMode},
    protobuf::{Enum, Message as _},
    tcp::FramedStream,
    tokio::{
        self,
        io::{AsyncRead, AsyncWrite},
        sync::{mpsc, watch},
        time::{sleep_until, timeout, Instant as TokioInstant},
    },
    ResultType, Stream,
};
use scrap::{codec::Decoder, CodecFormat, ImageFormat, ImageRgb, ImageTexture};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    net::SocketAddr,
    time::{Duration, Instant},
};
use tokio_tungstenite::{tungstenite::Message as WsMessage, WebSocketStream};

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Command {
    Connect {
        password: Option<String>,
    },
    TwoFactor {
        code: String,
    },
    Mouse {
        event: MouseAction,
        button: Option<u8>,
        x: f64,
        y: f64,
    },
    Key {
        key: String,
        down: bool,
        modifiers: Vec<i32>,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum MouseAction {
    Move,
    Down,
    Up,
    Wheel,
}

pub(super) async fn serve<S: AsyncRead + AsyncWrite + Unpin>(
    mut socket: WebSocketStream<S>,
    server: ServerPtr,
    local: SocketAddr,
    peer: SocketAddr,
) -> ResultType<()> {
    let (client, controlled) = tokio::io::duplex(128 * 1024);
    let controlled = Stream::Tcp(FramedStream::from(controlled, local));
    let mut native = Stream::Tcp(FramedStream::from(client, local));
    tokio::spawn(async move {
        if let Err(err) = server::create_tcp_connection(
            server,
            controlled,
            peer,
            false,
            ConnectionMeta::default(),
        )
        .await
        {
            hbb_common::log::trace!("Web access native session from {peer}: {err}");
        }
    });
    exchange(&mut socket, &mut native, peer).await
}

async fn exchange<S: AsyncRead + AsyncWrite + Unpin>(
    socket: &mut WebSocketStream<S>,
    native: &mut Stream,
    peer: SocketAddr,
) -> ResultType<()> {
    let hash = timeout(Duration::from_secs(10), native.next())
        .await?
        .ok_or_else(|| anyhow!("RustDesk closed before login"))??;
    let message = Message::parse_from_bytes(&hash)?;
    let Some(message::Union::Hash(hash)) = message.union else {
        return Err(anyhow!("RustDesk login challenge unavailable"));
    };
    let session = hbb_common::sodiumoxide::randombytes::randombytes(8);
    let session_id = u64::from_le_bytes(session.as_slice().try_into()?);
    let (video_tx, video_rx) = mpsc::channel(2);
    let (frames_tx, mut frames) = watch::channel(None::<Bytes>);
    let mut frames_tx = Some(frames_tx);
    let mut video_rx = Some(video_rx);
    let mut desktop = None;
    let mut first_frame_refresh = None;
    let mut waiting_for_2fa = false;
    let mode = password_security::approve_mode();
    send_json(socket, serde_json::json!({
        "status": "ready",
        "can_request_approval": mode != ApproveMode::Password,
        "can_use_password": mode != ApproveMode::Click
            || crate::get_builtin_option(base::config::keys::OPTION_ALLOW_LOGON_SCREEN_PASSWORD) == "Y",
    })).await?;
    loop {
        tokio::select! {
            incoming = socket.next() => {
                match incoming.transpose()? {
                    Some(WsMessage::Text(text)) => {
                        let Ok(command) = serde_json::from_str::<Command>(&text) else { continue };
                        match command {
                            Command::Connect { password } if desktop.is_none() && !waiting_for_2fa => {
                                let password = password.as_deref().filter(|password| !password.is_empty());
                                if password.is_none() && password_security::approve_mode() == ApproveMode::Password {
                                    send_status(socket, "password", "This device requires a password.").await?;
                                    continue;
                                }
                                let request = login_request(&hash, session_id, peer, password);
                                let mut message = Message::new();
                                message.set_login_request(request);
                                native.send(&message).await?;
                                send_status(socket, "waiting", "").await?;
                            }
                            Command::TwoFactor { code } if waiting_for_2fa && code.len() == 6 && code.bytes().all(|b| b.is_ascii_digit()) => {
                                let mut message = Message::new();
                                message.set_auth_2fa(Auth2FA { code, ..Default::default() });
                                native.send(&message).await?;
                            }
                            Command::Mouse { event, button, x, y } => {
                                if let Some(display) = desktop.as_ref() {
                                    if let Some(mouse) = mouse_event(display, event, button, x, y) {
                                        let mut message = Message::new();
                                        message.set_mouse_event(mouse);
                                        native.send(&message).await?;
                                    }
                                }
                            }
                            Command::Key { key, down, modifiers } if desktop.is_some() => {
                                if let Some(key) = key_event(&key, down, modifiers) {
                                    let mut message = Message::new();
                                    message.set_key_event(key);
                                    native.send(&message).await?;
                                }
                            }
                            _ => {}
                        }
                    }
                    Some(WsMessage::Ping(_)) => timeout(Duration::from_secs(10), socket.flush()).await??,
                    Some(WsMessage::Close(_)) => {
                        timeout(Duration::from_secs(10), socket.flush()).await??;
                        break;
                    }
                    None => break,
                    _ => {}
                }
            }
            incoming = native.next() => {
                let Some(incoming) = incoming else { break };
                match Message::parse_from_bytes(&incoming?)?.union {
                    Some(message::Union::LoginResponse(response)) => match response.union {
                        Some(login_response::Union::PeerInfo(info)) => {
                            let display = info.displays.get(info.current_display as usize)
                                .filter(|display| display.width > 0 && display.height > 0)
                                .ok_or_else(|| anyhow!("RustDesk did not report a desktop display"))?;
                            desktop = Some(display.clone());
                            waiting_for_2fa = false;
                            if let (Some(rx), Some(tx)) = (video_rx.take(), frames_tx.take()) {
                                tokio::task::spawn_blocking(move || decode_video(rx, tx));
                                if !info.windows_sessions.sessions.is_empty() {
                                    let mut misc = Misc::new();
                                    misc.set_selected_sid(info.windows_sessions.current_sid);
                                    let mut message = Message::new();
                                    message.set_misc(misc);
                                    native.send(&message).await?;
                                }
                                // A new viewer on a static display can miss the last keyframe.
                                first_frame_refresh = Some((TokioInstant::now() + Duration::from_secs(3), info.current_display as usize));
                            }
                            send_status(socket, "connected", "").await?;
                        }
                        Some(login_response::Union::Error(error)) => {
                            let status = match error.as_str() {
                                REQUIRE_2FA | LOGIN_MSG_2FA_WRONG => {
                                    waiting_for_2fa = true;
                                    "two_factor"
                                }
                                LOGIN_MSG_NO_PASSWORD_ACCESS => "approval_only",
                                LOGIN_MSG_PASSWORD_EMPTY | LOGIN_MSG_PASSWORD_WRONG => "password",
                                _ => "error",
                            };
                            send_status(socket, status, &error).await?;
                        }
                        _ => {}
                    },
                    Some(message::Union::VideoFrame(frame)) if desktop.is_some() => {
                        video_tx.send(frame).await.map_err(|_| anyhow!("Desktop video decoder closed"))?;
                    }
                    Some(message::Union::TestDelay(delay)) if !delay.from_client => {
                        let mut reply = Message::new();
                        reply.set_test_delay(delay);
                        native.send(&reply).await?;
                    }
                    Some(message::Union::Misc(message)) => match message.union {
                        Some(misc::Union::SwitchDisplay(display)) if desktop.is_some() => {
                            desktop = Some(DisplayInfo {
                                x: display.x, y: display.y, width: display.width, height: display.height,
                                ..Default::default()
                            });
                        }
                        Some(misc::Union::CloseReason(reason)) => {
                            send_status(socket, "error", &reason).await?;
                            break;
                        }
                        _ => {}
                    },
                    _ => {}
                }
            }
            _ = async {
                if let Some((deadline, _)) = first_frame_refresh {
                    sleep_until(deadline).await;
                }
            }, if first_frame_refresh.is_some() => {
                if let Some((_, display)) = first_frame_refresh.take() {
                    native.send(&LoginConfigHandler::refresh_display(display)).await?;
                }
            }
            Ok(()) = frames.changed(), if desktop.is_some() => {
                let frame = frames.borrow_and_update().clone();
                if let Some(frame) = frame {
                    first_frame_refresh = None;
                    timeout(Duration::from_secs(10), socket.send(WsMessage::Binary(frame))).await??;
                }
            }
        }
    }
    Ok(())
}

async fn send_status<S: AsyncRead + AsyncWrite + Unpin>(
    socket: &mut WebSocketStream<S>,
    status: &str,
    message: &str,
) -> ResultType<()> {
    send_json(
        socket,
        serde_json::json!({ "status": status, "message": message }),
    )
    .await
}

async fn send_json<S: AsyncRead + AsyncWrite + Unpin>(
    socket: &mut WebSocketStream<S>,
    value: serde_json::Value,
) -> ResultType<()> {
    timeout(
        Duration::from_secs(10),
        socket.send(WsMessage::Text(value.to_string().into())),
    )
    .await??;
    Ok(())
}

fn login_request(
    hash: &Hash,
    session_id: u64,
    peer: SocketAddr,
    password: Option<&str>,
) -> LoginRequest {
    let password = password
        .filter(|password| !password.is_empty())
        .map(|password| {
            let salted = Sha256::new()
                .chain_update(password)
                .chain_update(&hash.salt)
                .finalize();
            Sha256::new()
                .chain_update(salted)
                .chain_update(&hash.challenge)
                .finalize()
                .to_vec()
        })
        .unwrap_or_default();
    LoginRequest {
        username: Config::get_id(),
        my_id: format!("web-{session_id:016x}"),
        my_name: format!("Web browser ({})", peer.ip()),
        my_platform: "Web".into(),
        password: password.into(),
        session_id,
        version: crate::VERSION.into(),
        option: Some(OptionMessage {
            disable_audio: BoolOption::Yes.into(),
            disable_clipboard: BoolOption::Yes.into(),
            enable_file_transfer: BoolOption::No.into(),
            image_quality: ImageQuality::Balanced.into(),
            custom_fps: 15,
            supported_decoding: Some(SupportedDecoding {
                ability_vp8: 1,
                ability_vp9: 1,
                prefer: PreferCodec::VP8.into(),
                ..Default::default()
            })
            .into(),
            ..Default::default()
        })
        .into(),
        ..Default::default()
    }
}

fn decode_video(mut queue: mpsc::Receiver<VideoFrame>, frames: watch::Sender<Option<Bytes>>) {
    let mut decoder = None;
    let mut format = CodecFormat::Unknown;
    let mut rgb = ImageRgb::new(ImageFormat::Raw, 1);
    let mut texture = ImageTexture::default();
    let mut chroma = None;
    let mut last = None;
    while let Some(frame) = queue.blocking_recv() {
        let Some(frame) = frame.union else { continue };
        let next = CodecFormat::from(&frame);
        if next != format {
            decoder = Some(Decoder::with_backend(next, None, true));
            format = next;
        }
        let Some(decoder) = decoder.as_mut() else {
            continue;
        };
        match decoder.handle_video_frame(&frame, &mut rgb, &mut texture, &mut false, &mut chroma) {
            Ok(true) => {}
            Ok(false) => continue,
            Err(err) => {
                hbb_common::log::trace!("Web access video decode: {err}");
                continue;
            }
        }
        if last.is_some_and(|last: Instant| last.elapsed() < Duration::from_millis(65)) {
            continue;
        }
        last = Some(Instant::now());
        if rgb.raw.len() != rgb.w.saturating_mul(rgb.h).saturating_mul(3)
            || rgb.w == 0
            || rgb.h == 0
        {
            continue;
        }
        let mut jpeg = Vec::new();
        if let Err(err) = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut jpeg, 75).encode(
            &rgb.raw,
            rgb.w as u32,
            rgb.h as u32,
            image::ColorType::Rgb8,
        ) {
            hbb_common::log::trace!("Web access JPEG encode: {err}");
            continue;
        }
        if frames.send(Some(jpeg.into())).is_err() {
            break;
        }
    }
}

fn mouse_event(
    display: &DisplayInfo,
    event: MouseAction,
    button: Option<u8>,
    x: f64,
    y: f64,
) -> Option<MouseEvent> {
    let button = match button {
        Some(0) => MOUSE_BUTTON_LEFT,
        Some(1) => MOUSE_BUTTON_WHEEL,
        Some(2) => MOUSE_BUTTON_RIGHT,
        _ => 0,
    };
    let mask = match event {
        MouseAction::Move => MOUSE_TYPE_MOVE,
        MouseAction::Down if button != 0 => MOUSE_TYPE_DOWN | (button << 3),
        MouseAction::Up if button != 0 => MOUSE_TYPE_UP | (button << 3),
        MouseAction::Wheel => MOUSE_TYPE_WHEEL,
        _ => return None,
    };
    let (x, y) = if mask == MOUSE_TYPE_WHEEL {
        (
            x.signum() as i32 * i32::from(x != 0.0),
            y.signum() as i32 * i32::from(y != 0.0),
        )
    } else {
        let w = display.width.saturating_sub(1).max(0);
        let h = display.height.saturating_sub(1).max(0);
        (
            display
                .x
                .saturating_add((x.clamp(0.0, 1.0) * f64::from(w)).round() as i32),
            display
                .y
                .saturating_add((y.clamp(0.0, 1.0) * f64::from(h)).round() as i32),
        )
    };
    Some(MouseEvent {
        mask,
        x,
        y,
        ..Default::default()
    })
}

fn key_event(key: &str, down: bool, modifiers: Vec<i32>) -> Option<KeyEvent> {
    use ControlKey::*;
    const MODIFIERS: [ControlKey; 4] = [Shift, Control, Alt, Meta];
    let modifiers = modifiers
        .into_iter()
        .take(4)
        .filter_map(ControlKey::from_i32)
        .filter(|key| MODIFIERS.contains(key))
        .map(Into::into)
        .collect();
    let control = match key {
        "Alt" => Alt,
        "Backspace" => Backspace,
        "CapsLock" => CapsLock,
        "Control" => Control,
        "Delete" => Delete,
        "ArrowDown" => DownArrow,
        "End" => End,
        "Escape" => Escape,
        "Home" => Home,
        "Insert" => Insert,
        "ArrowLeft" => LeftArrow,
        "Meta" => Meta,
        "PageDown" => PageDown,
        "PageUp" => PageUp,
        "Enter" => Return,
        "ArrowRight" => RightArrow,
        "Shift" => Shift,
        " " => Space,
        "Tab" => Tab,
        "ArrowUp" => UpArrow,
        "F1" => F1,
        "F2" => F2,
        "F3" => F3,
        "F4" => F4,
        "F5" => F5,
        "F6" => F6,
        "F7" => F7,
        "F8" => F8,
        "F9" => F9,
        "F10" => F10,
        "F11" => F11,
        "F12" => F12,
        _ => {
            let mut chars = key.chars();
            let chr = chars.next()?;
            if chars.next().is_some() || chr.is_control() {
                return None;
            }
            let mut event = KeyEvent {
                down,
                modifiers,
                ..Default::default()
            };
            if chr.is_ascii() {
                event.set_chr(chr as u32);
            } else if down {
                event.set_unicode(chr as u32);
            } else {
                return None;
            }
            return Some(event);
        }
    };
    Some(KeyEvent {
        down,
        modifiers,
        union: Some(key_event::Union::ControlKey(control.into())),
        ..Default::default()
    })
}
