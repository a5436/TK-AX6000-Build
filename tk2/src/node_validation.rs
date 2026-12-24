use serde_json::{json, Value};
use std::{io, process::Command};

fn validation_code(node: &Value) -> &'static str {
    let field = |name| node.get(name).and_then(Value::as_str).unwrap_or("");
    let protocol = if field("type") == "Socks" {
        "socks"
    } else {
        field("protocol")
    };
    if protocol.is_empty() {
        return "protocol";
    }
    if protocol.starts_with('_') {
        return "ok";
    }
    let address = field("address");
    if address.is_empty()
        || address
            .bytes()
            .any(|b| b.is_ascii_whitespace() || b.is_ascii_control() || b == b'/')
    {
        return "address";
    }
    let port = field("port").trim().parse::<f64>().unwrap_or(0.0);
    if !(1.0..=65535.0).contains(&port) || port.fract() != 0.0 {
        return "port";
    }
    if matches!(protocol, "vless" | "vmess") && field("uuid").is_empty() {
        return "user";
    }
    if protocol == "trojan" && field("password").is_empty() {
        return "password";
    }
    "ok"
}

pub fn validate_selection(id: &str) -> io::Result<&'static str> {
    let query = json!({"config":"passwall","type":"nodes"}).to_string();
    let result = Command::new("/bin/ubus")
        .args(["-S", "-t", "2", "call", "uci", "get", &query])
        .output()?;
    if !result.status.success() {
        return Err(io::Error::other("Could not read proxy nodes via UCI"));
    }
    let root: Value = serde_json::from_slice(&result.stdout)?;
    let nodes = root
        .get("values")
        .and_then(Value::as_object)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Missing UCI nodes"))?;
    Ok(nodes.get(id).map_or("missing", validation_code))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_supported_nodes_and_rejects_bad_fields() {
        assert_eq!(
            validation_code(&json!({"type":"Socks","address":"localhost","port":"1080"})),
            "ok"
        );
        assert_eq!(validation_code(&json!({"protocol":"_balancing"})), "ok");
        assert_eq!(
            validation_code(&json!({"protocol":"vless","address":"localhost","port":"443"})),
            "user"
        );
        assert_eq!(
            validation_code(&json!({"protocol":"trojan","address":"localhost","port":"443"})),
            "password"
        );
        assert_eq!(
            validation_code(&json!({"type":"Socks","address":"bad/path","port":"1080"})),
            "address"
        );
        assert_eq!(
            validation_code(&json!({"type":"Socks","address":"localhost","port":"65536"})),
            "port"
        );
    }
}
