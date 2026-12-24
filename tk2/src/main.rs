mod apply_queue;
mod bindings;
mod node_validation;
mod process_status;
mod status_service;
mod uci_recovery;
mod web_save;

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

fn read_deployment_limit() -> io::Result<u8> {
    let info = fs::read_to_string("/proc/meminfo")?;
    let total = memory_value(&info, "MemTotal:")?;
    let available = memory_value(&info, "MemAvailable:")?;
    let load = fs::read_to_string("/proc/loadavg")?;
    let load = load
        .split_whitespace()
        .next()
        .and_then(|v| v.parse().ok())
        .unwrap_or(f64::INFINITY);
    let pool = std::path::Path::new("/var/run/passwall-smart-probe");
    let cpu_high = fs::metadata(pool.join("cpu-high")).is_ok_and(|m| m.len() > 0);
    let pressure =
        available.saturating_mul(20) < total.saturating_mul(3) && pool.join("pressure").exists();
    Ok(deployment_limit(total, available, load, cpu_high, pressure))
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

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("serve") => status_service::run(),
        Some("recover-bindings") => uci_recovery::run(),
        Some("stage-binding") => web_save::run(),
        #[cfg(target_os = "linux")]
        Some("slot-start") => {
            let slot = numeric_argument(args.next())?;
            println!("{}", process_status::start(slot)?);
            Ok(())
        }
        #[cfg(target_os = "linux")]
        Some("slot-stop") => process_status::stop(
            numeric_argument(args.next())?,
            numeric_argument(args.next())?,
        ),
        Some("slot-health") => {
            if !process_status::check(&args.collect::<Vec<_>>()) {
                std::process::exit(1);
            }
            Ok(())
        }
        Some("queue-apply") => {
            let code = apply_queue::run()?;
            if code != 0 {
                std::process::exit(code);
            }
            Ok(())
        }
        Some("validate-node") => {
            let id = args
                .next()
                .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "Missing node ID"))?;
            println!("{}", node_validation::validate_selection(&id)?);
            Ok(())
        }
        Some("bindings-check") => {
            println!("{}", bindings::read_summary()?);
            Ok(())
        }
        None => {
            println!("{}", read_deployment_limit()?);
            Ok(())
        }
        Some(_) => Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Unknown command",
        )),
    }
}

#[cfg(target_os = "linux")]
fn numeric_argument(value: Option<String>) -> io::Result<u32> {
    value
        .and_then(|raw| raw.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "Invalid process argument"))
}
