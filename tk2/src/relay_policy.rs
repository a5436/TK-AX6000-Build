const FAILOVER_WAIT_SECONDS: u64 = 180;

pub fn eligible(now: u64, failed_since: u64, cooling_until: u64, blocked_until: u64) -> bool {
    now.checked_sub(failed_since)
        .is_some_and(|elapsed| elapsed >= FAILOVER_WAIT_SECONDS)
        && now >= cooling_until
        && now >= blocked_until
}

pub fn paths_verified(mode: &str, expected: u32, verified: u32) -> bool {
    matches!(mode, "old" | "new") && expected > 0 && verified == expected
}

pub fn after_apply(code: u32, failed_slots: bool) -> &'static str {
    match (code, failed_slots) {
        (75, _) => "defer",
        (0, false) => "accept",
        _ => "restore",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn busy_and_partial_results_do_not_count_as_success() {
        assert_eq!(after_apply(75, false), "defer");
        assert_eq!(after_apply(0, false), "accept");
        assert_eq!(after_apply(0, true), "restore");
        assert_eq!(after_apply(1, false), "restore");
    }

    #[test]
    fn honors_wait_cooldown_and_ban() {
        assert!(!eligible(279, 100, 0, 0));
        assert!(eligible(280, 100, 280, 280));
        assert!(!eligible(280, 100, 281, 0));
        assert!(!eligible(280, 100, 0, 281));
        assert!(!eligible(100, 101, 0, 0));
    }

    #[test]
    fn both_sides_require_every_path() {
        for mode in ["old", "new"] {
            assert!(paths_verified(mode, 3, 3));
            assert!(!paths_verified(mode, 3, 1));
            assert!(!paths_verified(mode, 0, 0));
        }
    }
}
