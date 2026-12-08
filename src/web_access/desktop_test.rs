use super::*;
use crate::ipc;
use hbb_common::{
    config::APP_NAME,
    futures_util::{SinkExt, StreamExt},
    password_security,
    tokio::sync::Notify,
};
use tokio_tungstenite::tungstenite::{client::IntoClientRequest, Message};

#[tokio::test(flavor = "multi_thread")]
#[ignore = "requires an isolated Linux X11 display and XDG_CONFIG_HOME"]
async fn browser_session_uses_native_passwords_and_click_approval() -> ResultType<()> {
    hbb_common::init_log(false, "");
    hbb_common::sodiumoxide::init().map_err(|_| hbb_common::anyhow::anyhow!("sodium init"))?;
    let directory = tempfile::tempdir()?;
    std::env::set_var("XDG_CONFIG_HOME", directory.path());
    *APP_NAME.write().unwrap() = format!("RustDeskWebTest{}", std::process::id());
    assert!(Config::set_permanent_password("web-test-permanent"));
    let click = Arc::new(Notify::new());
    let mut cm = ipc::new_listener("_cm").await?;
    let cm_task = tokio::spawn({
        let click = click.clone();
        async move {
            while let Some(Ok(conn)) = cm.next().await {
                let click = click.clone();
                tokio::spawn(async move {
                    let mut conn = ipc::Connection::new(conn);
                    while let Ok(Some(event)) = conn.next().await {
                        if matches!(
                            event,
                            ipc::Data::Login {
                                authorized: false,
                                ..
                            }
                        ) && password_security::approve_mode()
                            == password_security::ApproveMode::Click
                        {
                            click.notified().await;
                            conn.send(&ipc::Data::Authorize).await?;
                        }
                    }
                    Ok::<_, hbb_common::anyhow::Error>(())
                });
            }
        }
    });
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let local = listener.local_addr()?;
    let listener = tokio::spawn(serve_listener(
        listener,
        local,
        None,
        Vec::new(),
        crate::server::new(),
    ));

    let result = timeout(Duration::from_secs(40), async {
        Config::set_option("approve-mode".into(), "password".into());
        Config::set_option(
            "verification-method".into(),
            "use-permanent-password".into(),
        );
        let mut socket = open(local).await?;
        await_status(&mut socket, "ready").await?;
        send_login(&mut socket, None).await?;
        assert_eq!(
            await_status(&mut socket, "password").await?,
            "This device requires a password."
        );
        send_login(&mut socket, Some("incorrect")).await?;
        assert_eq!(
            await_status(&mut socket, "password").await?,
            crate::client::LOGIN_MSG_PASSWORD_WRONG
        );
        send_login(&mut socket, Some("web-test-permanent")).await?;
        await_status(&mut socket, "connected").await?;
        let (width, height) = assert_jpeg(&mut socket).await?;
        socket
            .send(Message::Text(
                r#"{"type":"mouse","event":"move","x":0.25,"y":0.75}"#.into(),
            ))
            .await?;
        let expected = (
            (f64::from(width - 1) * 0.25).round() as i32,
            (f64::from(height - 1) * 0.75).round() as i32,
        );
        timeout(Duration::from_secs(5), async {
            while crate::get_cursor_pos() != Some(expected) {
                sleep(Duration::from_millis(20)).await;
            }
        })
        .await?;
        socket.close(None).await?;

        Config::set_option("approve-mode".into(), "password-click".into());
        Config::set_option(
            "verification-method".into(),
            "use-temporary-password".into(),
        );
        let mut socket = open(local).await?;
        await_status(&mut socket, "ready").await?;
        let password = password_security::temporary_password();
        send_login(&mut socket, Some(&password)).await?;
        await_status(&mut socket, "connected").await?;
        assert_jpeg(&mut socket).await?;
        socket.close(None).await?;

        Config::set_option("approve-mode".into(), "click".into());
        let mut socket = open(local).await?;
        await_status(&mut socket, "ready").await?;
        send_login(&mut socket, None).await?;
        await_status(&mut socket, "approval_only").await?;
        assert!(timeout(Duration::from_millis(300), socket.next())
            .await
            .is_err());
        click.notify_one();
        await_status(&mut socket, "connected").await?;
        assert_jpeg(&mut socket).await?;
        socket.close(None).await?;
        Ok::<_, hbb_common::anyhow::Error>(())
    })
    .await;
    listener.abort();
    cm_task.abort();
    result?
}

type LocalSocket = WebSocketStream<tokio::net::TcpStream>;

async fn open(address: SocketAddr) -> ResultType<LocalSocket> {
    let mut request = format!("ws://{address}/session").into_client_request()?;
    request.headers_mut().insert(
        header::ORIGIN,
        HeaderValue::from_str(&format!("http://{address}"))?,
    );
    let (socket, _) =
        tokio_tungstenite::client_async(request, tokio::net::TcpStream::connect(address).await?)
            .await?;
    Ok(socket)
}

async fn send_login(socket: &mut LocalSocket, password: Option<&str>) -> ResultType<()> {
    socket
        .send(Message::Text(
            serde_json::json!({ "type": "connect", "password": password })
                .to_string()
                .into(),
        ))
        .await?;
    Ok(())
}

async fn await_status(socket: &mut LocalSocket, expected: &str) -> ResultType<String> {
    timeout(Duration::from_secs(8), read_until_status(socket, expected))
        .await
        .map_err(|_| {
            hbb_common::anyhow::anyhow!("Timed out waiting for browser status {expected}")
        })?
}

async fn read_until_status(socket: &mut LocalSocket, expected: &str) -> ResultType<String> {
    while let Some(frame) = socket.next().await.transpose()? {
        match frame {
            Message::Text(status) => {
                let status: serde_json::Value = serde_json::from_str(status.as_str())?;
                if status["status"] == expected {
                    return Ok(status["message"].as_str().unwrap_or_default().to_owned());
                }
                if status["status"] == "error" {
                    bail!("Browser session error: {}", status["message"]);
                }
            }
            Message::Binary(_) => bail!("Got a video frame before status {expected}"),
            _ => {}
        }
    }
    bail!("Connection closed before status {expected}")
}

async fn assert_jpeg(socket: &mut LocalSocket) -> ResultType<(u32, u32)> {
    timeout(Duration::from_secs(8), read_first_jpeg(socket))
        .await
        .map_err(|_| hbb_common::anyhow::anyhow!("Timed out waiting for a desktop frame"))?
}

async fn read_first_jpeg(socket: &mut LocalSocket) -> ResultType<(u32, u32)> {
    while let Some(frame) = socket.next().await.transpose()? {
        if let Message::Binary(frame) = frame {
            let image = image::load_from_memory_with_format(&frame, image::ImageFormat::Jpeg)?;
            assert!(image.width() > 0 && image.height() > 0);
            return Ok((image.width(), image.height()));
        }
    }
    bail!("Connection closed before the first desktop frame")
}
