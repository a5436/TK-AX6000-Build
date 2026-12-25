use std::{fs, io, path::Path};

const MIB: u64 = 1024;

#[derive(Clone, Copy)]
pub enum Platform {
    Ax6000,
    N100,
}

pub struct Budget {
    pub deployment: u8,
    pub detection: u8,
    pub memory_protection: bool,
}

impl Platform {
    fn current() -> Self {
        if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
            Self::N100
        } else {
            Self::Ax6000
        }
    }
}

fn calculate(platform: Platform, total: u64, available: u64, load: f64, cpu_high: bool) -> Budget {
    let memory_protection = available.saturating_mul(10) < total;
    let (deployment, detection) = if memory_protection {
        (1, 1)
    } else if cpu_high {
        (4, 2)
    } else {
        match platform {
            Platform::Ax6000 if total >= 1536 * MIB && available >= 768 * MIB && load < 2.0 => {
                (12, 12)
            }
            Platform::Ax6000 if available < 64 * MIB => (4, 2),
            Platform::Ax6000 if available < 128 * MIB => (6, 4),
            Platform::Ax6000 => (8, 8),
            Platform::N100 if total >= 4096 * MIB && available >= 1536 * MIB && load < 3.0 => {
                (30, 20)
            }
            Platform::N100 if available >= 768 * MIB => (12, 8),
            Platform::N100 => (6, 4),
        }
    };
    Budget {
        deployment,
        detection,
        memory_protection,
    }
}

fn memory_value(info: &str, field: &str) -> io::Result<u64> {
    info.lines()
        .find_map(|line| line.strip_prefix(field))
        .and_then(|value| value.split_whitespace().next())
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, format!("Missing {field}")))
}

pub fn read() -> io::Result<Budget> {
    let info = fs::read_to_string("/proc/meminfo")?;
    let total = memory_value(&info, "MemTotal:")?;
    let available = memory_value(&info, "MemAvailable:")?;
    if total == 0 || available > total {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Invalid memory sample",
        ));
    }
    let load = fs::read_to_string("/proc/loadavg")?
        .split_whitespace()
        .next()
        .and_then(|value| value.parse().ok())
        .unwrap_or(f64::INFINITY);
    // The existing monitor raises this flag only after sustained high load.
    let high_cpu = Path::new("/var/run/passwall-smart-probe/cpu-high");
    let cpu_high = fs::metadata(high_cpu).is_ok_and(|meta| meta.len() > 0);
    Ok(calculate(
        Platform::current(),
        total,
        available,
        load,
        cpu_high,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn platform_limits_and_sustained_cpu_pressure() {
        let ax = calculate(Platform::Ax6000, 2048 * MIB, 1024 * MIB, 1.0, false);
        assert_eq!((ax.deployment, ax.detection), (12, 12));
        let small_ax = calculate(Platform::Ax6000, 512 * MIB, 180 * MIB, 1.0, false);
        assert_eq!((small_ax.deployment, small_ax.detection), (8, 8));
        let n100 = calculate(Platform::N100, 16_384 * MIB, 8192 * MIB, 1.0, false);
        assert_eq!((n100.deployment, n100.detection), (30, 20));
        let busy = calculate(Platform::N100, 16_384 * MIB, 8192 * MIB, 1.0, true);
        assert_eq!((busy.deployment, busy.detection), (4, 2));
    }

    #[test]
    fn memory_protection_activates_only_above_ninety_percent() {
        for platform in [Platform::Ax6000, Platform::N100] {
            assert!(!calculate(platform, 1000, 100, 1.0, false).memory_protection);
            let protected = calculate(platform, 1000, 99, 1.0, false);
            assert!(protected.memory_protection);
            assert_eq!((protected.deployment, protected.detection), (1, 1));
        }
    }
}
