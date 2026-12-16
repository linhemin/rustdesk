use crate::server::ServerPtr;
use base::config::keys::{
    OPTION_WEB_ACCESS_BIND, OPTION_WEB_ACCESS_CERT, OPTION_WEB_ACCESS_CERT_NAMES,
    OPTION_WEB_ACCESS_KEY, OPTION_WEB_ACCESS_MODE,
};
use hbb_common::{
    bail,
    bytes::Bytes,
    config::{self, Config, Config2},
    log, throttled_log,
    tokio::{
        self,
        io::{AsyncRead, AsyncWrite},
        net::TcpListener,
        sync::Semaphore,
        task::{JoinHandle, JoinSet},
        time::{sleep, timeout},
    },
    ResultType,
};
use http_body_util::Full;
use hyper::{
    header::{self, HeaderValue},
    server::conn::http1,
    service::service_fn,
    upgrade, Method, Request, Response, StatusCode,
};
use hyper_util::rt::{TokioIo, TokioTimer};
use rcgen::{generate_simple_self_signed, CertifiedKey};
use std::{
    convert::Infallible,
    fs,
    future::ready,
    io::Write,
    net::{IpAddr, SocketAddr},
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
use tokio_rustls::{
    rustls::{
        self,
        pki_types::{pem::PemObject, CertificateDer, PrivateKeyDer},
    },
    TlsAcceptor,
};
use tokio_tungstenite::{
    tungstenite::{
        handshake::derive_accept_key,
        protocol::{Role, WebSocketConfig},
    },
    WebSocketStream,
};

mod session;

const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
const MAX_CONNECTIONS: usize = 32;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct Settings {
    mode: String,
    bind: String,
    cert: String,
    key: String,
    names: String,
}

impl Settings {
    fn read() -> Self {
        if config::is_outgoing_only()
            || config::option2bool("stop-service", &Config::get_option("stop-service"))
        {
            return Self::default();
        }
        let mode = Config::get_option(OPTION_WEB_ACCESS_MODE);
        if mode.is_empty() || mode == "off" {
            return Self::default();
        }
        Self {
            mode,
            bind: Config::get_option(OPTION_WEB_ACCESS_BIND),
            cert: Config::get_option(OPTION_WEB_ACCESS_CERT),
            key: Config::get_option(OPTION_WEB_ACCESS_KEY),
            names: Config::get_option(OPTION_WEB_ACCESS_CERT_NAMES),
        }
    }

    fn names(&self) -> impl Iterator<Item = &str> {
        self.names
            .split(',')
            .map(str::trim)
            .filter(|name| !name.is_empty())
    }

    fn tls(&self, config_dir: &Path, bind: SocketAddr) -> ResultType<Option<TlsAcceptor>> {
        let (cert, key) = match self.mode.as_str() {
            "http" => return Ok(None),
            "https" if !self.cert.is_empty() && !self.key.is_empty() => {
                (PathBuf::from(&self.cert), PathBuf::from(&self.key))
            }
            "https" if self.cert.is_empty() && self.key.is_empty() => {
                let mut names = vec![
                    "localhost".to_owned(),
                    "127.0.0.1".to_owned(),
                    "::1".to_owned(),
                ];
                if !bind.ip().is_unspecified() {
                    names.push(bind.ip().to_string());
                }
                names.extend(self.names().map(str::to_owned));
                names.sort_unstable();
                names.dedup();
                let path = generated_identity(config_dir, names)?;
                (path.clone(), path)
            }
            "https" => bail!("Set both web-access-cert and web-access-key, or leave both empty"),
            _ => bail!("web-access-mode must be off, http, or https"),
        };
        let certs = CertificateDer::pem_file_iter(&cert)?.collect::<Result<Vec<_>, _>>()?;
        let key = PrivateKeyDer::from_pem_file(&key)?;
        let config = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_no_client_auth()
        .with_single_cert(certs, key)?;
        Ok(Some(TlsAcceptor::from(Arc::new(config))))
    }
}

fn generated_identity(config_dir: &Path, names: Vec<String>) -> ResultType<PathBuf> {
    use sha2::{Digest, Sha256};

    let hash = Sha256::digest(names.join("\0"));
    let path = config_dir.join(format!("web-access-{}.pem", hex::encode(&hash[..12])));
    if path.try_exists()? {
        return Ok(path);
    }
    fs::create_dir_all(config_dir)?;
    let CertifiedKey { cert, key_pair } = generate_simple_self_signed(names)?;
    let mut file = tempfile::NamedTempFile::new_in(config_dir)?;
    file.write_all(cert.pem().as_bytes())?;
    file.write_all(key_pair.serialize_pem().as_bytes())?;
    match file.persist_noclobber(&path) {
        Ok(_) => log::info!("Generated web access TLS identity at {}", path.display()),
        Err(err) if err.error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(err) => return Err(err.error.into()),
    }
    Ok(path)
}

pub(super) async fn run(server: ServerPtr) {
    let mut current = Settings::default();
    let mut listener: Option<JoinHandle<()>> = None;
    loop {
        let settings = Settings::read();
        let stopped = listener.as_ref().is_some_and(JoinHandle::is_finished);
        if settings != current || stopped {
            if let Some(task) = listener.take() {
                task.abort();
                let _ = task.await;
            }
            current = settings.clone();
            if !settings.mode.is_empty() {
                let server = server.clone();
                listener = Some(tokio::spawn(async move {
                    if let Err(err) = listen(settings, server).await {
                        throttled_log!(Duration::from_secs(30), warn, "Web access listener: {err}");
                        sleep(Duration::from_secs(5)).await;
                    }
                }));
            }
        }
        sleep(Duration::from_secs(1)).await;
    }
}

async fn listen(settings: Settings, server: ServerPtr) -> ResultType<()> {
    let bind = if settings.bind.is_empty() {
        "0.0.0.0:8443"
    } else {
        &settings.bind
    }
    .parse::<SocketAddr>()?;
    let config = Config2::file();
    let directory = config
        .parent()
        .ok_or_else(|| hbb_common::anyhow::anyhow!("Missing config directory"))?
        .to_path_buf();
    let names = settings.names().map(str::to_owned).collect();
    let tls_settings = settings.clone();
    let tls = tokio::task::spawn_blocking(move || tls_settings.tls(&directory, bind)).await??;
    let listener = TcpListener::bind(bind).await?;
    let local = listener.local_addr()?;
    log::info!("{} web access listening on {local}", settings.mode);
    serve_listener(listener, local, tls, names, server).await
}

async fn serve_listener(
    listener: TcpListener,
    local: SocketAddr,
    tls: Option<TlsAcceptor>,
    names: Vec<String>,
    server: ServerPtr,
) -> ResultType<()> {
    let capacity = Arc::new(Semaphore::new(MAX_CONNECTIONS));
    let names = Arc::new(names);
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            Some(result) = connections.join_next(), if !connections.is_empty() => {
                if let Err(err) = result {
                    throttled_log!(Duration::from_secs(30), warn, "Web access connection task: {err}");
                }
            }
            incoming = listener.accept() => {
                let (socket, peer) = incoming?;
                let Ok(slot) = capacity.clone().try_acquire_owned() else { continue };
                let server = server.clone();
                let tls = tls.clone();
                let names = names.clone();
                connections.spawn(async move {
                    let _slot = slot;
                    let secure = tls.is_some();
                    let socket: Box<dyn BrowserIo> = match tls {
                        Some(tls) => match timeout(HANDSHAKE_TIMEOUT, tls.accept(socket)).await {
                            Ok(Ok(stream)) => Box::new(stream),
                            _ => return,
                        },
                        None => Box::new(socket),
                    };
                    let (upgrade_tx, mut upgrades) = tokio::sync::mpsc::channel(1);
                    let handler = service_fn(move |request| {
                        ready(Ok::<_, Infallible>(respond(request, secure, &names, &upgrade_tx)))
                    });
                    let mut http = http1::Builder::new();
                    http.timer(TokioTimer::new()).header_read_timeout(HANDSHAKE_TIMEOUT);
                    let connection = http.serve_connection(TokioIo::new(socket), handler).with_upgrades();
                    match timeout(HANDSHAKE_TIMEOUT, connection).await {
                        Ok(Ok(())) => {}
                        Ok(Err(err)) => {
                            log::trace!("Web access HTTP connection: {err}");
                            return;
                        }
                        Err(_) => return,
                    }
                    if let Ok(upgrade) = upgrades.try_recv() {
                        if let Ok(Ok(io)) = timeout(HANDSHAKE_TIMEOUT, upgrade).await {
                            let config = WebSocketConfig::default()
                                .max_message_size(Some(4096))
                                .max_frame_size(Some(4096));
                            let ws = WebSocketStream::from_raw_socket(TokioIo::new(io), Role::Server, Some(config)).await;
                            if let Err(err) = session::serve(ws, server, local, peer).await {
                                log::trace!("Web access session from {peer}: {err}");
                            }
                        }
                    }
                });
            }
        }
    }
}

