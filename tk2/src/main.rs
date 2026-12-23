use std::{fs, io};

const KIB_PER_MIB: u64 = 1024;

fn deployment_limit(total: u64, available: u64, load: f64, cpu_high: bool, pressure: bool) -> u8 {
    if pressure || (total > 0 && available.saturating_mul(10) < total) {
        1
    } else if cpu_high {
        4
    } else if total >= 1536 * KIB_PER_MIB && available >= 768 * KIB_PER_MIB && load < 2.0 {
        15
    } else {
        8
    }
}

fn memory_value(info: &str, field: &str) -> io::Result<u64> {
    info.lines()
        .find_map(|line| line.strip_prefix(field))
        .and_then(|value| value.split_whitespace().next())
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, format!("Missing {field}")))
}

fn main() -> io::Result<()> {
    let info = fs::read_to_string("/proc/meminfo")?;
    let total = memory_value(&info, "MemTotal:")?;
    let available = memory_value(&info, "MemAvailable:")?;
    let load = fs::read_to_string("/proc/loadavg")?;
    let load = load.split_whitespace().next().and_then(|v| v.parse().ok()).unwrap_or(f64::INFINITY);
    let pool = std::path::Path::new("/var/run/passwall-smart-probe");
    let cpu_high = fs::metadata(pool.join("cpu-high")).is_ok_and(|m| m.len() > 0);
    let pressure = available.saturating_mul(20) < total.saturating_mul(3)
        && pool.join("pressure").exists();
    println!("{}", deployment_limit(total, available, load, cpu_high, pressure));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::deployment_limit;

    #[test]
    fn deployment_ceiling_and_pressure() {
        let total = 2 * 1024 * 1024;
        assert_eq!(deployment_limit(total, 786432, 1.0, false, false), 15);
        assert_eq!(deployment_limit(total, 786432, 2.0, false, false), 8);
        assert_eq!(deployment_limit(524288, 400000, 1.0, false, false), 8);
        assert_eq!(deployment_limit(total, 786432, 1.0, true, false), 4);
        assert_eq!(deployment_limit(total, 200000, 1.0, false, false), 1);
        assert_eq!(deployment_limit(total, 300000, 1.0, false, true), 1);
    }
}
