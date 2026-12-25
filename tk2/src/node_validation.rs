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

fn read_nodes() -> io::Result<Value> {
    let query = json!({"config":"passwall","type":"nodes"}).to_string();
    let result = Command::new("/bin/ubus")
        .args(["-S", "-t", "2", "call", "uci", "get", &query])
        .output()?;
    if !result.status.success() {
        return Err(io::Error::other("Could not read proxy nodes via UCI"));
    }
    Ok(serde_json::from_slice(&result.stdout)?)
}

fn nodes_from(root: &Value) -> io::Result<&serde_json::Map<String, Value>> {
    root.get("values")
        .and_then(Value::as_object)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Missing UCI nodes"))
}

fn inventory_from(root: &Value) -> io::Result<Value> {
    let available = nodes_from(root)?;
    let mut records: Vec<_> = available
        .iter()
        .map(|(id, node)| {
            let field = |key| node.get(key).and_then(Value::as_str).unwrap_or("");
            let label = field("remarks").trim();
            let label = if label.is_empty() { id } else { label };
            let protocol = if field("type") == "Socks" {
                "socks"
            } else {
                field("protocol")
            };
            let selectable = validation_code(node) == "ok";
            let relay = selectable
                && field("passwall_smart") != "1"
                && !field("type").is_empty()
                && !matches!(protocol, "socks" | "http")
                && !protocol.starts_with('_');
            (label, id, protocol, selectable, relay)
        })
        .collect();
    records.sort_unstable_by_key(|&(label, id, _, _, _)| (label, id));
    Ok(Value::Array(records.into_iter().map(|(label, id, protocol, selectable, relay)| {
        json!({"id": id, "label": label, "protocol": protocol, "selectable": selectable, "relayEligible": relay})
    }).collect()))
}

pub fn inventory() -> io::Result<Value> {
    inventory_from(&read_nodes()?)
}

pub fn validate_selection(id: &str) -> io::Result<&'static str> {
    let root = read_nodes()?;
    let nodes = nodes_from(&root)?;
    Ok(nodes.get(id).map_or("missing", validation_code))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inventory_flags_invalid_nodes_and_never_serializes_credentials() {
        let nodes = json!({"values": {
            "one":{"type":"Socks","address":"example.internal","port":"1080","remarks":"Office","password":"private"},
            "broken":{"type":"Socks","address":"example.internal","port":"0"}
        }});
        assert_eq!(
            inventory_from(&nodes).unwrap(),
            json!([
                {"id":"one","label":"Office","protocol":"socks","selectable":true,"relayEligible":false},
                {"id":"broken","label":"broken","protocol":"socks","selectable":false,"relayEligible":false}
            ])
        );
    }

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
