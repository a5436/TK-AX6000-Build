use std::{
    fs::{self, OpenOptions},
    io,
    path::{Path, PathBuf},
    process::Command,
};

const STATE: &str = "/var/run/passwall-smart-incremental";
const CACHE: &str = "/var/run/passwall-smart-probe/shared-path";
const PROBE: &str = "/usr/libexec/passwall-smart/probe-proxy";
const TTL_SECONDS: u64 = 12;

fn read_slot(slot: u32, suffix: &str) -> io::Result<String> {
    Ok(fs::read_to_string(format!("{STATE}/{slot}.{suffix}"))?
        .trim()
        .to_owned())
}

fn uptime() -> io::Result<u64> {
    fs::read_to_string("/proc/uptime")?
        .split('.')
        .next()
        .and_then(|text| text.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "Invalid uptime"))
}

fn fresh(stamp: u64, now: u64) -> bool {
    now.checked_sub(stamp).is_some_and(|age| age < TTL_SECONDS)
}

fn cache_fresh(path: &Path) -> bool {
    let stamp = fs::read_to_string(path)
        .ok()
        .and_then(|raw| raw.trim().parse::<u64>().ok());
    matches!((stamp, uptime()), (Some(stamp), Ok(now)) if fresh(stamp, now))
}

fn probe(port: u16) -> io::Result<&'static str> {
    let result = Command::new(PROBE)
        .args([&port.to_string(), "detail"])
        .output()?;
    Ok(
        match (
            result.status.success(),
            String::from_utf8_lossy(&result.stdout).trim(),
        ) {
            (true, "204") => "204",
            (_, "timeout") => "timeout",
            _ => "000",
        },
    )
}

fn cache_directory() -> io::Result<PathBuf> {
    let dir = PathBuf::from(CACHE);
    fs::create_dir_all(&dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700))?;
    }
    Ok(dir)
}

pub fn shared_probe(slot: u32, port: u16) -> io::Result<&'static str> {
    let key = read_slot(slot, "fingerprint")?;
    let pid = read_slot(slot, "pid")?;
    let port_text = port.to_string();
    let identity = [
        "--candidate".to_owned(),
        slot.to_string(),
        pid.clone(),
        port_text.clone(),
    ];
    let current = || {
        read_slot(slot, "pid").is_ok_and(|value| value == pid)
            && read_slot(slot, "fingerprint").is_ok_and(|value| value == key)
            && read_slot(slot, "health_port").is_ok_and(|value| value == port_text)
            && crate::process_status::check(&identity)
    };
    if !current() {
        return Ok("unverified");
    }
    // Independently recheck a slot that already reported a local failure.
    let fault = PathBuf::from(format!("/var/run/passwall-smart-probe/fault-{slot}"));
    if key.len() != 64 || !key.bytes().all(|byte| byte.is_ascii_hexdigit()) || fault.exists() {
        let result = probe(port)?;
        return Ok(if current() { result } else { "unverified" });
    }
    let base = cache_directory()?;
    let stamp = base.join(format!("{key}.ok"));
    let lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(base.join(format!("{key}.lock")))?;
    // A concurrent probe should finish on its own. Keep this caller inconclusive
    // instead of launching another probe or escalating an in-flight check.
    match lock.try_lock() {
        Ok(()) => (),
        Err(fs::TryLockError::WouldBlock) => return Ok("busy"),
        Err(fs::TryLockError::Error(error)) => return Err(error),
    }
    if cache_fresh(&stamp) {
        return Ok(if current() { "204" } else { "unverified" });
    }
    let result = probe(port)?;
    if !current() {
        return Ok("unverified");
    }
    if result == "204" {
        let now = uptime()?;
        let pending = stamp.with_extension("new");
        fs::write(&pending, now.to_string())?;
        fs::rename(&pending, &stamp)?;
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_result_expires_and_rejects_future_timestamps() {
        assert!(fresh(100, 111));
        assert!(!fresh(100, 112));
        assert!(!fresh(101, 100));
    }
}