trait BrowserIo: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> BrowserIo for T {}

fn respond<B>(
    mut request: Request<B>,
    secure: bool,
    names: &[String],
    upgrades: &tokio::sync::mpsc::Sender<upgrade::OnUpgrade>,
) -> Response<Full<Bytes>> {
    if request.method() != Method::GET {
        return response(StatusCode::METHOD_NOT_ALLOWED, "", b"");
    }
    let host = request
        .headers()
        .get(header::HOST)
        .and_then(|host| host.to_str().ok());
    // A cleartext DNS name must be configured locally to prevent a rebinding page
    // from becoming same-origin with the device listener.
    let Some(host) = host.filter(|host| valid_host(host, secure, names)) else {
        return response(StatusCode::FORBIDDEN, "", b"");
    };
    match request.uri().path() {
        "/" | "/web" | "/web/" => {
            let ws = if secure { "wss" } else { "ws" };
            let mut reply = response(
                StatusCode::OK,
                "text/html; charset=utf-8",
                include_bytes!("viewer.html"),
            );
            let policy = format!("default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self' {ws}://{host}; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
            if let Ok(policy) = HeaderValue::from_str(&policy) {
                reply
                    .headers_mut()
                    .insert(header::CONTENT_SECURITY_POLICY, policy);
            }
            reply
        }
        "/viewer.js" => response(
            StatusCode::OK,
            "text/javascript; charset=utf-8",
            include_bytes!("viewer.js"),
        ),
        "/viewer.css" => response(
            StatusCode::OK,
            "text/css; charset=utf-8",
            include_bytes!("viewer.css"),
        ),
        "/session" => {
            let headers = request.headers();
            let scheme = if secure { "https" } else { "http" };
            let origin_matches = headers
                .get(header::ORIGIN)
                .and_then(|origin| origin.to_str().ok())
                .is_some_and(|origin| origin.eq_ignore_ascii_case(&format!("{scheme}://{host}")));
            if !origin_matches {
                return response(StatusCode::FORBIDDEN, "", b"");
            }
            let Some(key) = headers
                .get(header::SEC_WEBSOCKET_KEY)
                .filter(|key| crate::decode64(key.as_bytes()).is_ok_and(|bytes| bytes.len() == 16))
            else {
                return response(StatusCode::BAD_REQUEST, "", b"");
            };
            let upgrade_requested = headers
                .get(header::UPGRADE)
                .is_some_and(|value| value.as_bytes().eq_ignore_ascii_case(b"websocket"))
                && headers
                    .get(header::SEC_WEBSOCKET_VERSION)
                    .is_some_and(|value| value == "13")
                && headers
                    .get_all(header::CONNECTION)
                    .iter()
                    .filter_map(|value| value.to_str().ok())
                    .any(|value| {
                        value
                            .split(',')
                            .any(|item| item.trim().eq_ignore_ascii_case("upgrade"))
                    });
            if !upgrade_requested {
                return response(StatusCode::BAD_REQUEST, "", b"");
            }
            let Ok(accept) = HeaderValue::from_str(&derive_accept_key(key.as_bytes())) else {
                return response(StatusCode::INTERNAL_SERVER_ERROR, "", b"");
            };
            if upgrades.try_send(upgrade::on(&mut request)).is_err() {
                return response(StatusCode::SERVICE_UNAVAILABLE, "", b"");
            }
            let mut reply = response(StatusCode::SWITCHING_PROTOCOLS, "", b"");
            reply
                .headers_mut()
                .insert(header::CONNECTION, HeaderValue::from_static("Upgrade"));
            reply
                .headers_mut()
                .insert(header::UPGRADE, HeaderValue::from_static("websocket"));
            reply
                .headers_mut()
                .insert(header::SEC_WEBSOCKET_ACCEPT, accept);
            reply
        }
        _ => response(StatusCode::NOT_FOUND, "", b""),
    }
}

fn valid_host(host: &str, secure: bool, names: &[String]) -> bool {
    let Ok(authority) = host.parse::<hyper::http::uri::Authority>() else {
        return false;
    };
    if !authority
        .as_str()
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || b".-:[]_".contains(&byte))
    {
        return false;
    }
    let host = authority.host().trim_end_matches('.');
    secure
        || host.eq_ignore_ascii_case("localhost")
        || host.trim_matches(['[', ']']).parse::<IpAddr>().is_ok()
        || names
            .iter()
            .any(|name| name.trim_end_matches('.').eq_ignore_ascii_case(host))
}

