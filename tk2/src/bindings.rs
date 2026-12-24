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
    summarize(&result.stdout)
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
    fn distinguishes_empty_from_unavailable() {
        assert_eq!(summarize(br#"{"values":{}}"#).unwrap()["rules"], 0);
        assert!(summarize(br#"{"error":"not available"}"#).is_err());
    }
}
