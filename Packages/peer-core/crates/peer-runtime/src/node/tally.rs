//! What each sender sent today. Nobody pairs on the network, so a day's limits keep one
//! copy from filling another's disk or inbox. Kept in memory: a restart starts again.

use std::collections::HashMap;
use std::sync::Mutex;

use chrono::Local;

use super::{lock, Limits};

/// Each sender's messages and bytes on one day.
type Counts = HashMap<String, (u32, u64)>;

pub(super) struct Tally {
    limits: Limits,
    /// The local date counted, and each sender's messages and bytes on it.
    counts: Mutex<(String, Counts)>,
}

impl Tally {
    pub(super) fn new(limits: Limits) -> Self {
        Self {
            limits,
            counts: Mutex::new((String::new(), HashMap::new())),
        }
    }

    /// Whether one more message of `bytes` fits within today's limits for every one of
    /// `senders`, without counting it.
    pub(super) fn allows(&self, senders: &[String], bytes: u64) -> bool {
        self.allows_on(&today(), senders, bytes)
    }

    pub(super) fn record(&self, senders: &[String], bytes: u64) {
        self.record_on(&today(), senders, bytes);
    }

    fn allows_on(&self, day: &str, senders: &[String], bytes: u64) -> bool {
        let mut counts = lock(&self.counts);
        let counts = on(&mut counts, day);
        senders.iter().all(|sender| {
            let (messages, sent) = counts.get(sender).copied().unwrap_or_default();
            messages < self.limits.messages_per_day && sent.saturating_add(bytes) <= self.limits.bytes_per_day
        })
    }

    fn record_on(&self, day: &str, senders: &[String], bytes: u64) {
        let mut counts = lock(&self.counts);
        let counts = on(&mut counts, day);
        for sender in senders {
            let count = counts.entry(sender.clone()).or_default();
            *count = (count.0.saturating_add(1), count.1.saturating_add(bytes));
        }
    }
}

/// The counts for `day`; a new day starts them again.
fn on<'a>(counts: &'a mut (String, Counts), day: &str) -> &'a mut Counts {
    if counts.0 != day {
        *counts = (day.to_owned(), HashMap::new());
    }
    &mut counts.1
}

fn today() -> String {
    Local::now().date_naive().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn senders(device: &str) -> Vec<String> {
        vec![device.to_owned(), "host 192.168.1.20".to_owned()]
    }

    #[test]
    fn a_sender_over_todays_count_is_turned_down_until_tomorrow() {
        let tally = Tally::new(Limits {
            messages_per_day: 2,
            bytes_per_day: 1 << 30,
        });
        let alice = senders("A");
        for _ in 0..2 {
            assert!(tally.allows_on("2026-12-11", &alice, 0));
            tally.record_on("2026-12-11", &alice, 0);
        }
        assert!(!tally.allows_on("2026-12-11", &alice, 0));
        assert!(tally.allows_on("2026-12-12", &alice, 0));
    }

    #[test]
    fn bytes_count_too() {
        let tally = Tally::new(Limits {
            messages_per_day: 500,
            bytes_per_day: 1000,
        });
        let alice = senders("A");
        tally.record_on("2026-12-11", &alice, 800);
        assert!(tally.allows_on("2026-12-11", &alice, 200));
        assert!(!tally.allows_on("2026-12-11", &alice, 201));
    }

    #[test]
    fn new_device_ids_from_one_host_share_its_day() {
        let tally = Tally::new(Limits {
            messages_per_day: 1,
            bytes_per_day: 1 << 30,
        });
        tally.record_on("2026-12-11", &senders("A"), 0);
        assert!(!tally.allows_on("2026-12-11", &senders("B"), 0));
        assert!(tally.allows_on("2026-12-11", &["C".to_owned(), "host 192.168.1.21".to_owned()], 0));
    }
}
