use std::{collections::HashSet, io, process::Command};

use serde_json::{json, Value};

fn valid_mac(value: &str) -> bool {
    value.len() == 17
        && value
            .split(':')
            .all(|octet| octet.len() == 2 && octet.bytes().all(|byte| byte.is_ascii_hexdigit()))
}

fn summarize(raw: &[u8]) -> io::Result<Value> {
    let root: Value = serde_json::from_slice(raw)?;
    let rows = root
        .get("values")
        .and_then(Value::as_object)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Missing UCI binding values"))?;
    let mut unique = HashSet::new();
    let mut duplicates = HashSet::new();
    let mut invalid = 0;
    let mut bound = 0;

    for rule in rows.values() {
        let mut has_mac = false;
        for field in ["mac", "mac2"] {
            let Some(value) = rule.get(field) else {
                continue;
            };
            let Some(mac) = value.as_str() else {
                invalid += 1;
                continue;
            };
            let mac = mac.trim();
            if mac.is_empty() {
                continue;
            }
            if !valid_mac(mac) {
                invalid += 1;
                continue;
            }
            has_mac = true;
            let normalized = mac.to_ascii_lowercase();
            if !unique.insert(normalized.clone()) {
                duplicates.insert(normalized);
            }
        }
        if has_mac {
            bound += 1;
        }
    }

    Ok(json!({
        "rules": rows.len(),
        "boundRules": bound,
        "devices": unique.len(),
        "duplicateMacs": duplicates.len(),
        "invalidMacFields": invalid,
    }))
}

fn binding_rows(root: &Value) -> Option<&serde_json::Map<String, Value>> {
    root.get("values")?.as_object()
}

fn listed_rows(rows: &serde_json::Map<String, Value>) -> Value {
    let mut entries: Vec<_> = rows.iter().collect();
    entries.sort_by_key(|(id, row)| {
        (
            row.get(".index")
                .and_then(Value::as_u64)
                .unwrap_or(u64::MAX),
            *id,
        )
    });
    Value::Array(
        entries
            .into_iter()
            .map(|(id, row)| {
                let field = |key| row.get(key).and_then(Value::as_str).unwrap_or("");
                json!({
                    "id": id,
                    "name": field("name"),
                    "mac": field("mac"),
                    "mac2": field("mac2"),
                    "node": field("node"),
                })
            })
            .collect(),
    )
}

pub fn read_summary() -> io::Result<Value> {
    let result = Command::new("/bin/ubus")
        .args([
            "-S",
            "-t",
            "2",
            "call",
            "uci",
            "get",
            r#"{"config":"passwall_smart","type":"binding"}"#,
        ])
        .output()?;
    if !result.status.success() {
        return Err(io::Error::other("Could not read device bindings via UCI"));
    }
    let raw = result.stdout;
    let mut summary = summarize(&raw)?;
    let root: Value = serde_json::from_slice(&raw)?;
    let rows = binding_rows(&root)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Missing UCI binding values"))?;
    summary["entries"] = listed_rows(rows);
    let inventory = crate::node_validation::inventory().unwrap_or(Value::Null);
    summary["nodes"] = inventory
        .as_array()
        .map(|items| {
            Value::Array(
                items
                    .iter()
                    .filter(|item| item["selectable"] == true)
                    .map(|item| json!({"id": item["id"], "label": item["label"]}))
                    .collect(),
            )
        })
        .unwrap_or(Value::Null);
    summary["nodeInventory"] = inventory;
    if let Ok(relay) = read_relay() {
        summary["relay"] = relay;
    }
    Ok(summary)
}

fn read_relay() -> io::Result<Value> {
    let request = r#"{"config":"passwall_smart","section":"relay"}"#;
    let result = Command::new("/bin/ubus")
        .args(["-S", "-t", "2", "call", "uci", "get", request])
        .output()?;
    if !result.status.success() {
        return Err(io::Error::other("Could not read relay settings"));
    }
    let root: Value = serde_json::from_slice(&result.stdout)?;
    let row = root["values"]
        .as_object()
        .ok_or_else(|| io::Error::other("Missing relay settings"))?;
    let relay = |key| row.get(key).and_then(Value::as_str).unwrap_or("");
    Ok(json!({
        "enabled": relay("enabled")=="1",
        "autoSwitch": relay("auto_switch")=="1",
        "node": relay("preproxy_node"),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_active_bindings_and_flags_bad_fields() {
        let config = br#"{"values":{
            "a":{"mac":"02:00:00:00:00:ab","mac2":"02:00:00:00:00:01"},
            "b":{"mac":"02:00:00:00:00:AB","mac2":"bad"},
            "c":{"mac":"","mac2":""}
        }}"#;
        assert_eq!(
            summarize(config).unwrap(),
            json!({
                "rules":3,"boundRules":2,"devices":2,"duplicateMacs":1,"invalidMacFields":1
            })
        );
    }

    #[test]
    fn lists_bindings_in_uci_order_and_only_lists_ui_fields() {
        let data = json!({"values":{
            "first_name":{"name":"B355",".index":1,"private":"ignore"},
            "second_name":{"name":"Phone",".index":0}
        }});
        let rows = binding_rows(&data).unwrap();
        let entries = listed_rows(rows);
        assert_eq!(entries[0]["id"], "second_name");
        assert_eq!(entries[1]["name"], "B355");
        assert!(entries[1].get("private").is_none());
    }

    #[test]
    fn distinguishes_empty_from_unavailable() {
        assert_eq!(summarize(br#"{"values":{}}"#).unwrap()["rules"], 0);
        assert!(summarize(br#"{"error":"not available"}"#).is_err());
    }
}
