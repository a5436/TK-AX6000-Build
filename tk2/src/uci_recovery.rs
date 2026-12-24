use std::{
    collections::HashSet,
    io::{self, Read},
    path::{Path, PathBuf},
    process::{Command, Output},
};

use serde_json::Value;

struct Change {
    section: String,
    old: String,
    new: String,
}

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn parse(raw: &[u8]) -> io::Result<Vec<Change>> {
    let changes: Vec<Value> = serde_json::from_slice(raw)?;
    if changes.is_empty() || changes.len() > 1024 {
        return Err(invalid("Invalid recovery batch size"));
    }
    let mut unique = HashSet::new();
    changes
        .into_iter()
        .map(|value| {
            let field = |key| {
                value
                    .get(key)
                    .and_then(Value::as_str)
                    .filter(|id| valid_id(id))
                    .map(str::to_owned)
                    .ok_or_else(|| invalid("Invalid recovery identifier"))
            };
            let section = field("section")?;
            if !unique.insert(section.clone()) {
                return Err(invalid("Repeated recovery section"));
            }
            Ok(Change {
                section,
                old: field("old")?,
                new: field("new")?,
            })
        })
        .collect()
}

struct DeltaDir(PathBuf);

impl Drop for DeltaDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn uci(config: &Path, staging: &Path, arguments: &[&str]) -> io::Result<Output> {
    let output = Command::new("/sbin/uci")
        .arg("-q")
        .arg("-c")
        .arg(config)
        .arg("-C")
        .arg(staging.join("override"))
        .arg("-t")
        .arg(staging)
        .args(arguments)
        .output()?;
    if !output.status.success() {
        return Err(io::Error::other(format!("UCI {} failed", arguments[0])));
    }
    Ok(output)
}

fn recover(config: &Path, changes: &[Change]) -> io::Result<()> {
    let temporary = Command::new("/bin/mktemp")
        .args(["-d", "/tmp/tk-uci.XXXXXX"])
        .output()?;
    if !temporary.status.success() {
        return Err(io::Error::other(
            "Could not create private UCI staging directory",
        ));
    }
    let path = std::str::from_utf8(&temporary.stdout)
        .map_err(|_| invalid("Invalid staging path"))?
        .trim();
    if !path.starts_with("/tmp/tk-uci.") || !valid_id(&path["/tmp/tk-uci.".len()..]) {
        return Err(invalid("Unexpected staging path"));
    }
    let staging = DeltaDir(PathBuf::from(path));
    let current = std::fs::read(config.join("passwall_smart"))?;
    let nodes = std::fs::read(config.join("passwall"))?;
    for change in changes {
        let section = format!("passwall_smart.{}", change.section);
        let key = format!("{section}.node");
        if String::from_utf8_lossy(&uci(config, &staging.0, &["get", &section])?.stdout).trim()
            != "binding"
            || String::from_utf8_lossy(&uci(config, &staging.0, &["get", &key])?.stdout).trim()
                != change.old
            || String::from_utf8_lossy(
                &uci(
                    config,
                    &staging.0,
                    &["get", &format!("passwall.{}", change.new)],
                )?
                .stdout,
            )
            .trim()
                != "nodes"
        {
            return Err(invalid("Binding or replacement node changed"));
        }
        uci(
            config,
            &staging.0,
            &["set", &format!("{key}={}", change.new)],
        )?;
    }
    if current != std::fs::read(config.join("passwall_smart"))?
        || nodes != std::fs::read(config.join("passwall"))?
    {
        return Err(invalid("Configuration changed during recovery"));
    }
    uci(config, &staging.0, &["commit", "passwall_smart"])?;
    Ok(())
}

pub fn run() -> io::Result<()> {
    let mut raw = Vec::new();
    io::stdin().take(262_145).read_to_end(&mut raw)?;
    if raw.len() > 262_144 {
        return Err(invalid("Recovery input too large"));
    }
    recover(Path::new("/etc/config"), &parse(&raw)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[cfg(target_os = "linux")]
    fn stages_and_commits_in_isolated_openwrt_configuration() -> io::Result<()> {
        if !Path::new("/sbin/uci").is_file() {
            return Ok(());
        }
        let fixture = std::env::temp_dir().join(format!("tk-uci-fixture-{}", std::process::id()));
        std::fs::create_dir(&fixture)?;
        let cleanup = DeltaDir(fixture);
        std::fs::write(cleanup.0.join("passwall"), "config nodes 'replacement'\n")?;
        let config = cleanup.0.join("passwall_smart");
        let original = "config binding 'first'\n\toption node 'old'\nconfig binding 'second'\n\toption node 'old'\n";
        std::fs::write(&config, original)?;
        let bad = parse(br#"[{"section":"first","old":"old","new":"replacement"},{"section":"second","old":"stale","new":"replacement"}]"#)?;
        assert!(recover(&cleanup.0, &bad).is_err());
        assert_eq!(std::fs::read_to_string(&config)?, original);
        let good = parse(br#"[{"section":"first","old":"old","new":"replacement"}]"#)?;
        recover(&cleanup.0, &good)?;
        let result = std::fs::read_to_string(&config)?;
        assert!(result.contains("option node 'replacement'"));
        assert!(result.contains("option node 'old'"));
        Ok(())
    }

    #[test]
    fn accepts_only_distinct_and_safe_recovery_ids() {
        assert!(parse(br#"[{"section":"cfg123","old":"a","new":"b"}]"#).is_ok());
        assert!(parse(br#"[{"section":"cfg123.node","old":"a","new":"b"}]"#).is_err());
        assert!(parse(br#"[{"section":"cfg123","old":"a","new":"b"},{"section":"cfg123","old":"a","new":"c"}]"#).is_err());
    }
}
