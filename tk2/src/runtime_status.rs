use serde_json::{json, Map, Value};
use std::{
    fs,
    time::{SystemTime, UNIX_EPOCH},
};

const STATE: &str = "/var/run/passwall-smart-incremental";
const PROBES: &str = "/var/run/passwall-smart-probe";
const GUARD: &str = "/var/run/tk-guard/status";

fn read(path: &str) -> Option<String> {
    fs::read_to_string(path).ok()
}

fn valid_mac(value: &str) -> bool {
    value.len() == 17
        && value
            .split(':')
            .all(|part| part.len() == 2 && part.bytes().all(|b| b.is_ascii_hexdigit()))
}

fn recent(at: u64, now: u64, max_age: u64) -> bool {
    now.checked_sub(at).is_some_and(|age| age <= max_age)
}

fn probe_status(raw: &str, pid: &str, port: &str, now: u64) -> &'static str {
    let mut parts = raw.split_whitespace();
    let at = parts.next().and_then(|text| text.parse::<u64>().ok());
    let generation = format!("v7:{pid}:{port}");
    if parts.next() != Some(generation.as_str()) {
        return "checking";
    }
    let status = match parts.next() {
        Some("204") => ("passed", 90),
        Some("relay") => ("relay", 12),
        Some("landing") => ("landing", 12),
        Some("dns") => ("dns", 12),
        Some("timeout" | "000") => ("unreachable", 12),
        _ => return "checking",
    };
    if at.is_some_and(|at| recent(at, now, status.1)) {
        status.0
    } else {
        "checking"
    }
}

fn state_file(slot: u32, name: &str) -> Option<String> {
    read(&format!("{STATE}/{slot}.{name}")).map(|text| text.trim().to_owned())
}

pub fn snapshot() -> Value {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |time| time.as_secs());
    let uptime = read("/proc/uptime").and_then(|line| line.split('.').next()?.parse::<u64>().ok());
    let guard = read(GUARD).and_then(|text| serde_json::from_str::<Value>(&text).ok());
    let guard = guard.filter(|data| {
        data["at"]
            .as_u64()
            .zip(uptime)
            .is_some_and(|(at, now)| recent(at, now, 12))
    });
    let mut devices = Map::new();
    if let Some(guard) = &guard {
        if let Some(rows) = guard["devices"].as_object() {
            for (mac, value) in rows {
                if valid_mac(mac) {
                    let state = if guard["error"].is_string() {
                        "review"
                    } else {
                        match value.as_str() {
                            Some("ok") => "protected",
                            Some("waiting") => "checking",
                            _ => "review",
                        }
                    };
                    devices.insert(mac.to_ascii_lowercase(), json!({"guard":state}));
                }
            }
        }
    }

    for slot in read(&format!("{STATE}/ready"))
        .unwrap_or_default()
        .split_whitespace()
        .filter_map(|raw| raw.parse::<u32>().ok())
        .filter(|slot| *slot > 0)
        .take(1024)
    {
        let Some(endpoint) =
            state_file(slot, "endpoint").and_then(|text| serde_json::from_str::<Value>(&text).ok())
        else {
            continue;
        };
        let Some(mac) = endpoint
            .get(0)
            .and_then(Value::as_str)
            .filter(|mac| valid_mac(mac))
        else {
            continue;
        };
        let Some(node) = state_file(slot, "node").filter(|value| !value.is_empty()) else {
            continue;
        };
        let Some(pid) = state_file(slot, "pid") else {
            continue;
        };
        let Some(port) = state_file(slot, "health_port") else {
            continue;
        };
        let owner =
            crate::process_status::check(&["--owner".to_owned(), slot.to_string(), pid.clone()]);
        let status = if owner {
            let raw = read(&format!("{PROBES}/health-{slot}")).unwrap_or_default();
            probe_status(&raw, &pid, &port, now)
        } else {
            "process"
        };
        let row = devices
            .entry(mac.to_ascii_lowercase())
            .or_insert_with(|| json!({"guard":"unknown"}));
        row["proxy"] = json!(status);
        row["node"] = json!(node);
    }

    json!({"devices":devices,"guardDrops":guard.as_ref().and_then(|data| data["drops"].as_u64())})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stale_or_incompatible_samples_are_never_reported_as_current() {
        assert_eq!(
            probe_status("100 v7:918:13000 204", "918", "13000", 101),
            "passed"
        );
        assert_eq!(
            probe_status("100 v7:918:13000 204", "919", "13000", 101),
            "checking"
        );
        assert_eq!(
            probe_status("100 v7:918:13000 204", "918", "13000", 191),
            "checking"
        );
        assert_eq!(
            probe_status("100 v7:918:13000 dns", "918", "13000", 110),
            "dns"
        );
        assert_eq!(
            probe_status("100 v7:918:13000 dns", "918", "13000", 113),
            "checking"
        );
        assert!(!recent(101, 100, 12));
    }
}
