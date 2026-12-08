# Control this device from a browser

The desktop RustDesk service can serve a browser viewer on the controlled device. Open
the device's address in a browser. The viewer connects to that device's current
desktop and uses the same incoming connection settings as a native RustDesk client.

- In **Password** mode, use an enabled permanent or one-time password.
- In **Click** mode, request approval and have someone at the device accept.
- In **Password or click** mode, either method can authorize the connection.
- If RustDesk requires a verification code, the viewer also prompts for it.

The viewer supports the current display, pointer, scroll, and keyboard. The page
and its WebSocket use a single TCP port. WebRTC and QUIC are not used by this viewer.

## Enable and configure the listener

The listener is off by default. On an installed desktop, set the options using
RustDesk's existing `--option` command from an administrative shell. For example:

```sh
rustdesk --option web-access-bind 192.168.1.20:8443
rustdesk --option web-access-cert-names 192.168.1.20,desktop.example.net
rustdesk --option web-access-mode https
```

Use the corresponding keys in the RustDesk service's `RustDesk2.toml` `[options]`
table if configuring the file directly. Stop RustDesk before editing this file
and start it afterwards. Configuration belongs to the account running the
controlled-device service.

| Option | Value |
| --- | --- |
| `web-access-mode` | `off`, `http`, or `https`. |
| `web-access-bind` | Local IP and port. Defaults to `0.0.0.0:8443`. For IPv6, use brackets, e.g. `[::]:8443`. |
| `web-access-cert` | Absolute path to a PEM certificate chain for HTTPS. Put the server certificate first. |
| `web-access-key` | Absolute path to the matching unencrypted PEM private key, readable by the RustDesk service. |
| `web-access-cert-names` | Comma-separated DNS names and IP addresses for generated certificates. Plain HTTP also uses this list to allow configured DNS names in addition to localhost and IP addresses. |

### Software-generated HTTPS certificate

Leave both certificate paths empty. RustDesk creates a self-signed certificate and
keeps it across restarts. It covers localhost, loopback addresses, a specific bind
address if configured, and the names listed in `web-access-cert-names`. The TLS
identity path is logged the first time it is generated and is stored alongside the
service's configuration as `web-access-*.pem`.

To trust this identity on a viewing device, export only the public certificate,
for example with `openssl x509 -in web-access-<id>.pem -out rustdesk-web.crt`,
then use the browser or operating system's certificate trust settings. Keep the
original PEM file private because it also contains the private key.

### Bring your own HTTPS certificate

Set both certificate paths before enabling HTTPS. The hostname or IP in the URL
must match the certificate, and the viewer's browser must trust its issuer. Toggle
the listener off and back to HTTPS after replacing files at the same paths.

### Plain HTTP

Set `web-access-mode` to `http` and open `http://DEVICE:8443/`.
Both the page and its WebSocket are unencrypted. Anyone who can observe or modify
the connection can read passwords, view the screen, or alter input. Use this mode
only on a trusted test network. Choose HTTPS for public access.

The local address must be reachable from the viewer. Use the device's LAN or
virtual-network address on those networks. Public connections require a reachable
public endpoint or an inbound tunnel. With a reverse proxy, pass through the
original Host and WebSocket upgrade headers. Prefer TCP passthrough for HTTPS so
the device remains the TLS endpoint and the external scheme matches its origin check.

## Tests

Run `cargo test --locked --lib web_access::` with the project's desktop build
dependencies. These tests exercise the HTTP/WS listener and both HTTPS/WSS
certificate modes against the native authentication entry point.

The Linux desktop test uses an isolated X11 display without a window manager. It
starts a temporary connection-manager endpoint and exercises the native password
and local approval paths. From a logged-in Linux desktop, run it by itself on an
isolated Xvfb display:

```sh
xvfb-run -a env RUSTDESK_FORCED_DISPLAY_SERVER=x11 XDG_SESSION_TYPE=x11 \
  cargo test --locked --lib browser_session_uses_native_passwords_and_click_approval -- --ignored
```

In an isolated container without a desktop login, RustDesk can classify a
missing seat user as a pre-login screen and delay starting the connection
manager. For this test, put a user-owned `getent` wrapper ahead of the system
utility in the test process's `PATH`. Have it translate an unqualified
`getent passwd` lookup to `/usr/bin/getent passwd "$(id -un)"` and forward
other arguments unchanged. This simulates the logged-in user for the test.
