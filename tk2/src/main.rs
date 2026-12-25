mod apply_queue;
mod bindings;
mod budget;
mod node_validation;
mod process_status;
mod relay_policy;
mod runtime_status;
mod shared_probe;
mod status_service;
mod traffic;
mod uci_recovery;
mod web_save;

use std::io;

fn read_deployment_limit() -> io::Result<u8> {
    Ok(budget::read()?.deployment)
}

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("serve") => status_service::run(),
        Some("relay-apply-result") => {
            let code = numeric_argument(args.next())?;
            let failed = numeric_argument(args.next())? != 0;
            println!("{}", relay_policy::after_apply(code, failed));
            Ok(())
        }
        Some("relay-eligible") => {
            let now = time_argument(args.next())?;
            let since = time_argument(args.next())?;
            let cooldown = time_argument(args.next())?;
            let ban = time_argument(args.next())?;
            if !relay_policy::eligible(now, since, cooldown, ban) {
                std::process::exit(1);
            }
            Ok(())
        }
        Some("relay-paths-verified") => {
            let mode = args.next().unwrap_or_default();
            let expected = numeric_argument(args.next())?;
            let verified = numeric_argument(args.next())?;
            if !relay_policy::paths_verified(&mode, expected, verified) {
                std::process::exit(1);
            }
            Ok(())
        }
        Some("shared-detail") => {
            let slot = numeric_argument(args.next())?;
            let port = u16::try_from(numeric_argument(args.next())?)
                .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "Invalid probe port"))?;
            println!("{}", shared_probe::shared_probe(slot, port)?);
            Ok(())
        }
        Some("probe-budget") => {
            println!("{}", budget::read()?.detection);
            Ok(())
        }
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

fn numeric_argument(value: Option<String>) -> io::Result<u32> {
    value
        .and_then(|raw| raw.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "Invalid process argument"))
}

fn time_argument(value: Option<String>) -> io::Result<u64> {
    value
        .and_then(|raw| raw.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "Invalid timestamp"))
}