fn response(
    status: StatusCode,
    content_type: &'static str,
    body: &'static [u8],
) -> Response<Full<Bytes>> {
    let mut reply = Response::new(Full::new(Bytes::from_static(body)));
    *reply.status_mut() = status;
    let headers = reply.headers_mut();
    if status != StatusCode::SWITCHING_PROTOCOLS {
        headers.insert(header::CONNECTION, HeaderValue::from_static("close"));
    }
    if !content_type.is_empty() {
        headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    }
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; frame-ancestors 'none'"),
    );
    reply
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{
        futures_util::StreamExt,
        tokio::{
            io::{AsyncReadExt, AsyncWriteExt},
            net::TcpStream,
        },
    };
    use tokio_rustls::{rustls::pki_types::ServerName, TlsConnector};
    use tokio_tungstenite::tungstenite::{client::IntoClientRequest, Message};

    #[tokio::test]
    async fn serves_http_with_websocket_and_rejects_other_origins() -> ResultType<()> {
        check_endpoint(None, None).await
    }

    #[tokio::test]
    async fn serves_https_with_software_generated_identity() -> ResultType<()> {
        let directory = tempfile::tempdir()?;
        let settings = Settings {
            mode: "https".into(),
            ..Default::default()
        };
        let bind = SocketAddr::from(([127, 0, 0, 1], 0));
        let first = settings.tls(directory.path(), bind)?;
        let path = fs::read_dir(directory.path())?
            .next()
            .ok_or_else(|| hbb_common::anyhow::anyhow!("missing generated certificate"))??
            .path();
        let cert = CertificateDer::from_pem_file(&path)?;
        let second = settings.tls(directory.path(), bind)?;
        assert_eq!(fs::read_dir(directory.path())?.count(), 1);
        check_endpoint(first, Some(cert.clone())).await?;
        check_endpoint(second, Some(cert)).await
    }

    #[tokio::test]
    async fn serves_https_with_supplied_certificate_and_key() -> ResultType<()> {
        let directory = tempfile::tempdir()?;
        let cert_path = directory.path().join("custom-cert.pem");
        let key_path = directory.path().join("custom-key.pem");
        let CertifiedKey { cert, key_pair } =
            generate_simple_self_signed(vec!["localhost".into()])?;
        fs::write(&cert_path, cert.pem())?;
        fs::write(&key_path, key_pair.serialize_pem())?;
        let settings = Settings {
            mode: "https".into(),
            cert: cert_path.to_string_lossy().into_owned(),
            key: key_path.to_string_lossy().into_owned(),
            ..Default::default()
        };
        let bind = SocketAddr::from(([127, 0, 0, 1], 0));
        let only_cert = Settings {
            key: String::new(),
            ..settings.clone()
        };
        assert!(only_cert.tls(directory.path(), bind).is_err());
        check_endpoint(
            settings.tls(directory.path(), bind)?,
            Some(cert.der().clone()),
        )
        .await
    }

    async fn check_endpoint(
        tls: Option<TlsAcceptor>,
        cert: Option<CertificateDer<'static>>,
    ) -> ResultType<()> {
        let _ = hbb_common::sodiumoxide::init();
        let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
        let local = listener.local_addr()?;
        let secure = tls.is_some();
        let server = tokio::spawn(serve_listener(
            listener,
            local,
            tls,
            Vec::new(),
            crate::server::new(),
        ));
        let result = timeout(Duration::from_secs(10), async {
            let tls = cert.map(|cert| -> ResultType<TlsConnector> {
                let mut roots = rustls::RootCertStore::empty();
                roots.add(cert)?;
                let config = rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
                    .with_safe_default_protocol_versions()?
                    .with_root_certificates(roots)
                    .with_no_client_auth();
                Ok(TlsConnector::from(Arc::new(config)))
            }).transpose()?;
            let scheme = if secure { "https" } else { "http" };
            let mut http = connect(local, &tls).await?;
            http.write_all(format!("GET / HTTP/1.1\r\nHost: localhost:{}\r\nConnection: close\r\n\r\n", local.port()).as_bytes()).await?;
            let mut bytes = Vec::new();
            http.read_to_end(&mut bytes).await?;
            let body = std::str::from_utf8(&bytes)?;
            assert!(body.starts_with("HTTP/1.1 200"));
            assert!(body.contains("Remote desktop"));
            let ws_scheme = if secure { "wss" } else { "ws" };
            let mut request = format!("{ws_scheme}://localhost:{}/session", local.port()).into_client_request()?;
            request.headers_mut().insert(header::ORIGIN, HeaderValue::from_static("http://other.example"));
            let blocked = tokio_tungstenite::client_async(request, connect(local, &tls).await?).await;
            assert!(matches!(blocked, Err(tokio_tungstenite::tungstenite::Error::Http(response)) if response.status() == StatusCode::FORBIDDEN));
            let mut request = format!("{ws_scheme}://localhost:{}/session", local.port()).into_client_request()?;
            request.headers_mut().insert(header::ORIGIN, HeaderValue::from_str(&format!("{scheme}://localhost:{}", local.port()))?);
            let (mut session, response) = tokio_tungstenite::client_async(request, connect(local, &tls).await?).await?;
            assert_eq!(response.status(), StatusCode::SWITCHING_PROTOCOLS);
            let status = session.next().await.transpose()?.ok_or_else(|| hbb_common::anyhow::anyhow!("missing session status"))?;
            assert!(matches!(status, Message::Text(text) if text.contains("\"status\":\"ready\"")));
            session.close(None).await?;
            Ok::<_, hbb_common::anyhow::Error>(())
        }).await;
        server.abort();
        let _ = server.await;
        result?
    }

    async fn connect(
        address: SocketAddr,
        tls: &Option<TlsConnector>,
    ) -> ResultType<Box<dyn BrowserIo>> {
        let socket = TcpStream::connect(address).await?;
        match tls {
            Some(tls) => Ok(Box::new(
                tls.connect(ServerName::try_from("localhost")?, socket)
                    .await?,
            )),
            None => Ok(Box::new(socket)),
        }
    }
}

#[cfg(all(test, target_os = "linux"))]
mod desktop_test;
