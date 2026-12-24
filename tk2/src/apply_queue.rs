use std::{
    fs::{self, File, OpenOptions, TryLockError},
    io,
    path::Path,
    process::Command,
    thread,
    time::Duration,
};

fn take_lock(file: &File) -> io::Result<bool> {
    match file.try_lock() {
        Ok(()) => Ok(true),
        Err(TryLockError::WouldBlock) => Ok(false),
        Err(TryLockError::Error(error)) => Err(error),
    }
}

fn pending(marker: &Path) -> io::Result<bool> {
    marker.try_exists()
}

fn queue(
    state: &Path,
    delay: Duration,
    mut apply: impl FnMut() -> io::Result<i32>,
) -> io::Result<i32> {
    fs::create_dir_all(state)?;
    let marker = state.join("edit.pending");
    File::options().create(true).append(true).open(&marker)?;
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(state.join("edit.lock"))?;
    if !take_lock(&lock)? {
        return Ok(0);
    }

    for _ in 0..60 {
        thread::sleep(delay);
        match fs::remove_file(&marker) {
            Ok(()) => (),
            Err(error) if error.kind() == io::ErrorKind::NotFound => (),
            Err(error) => return Err(error),
        }
        match apply()? {
            0 => {
                lock.unlock()?;
                if !pending(&marker)? || !take_lock(&lock)? {
                    return Ok(0);
                }
            }
            75 => continue,
            failure if !pending(&marker)? => return Ok(failure),
            _ => continue,
        }
    }
    Ok(75)
}

pub fn run() -> io::Result<i32> {
    queue(
        Path::new("/var/run/passwall-smart-incremental"),
        Duration::from_secs(1),
        || {
            let status = Command::new("/usr/libexec/passwall-smart/incremental-apply").status()?;
            Ok(status.code().unwrap_or(1))
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coalesces_edits_and_retries_busy_apply() -> io::Result<()> {
        let dir = std::env::temp_dir().join(format!("tk-apply-{}", std::process::id()));
        fs::create_dir(&dir)?;
        let mut calls = 0;
        let result = queue(&dir, Duration::ZERO, || {
            calls += 1;
            match calls {
                1 => Ok(75),
                2 => {
                    assert_eq!(queue(&dir, Duration::ZERO, || panic!("parallel apply"))?, 0);
                    Ok(0)
                }
                _ => Ok(0),
            }
        });
        fs::remove_file(dir.join("edit.lock"))?;
        fs::remove_dir(dir)?;
        assert_eq!(result?, 0);
        assert_eq!(calls, 3);
        Ok(())
    }
}
