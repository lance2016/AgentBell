//! Asking the network again who is around. mDNS asks less and less often, up to once an
//! hour, and a device announces itself only as it starts: one whose announcement was
//! lost stays unseen, though it can send and take messages. A message from it, or one
//! for it, is a reason to ask again.

use std::thread;
use std::time::{Duration, Instant};

use super::{lock, Event, Node, Peer};

/// Asked again at most this often for a message from or for someone unseen.
pub(super) const SEARCH_GAP: Duration = Duration::from_secs(10);
/// Asked again at least this often, in case an announcement was lost with no message
/// to show it.
pub(super) const SEARCH_EVERY: Duration = Duration::from_secs(5 * 60);

impl Node {
    /// Asks the network who is around, unless it was asked within `gap`.
    pub(super) fn search_again(&self, gap: Duration) {
        let mut network = lock(&self.shared.network);
        if network.searched.is_some_and(|at| at.elapsed() < gap) {
            return;
        }
        network.searched = Some(Instant::now());
        let Some(discovery) = &network.discovery else {
            return;
        };
        if let Err(error) = discovery.search_again() {
            drop(network);
            self.emit(Event::Problem(format!("没能重新找人：{error}")));
        }
    }

    /// The device with this id, asking the network again and waiting up to `wait` when
    /// it is not online; still offline if it does not show up by then.
    pub fn look_for(&self, id: &str, wait: Duration) -> Peer {
        let started = Instant::now();
        let mut peer = self.peer(id);
        if peer.addresses.is_empty() {
            self.search_again(SEARCH_GAP);
        }
        while peer.addresses.is_empty() && started.elapsed() < wait {
            thread::sleep(Duration::from_millis(100));
            peer = self.peer(id);
        }
        peer
    }
}
