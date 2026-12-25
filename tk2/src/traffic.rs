use serde_json::{json, Value};
use std::{
    fs,
    io::{self, Write},
    process::{Command, Stdio},
    time::Instant,
};

const NFT: &str = "/usr/sbin/nft";
const TABLE: &str = "tk_wan_traffic";

pub struct Sampler {
    interface: Option<String>,
    source: Option<(String, bool)>,
    previous: Option<(Instant, u64, u64)>,
}

impl Sampler {
    pub fn new() -> Self {
        Self {
            interface: None,
            source: None,
            previous: None,
        }
    }

    pub fn sample(&mut self) -> io::Result<Value> {
        let (wan, device) = wan_interfaces()?;
        // Flow offload can bypass the forward chain. Use link-layer device
        // counters in that case without changing the active firewall.
        let offloaded = Command::new(NFT)
            .args(["list", "flowtable", "inet", "fw4", "ft"])
            .output()?
            .status
            .success();
        let source = (if offloaded { device } else { wan }, offloaded);
        if self.source.as_ref() != Some(&source) {
            self.previous = None;
        }
        let (download, upload) = if offloaded {
            device_counters(&source.0)?
        } else {
            self.firewall_counters(&source.0)?
        };
        self.source = Some(source);
        let now = Instant::now();
        let rates = self.previous.and_then(|(at, before_down, before_up)| {
            let seconds = now.duration_since(at).as_secs_f64();
            if !(1.0..=20.0).contains(&seconds) {
                return None;
            }
            let down = download.checked_sub(before_down)? as f64 / seconds;
            let up = upload.checked_sub(before_up)? as f64 / seconds;
            Some((down.round() as u64, up.round() as u64))
        });
        self.previous = Some((now, download, upload));
        Ok(json!({
            "downloadBytes": download, "uploadBytes": upload,
            "downloadPerSecond": rates.map(|pair| pair.0),
            "uploadPerSecond": rates.map(|pair| pair.1),
        }))
    }

    fn firewall_counters(&mut self, wan: &str) -> io::Result<(u64, u64)> {
        let mut table = read_table()?;
        if table.is_none() {
            nft_transaction(&initial_rules())?;
            self.interface = None;
        }
        if self.interface.as_deref() != Some(wan) {
            // Update only the set. The named counters survive WAN reconnects.
            nft_transaction(&format!(
                "flush set inet {TABLE} wan\nadd element inet {TABLE} wan {{ \"{wan}\" }}\n"
            ))?;
            self.interface = Some(wan.to_owned());
            self.previous = None;
            table = read_table()?;
        }
        let data = table.ok_or_else(|| io::Error::other("WAN counter table missing"))?;
        counters(&data)
    }
}

fn device_counters(device: &str) -> io::Result<(u64, u64)> {
    let read = |counter| {
        fs::read_to_string(format!("/sys/class/net/{device}/statistics/{counter}"))?
            .trim()
            .parse::<u64>()
            .map_err(|err| io::Error::new(io::ErrorKind::InvalidData, err))
    };
    Ok((read("rx_bytes")?, read("tx_bytes")?))
}

fn wan_interfaces() -> io::Result<(String, String)> {
    let output = Command::new("/bin/ubus")
        .args([
            "-S",
            "-t",
            "2",
            "call",
            "network.interface.wan",
            "status",
            "{}",
        ])
        .output()?;
    if !output.status.success() {
        return Err(io::Error::other("WAN status unavailable"));
    }
    let data: Value = serde_json::from_slice(&output.stdout)?;
    let wan = data
        .get("l3_device")
        .and_then(Value::as_str)
        .filter(|name| interface_name(name) && data["up"] == true)
        .ok_or_else(|| io::Error::other("WAN interface unavailable"))?;
    let device = data["device"]
        .as_str()
        .filter(|name| interface_name(name))
        .unwrap_or(wan);
    Ok((wan.to_owned(), device.to_owned()))
}

fn interface_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 15
        && name
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.'))
}

fn initial_rules() -> String {
    format!(
        r#"table inet {TABLE} {{
        set wan {{ type ifname; }}
        counter download {{}}
        counter upload {{}}
        chain wan_input {{
            type filter hook input priority 30; policy accept;
            iifname @wan counter name download
        }}
        chain wan_output {{
            type filter hook output priority 30; policy accept;
            oifname @wan counter name upload
        }}
        chain wan_forward {{
            type filter hook forward priority 30; policy accept;
            iifname @wan counter name download
            oifname @wan counter name upload
        }}
    }}"#
    )
}

fn read_table() -> io::Result<Option<Value>> {
    let result = Command::new(NFT)
        .args(["-j", "list", "table", "inet", TABLE])
        .output()?;
    if result.status.success() {
        Ok(Some(serde_json::from_slice(&result.stdout)?))
    } else if String::from_utf8_lossy(&result.stderr).contains("No such file or directory") {
        Ok(None)
    } else {
        Err(io::Error::other("Could not read WAN counters"))
    }
}

fn nft_transaction(rules: &str) -> io::Result<()> {
    let mut child = Command::new(NFT)
        .args(["-f", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    let written = child
        .stdin
        .take()
        .expect("piped stdin")
        .write_all(rules.as_bytes());
    let status = child.wait()?;
    written?;
    if status.success() {
        Ok(())
    } else {
        Err(io::Error::other("WAN counter rules rejected"))
    }
}

fn counters(value: &Value) -> io::Result<(u64, u64)> {
    let data = value["nftables"]
        .as_array()
        .ok_or_else(|| io::Error::other("Invalid nftables counter response"))?;
    let amount = |name| {
        data.iter()
            .filter_map(|entry| entry.get("counter"))
            .find(|row| row["family"] == "inet" && row["table"] == TABLE && row["name"] == name)
            .and_then(|row| row["bytes"].as_u64())
    };
    amount("download")
        .zip(amount("upload"))
        .ok_or_else(|| io::Error::other("Missing WAN counters"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_only_our_named_counters_and_rejects_bad_interfaces() {
        let sample = json!({"nftables":[
            {"counter":{"family":"inet","table":"another","name":"download","bytes":999}},
            {"counter":{"family":"inet","table":TABLE,"name":"download","bytes":200}},
            {"counter":{"family":"inet","table":TABLE,"name":"upload","bytes":100}}
        ]});
        assert_eq!(counters(&sample).unwrap(), (200, 100));
        assert!(interface_name("pppoe-wan"));
        assert!(!interface_name("wan\";flush"));
    }
}
