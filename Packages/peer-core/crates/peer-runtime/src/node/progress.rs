//! How far a message's attachments have gone out, told as `Event::Progress` often enough
//! for a progress bar and no more.

use std::io::{self, Read};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

use peer_wire::Envelope;

use super::{Event, Node};

/// Steps smaller than this are not told, however large the attachments.
const MIN_STEP: u64 = 64 * 1024;

/// What one try has sent so far, across all of the message's attachments.
pub(super) struct Tracker {
    node: Node,
    id: String,
    total: u64,
    step: u64,
    sent: AtomicU64,
    told: AtomicU64,
}

impl Tracker {
    pub(super) fn new(node: Node, envelope: &Envelope) -> Self {
        let total = envelope.attachments.iter().map(|a| a.size).sum();
        Self {
            node,
            id: envelope.id.clone(),
            total,
            // About a hundred steps for a large file.
            step: (total / 100).max(MIN_STEP),
            sent: AtomicU64::new(0),
            told: AtomicU64::new(0),
        }
    }

    fn add(&self, bytes: u64) {
        let sent = self.sent.fetch_add(bytes, Ordering::SeqCst) + bytes;
        let told = self.told.load(Ordering::SeqCst);
        let done = sent >= self.total;
        if (sent - told >= self.step || done)
            && self
                .told
                .compare_exchange(told, sent, Ordering::SeqCst, Ordering::SeqCst)
                .is_ok()
        {
            self.node.emit(Event::Progress {
                id: self.id.clone(),
                sent: sent.min(self.total),
                total: self.total,
            });
        }
    }
}

/// An attachment's content, counted into its message's tracker as it is read.
pub(super) struct Counted<R> {
    inner: R,
    tracker: Arc<Tracker>,
}

impl<R> Counted<R> {
    pub(super) fn new(inner: R, tracker: Arc<Tracker>) -> Self {
        Self { inner, tracker }
    }
}

impl<R: Read> Read for Counted<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let read = self.inner.read(buf)?;
        if read > 0 {
            self.tracker.add(read as u64);
        }
        Ok(read)
    }
}
