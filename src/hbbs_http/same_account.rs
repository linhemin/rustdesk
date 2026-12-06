use hbb_common::{
    config::{Config, LocalConfig},
    log,
    tokio::time::{timeout, Duration},
};
use serde_json::{json, Value};

const SAME_ACCOUNT_HTTP_TIMEOUT_SECS: u64 = 3;

fn normalize_api_base(api_server: &str) -> Option<String> {
    let trimmed = api_server.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        return None;
    }
    Some(trimmed.to_owned())
}

fn parse_grant_response(status: u16, body: &str) -> Option<String> {
    if status != 200 {
        return None;
    }
    let val: Value = serde_json::from_str(body).ok()?;
    if val.get("allowed").and_then(Value::as_bool) != Some(true) {
        return None;
    }
    let token = val
        .get("grant_token")
        .and_then(Value::as_str)?
        .trim();
    if token.is_empty() {
        return None;
    }
    Some(token.to_owned())
}

fn parse_verify_response(
    status: u16,
    body: &str,
    expected_peer_id: &str,
    expected_controller_id: &str,
) -> bool {
    if status != 200 {
        return false;
    }
    let Ok(val) = serde_json::from_str::<Value>(body) else {
        return false;
    };
    if val.get("valid").and_then(Value::as_bool) != Some(true) {
        return false;
    }
    let target_peer_id = val
        .get("target_peer_id")
        .and_then(Value::as_str)
        .unwrap_or("");
    if target_peer_id != expected_peer_id {
        return false;
    }
    let resp_controller = val
        .get("controller_id")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim();
    if !resp_controller.is_empty()
        && !expected_controller_id.trim().is_empty()
        && resp_controller != expected_controller_id.trim()
    {
        return false;
    }
    true
}

/// Request a short-lived one-time same-account passwordless grant token from hbbs
/// for connecting to `peer_id` without prompting for a password.
pub async fn request_same_account_grant(peer_id: &str) -> Option<String> {
    let target = peer_id.trim();
    if target.is_empty() || crate::common::is_direct_ip_access(target) {
        return None;
    }
    let token = LocalConfig::get_option("access_token");
    if token.trim().is_empty() {
        return None;
    }
    let api_base = normalize_api_base(&crate::ui_interface::get_api_server())?;
    let url = format!("{api_base}/api/auth/same-account-grant");
    let body = json!({
        "peer_id": target,
        "my_id": Config::get_id(),
    })
    .to_string();
    let header = format!("Authorization: Bearer {}", token.trim());
    match timeout(
        Duration::from_secs(SAME_ACCOUNT_HTTP_TIMEOUT_SECS),
        crate::post_request_with_status(url, body, &header),
    )
    .await
    {
        Ok(Ok((status, resp_body))) => parse_grant_response(status, &resp_body),
        Ok(Err(err)) => {
            log::debug!("same-account grant request failed for {target}: {err}");
            None
        }
        Err(_) => {
            log::debug!("same-account grant request timed out for {target}");
            None
        }
    }
}

/// Verify and consume a one-time same-account grant token on the controlled host.
pub async fn verify_same_account_grant(grant_token: &str, controller_id: &str) -> bool {
    let grant = grant_token.trim();
    if grant.is_empty() {
        return false;
    }
    let peer_id = Config::get_id();
    if peer_id.trim().is_empty() {
        return false;
    }
    let Some(api_base) = normalize_api_base(&crate::common::get_api_server(
        Config::get_option("api-server"),
        Config::get_option("custom-rendezvous-server"),
    )) else {
        return false;
    };
    let url = format!("{api_base}/api/auth/same-account-verify");
    let peer_uuid = crate::encode64(hbb_common::get_uuid());
    let body = json!({
        "grant_token": grant,
        "peer_id": peer_id,
        "peer_uuid": peer_uuid,
    })
    .to_string();
    let token = LocalConfig::get_option("access_token");
    let header = if token.trim().is_empty() {
        String::new()
    } else {
        format!("Authorization: Bearer {}", token.trim())
    };
    match timeout(
        Duration::from_secs(SAME_ACCOUNT_HTTP_TIMEOUT_SECS),
        crate::post_request_with_status(url, body, &header),
    )
    .await
    {
        Ok(Ok((status, resp_body))) => {
            parse_verify_response(status, &resp_body, &peer_id, controller_id)
        }
        Ok(Err(err)) => {
            log::warn!("same-account grant verify failed: {err}");
            false
        }
        Err(_) => {
            log::warn!("same-account grant verify timed out");
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grant_response_parsing() {
        assert_eq!(
            parse_grant_response(
                200,
                r#"{"allowed":true,"grant_token":"tok_abc123","expires_in":60}"#,
            ),
            Some("tok_abc123".to_owned())
        );
        assert_eq!(
            parse_grant_response(
                403,
                r#"{"allowed":false,"error":"Not same account"}"#,
            ),
            None
        );
        assert_eq!(
            parse_grant_response(200, r#"{"allowed":true,"grant_token":"   "}"#),
            None
        );
        assert_eq!(
            parse_grant_response(404, "Not Found"),
            None
        );
    }

    #[test]
    fn verify_response_parsing() {
        let valid_body = r#"{
            "valid": true,
            "user_guid": "u1",
            "user_name": "alice",
            "controller_id": "111222333",
            "target_peer_id": "444555666"
        }"#;
        assert!(parse_verify_response(200, valid_body, "444555666", "111222333"));
        assert!(!parse_verify_response(200, valid_body, "999999999", "111222333"));
        assert!(!parse_verify_response(200, valid_body, "444555666", "888888888"));
        assert!(!parse_verify_response(
            403,
            r#"{"valid":false,"error":"Invalid or expired grant token"}"#,
            "444555666",
            "111222333",
        ));
    }
}
