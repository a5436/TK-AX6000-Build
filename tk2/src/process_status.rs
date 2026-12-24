use std::{ffi::OsStr, fs, path::Path, process::Command};

const STATE: &str = "/var/run/passwall-smart-incremental";

fn owns_slot(command_line: &[u8], slot: u32) -> bool {
    let mut args = command_line.split(|&byte| byte == 0);
    let Some(exe) = args.next() else { return false };
    exe.rsplit(|&byte| byte == b'/').next() == Some(b"xray")
        && args.next() == Some(b"run")
        && args.next() == Some(b"-c")
        && args.next()
            == Some(format!("/etc/passwall-smart/incremental/binding-{slot}.json").as_bytes())
}

fn owns_process(slot: u32, pid: u32) -> bool {
    if slot == 0 || pid <= 1 {
        return false;
    }
    let proc = format!("/proc/{pid}");
    let dir = Path::new(&proc);
    fs::read_to_string(dir.join("comm")).is_ok_and(|name| name.trim_end() == "xray")
        && fs::read_link(dir.join("exe"))
            .is_ok_and(|exe| exe.file_name() == Some(OsStr::new("xray")))
        && fs::read(dir.join("cmdline")).is_ok_and(|cmdline| owns_slot(&cmdline, slot))
}

#[cfg(target_os = "linux")]
pub fn start(slot: u32) -> std::io::Result<u32> {
    use std::{io, process::Stdio};
    if slot == 0 {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "Invalid slot"));
    }
    let path = format!("/etc/passwall-smart/incremental/binding-{slot}.json");
    let marker = format!("{STATE}/{slot}.newpid");
    let temporary = format!("{marker}.tmp");
    let mut child = Command::new("/usr/bin/xray")
        .args(["run", "-c", &path])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    let pid = child.id();
    if let Err(error) =
        fs::write(&temporary, format!("{pid}\n")).and_then(|()| fs::rename(&temporary, &marker))
    {
        let _ = child.kill();
        let _ = child.wait();
        let _ = fs::remove_file(&temporary);
        return Err(error);
    }
    Ok(pid)
}

#[cfg(target_os = "linux")]
pub fn stop(slot: u32, pid: u32) -> std::io::Result<()> {
    use std::{
        io,
        os::fd::{AsRawFd, FromRawFd, OwnedFd},
    };
    if slot == 0 || pid <= 1 || pid > i32::MAX as u32 {
        return Ok(());
    }
    let fd = unsafe { libc::syscall(libc::SYS_pidfd_open, pid as libc::pid_t, 0u32) };
    if fd < 0 {
        let error = io::Error::last_os_error();
        return if error.raw_os_error() == Some(libc::ESRCH) {
            Ok(())
        } else {
            Err(error)
        };
    }
    // The descriptor targets the original process even if the PID is reused.
    let fd = unsafe { OwnedFd::from_raw_fd(fd as i32) };
    if !owns_process(slot, pid) {
        return Ok(());
    }
    let result = unsafe {
        libc::syscall(
            libc::SYS_pidfd_send_signal,
            fd.as_raw_fd(),
            libc::SIGTERM,
            std::ptr::null::<libc::siginfo_t>(),
            0u32,
        )
    };
    if result == 0 {
        return Ok(());
    }
    let error = io::Error::last_os_error();
    if error.raw_os_error() == Some(libc::ESRCH) {
        Ok(())
    } else {
        Err(error)
    }
}

fn listen_matches(line: &str, pid: u32, port: u16) -> bool {
    let cols: Vec<_> = line.split_whitespace().collect();
    cols.len() >= 7
        && matches!(cols[0], "tcp" | "tcp6")
        && cols[5] == "LISTEN"
        && cols[3]
            .rsplit_once(':')
            .and_then(|(_, raw)| raw.parse::<u16>().ok())
            == Some(port)
        && cols[6].split_once('/') == Some((pid.to_string().as_str(), "xray"))
}

pub fn check(args: &[String]) -> bool {
    let (slot, pid, port) = match args {
        [slot] => {
            let Ok(slot) = slot.parse::<u32>() else {
                return false;
            };
            let pid = fs::read_to_string(format!("{STATE}/{slot}.pid")).ok();
            let port = fs::read_to_string(format!("{STATE}/{slot}.port")).ok();
            (slot, pid, Some(port.unwrap_or_default()))
        }
        [mode, slot, pid] if mode == "--owner" => {
            let Ok(slot) = slot.parse::<u32>() else {
                return false;
            };
            (slot, Some(pid.clone()), None)
        }
        [mode, slot, pid, port] if mode == "--candidate" => {
            let Ok(slot) = slot.parse::<u32>() else {
                return false;
            };
            (slot, Some(pid.clone()), Some(port.clone()))
        }
        _ => return false,
    };
    let Some(pid) = pid.and_then(|raw| raw.trim().parse::<u32>().ok()) else {
        return false;
    };
    if slot == 0 || pid <= 1 {
        return false;
    }
    if !owns_process(slot, pid) {
        return false;
    }
    let Some(port) = port else { return true };
    let Ok(port) = port.trim().parse::<u16>() else {
        return false;
    };
    port != 0
        && Command::new("/bin/netstat")
            .arg("-lnpt")
            .output()
            .is_ok_and(|out| {
                out.status.success()
                    && String::from_utf8_lossy(&out.stdout)
                        .lines()
                        .any(|line| listen_matches(line, pid, port))
            })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_only_the_exact_slot_and_listener() {
        let cmd = b"/usr/bin/xray\0run\0-c\0/etc/passwall-smart/incremental/binding-2.json\0";
        assert!(owns_slot(cmd, 2));
        assert!(!owns_slot(cmd, 22));
        assert!(!owns_slot(
            b"/bin/sh\0xray run -c /etc/passwall-smart/incremental/binding-2.json\0",
            2
        ));
        let listener = "tcp 0 0 0.0.0.0:11001 0.0.0.0:* LISTEN 100/xray";
        assert!(listen_matches(listener, 100, 11001));
        assert!(!listen_matches(listener, 10, 11001));
        assert!(!listen_matches(listener, 100, 1001));
    }
}
