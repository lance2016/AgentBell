//! What an app hands a node and gets back from it.

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use peer_wire::{Attachment, Envelope, Refusal, Sender};
use serde_json::{Map, Value};

use crate::store::Record;

/// What an app decides about messages coming in. Called on the connection's thread.
pub trait Host: Send + Sync {
    /// The kinds it takes; the device's card tells senders.
    fn kinds(&self) -> Vec<String>;
    /// Whether to take the message, before its attachments come.
    fn check(&self, from: &Sender, envelope: &Envelope) -> Result<(), Refusal>;
    /// Keeps the message, once its attachments are in the blob store. Refused, the
    /// message is not remembered as seen, so the sender's next try is checked afresh.
    fn keep(&self, from: &Sender, envelope: &Envelope) -> Result<(), Refusal>;
}

pub struct Options {
    pub host: Arc<dyn Host>,
    /// The largest attachment taken; 0 takes none.
    pub max_attachment: u64,
    /// Whether what goes out is written to `log.jsonl`: an app with its own record of
    /// sent messages leaves it off.
    pub log_sent: bool,
    /// How long a message waits in the outbox before it is given up on.
    pub outbox_lifetime: Duration,
    /// The device id a new identity takes, such as one the app already used.
    pub device_id: Option<String>,
    /// How much one sender may send in a day before the rest is turned down.
    pub limits: Limits,
}

/// A day's limits for one sender: its device id, and the address it sends from, so
/// making up device ids does not make up new days.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Limits {
    pub messages_per_day: u32,
    pub bytes_per_day: u64,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            messages_per_day: 500,
            bytes_per_day: 1 << 30,
        }
    }
}

/// How the device shows itself: on its card, in its messages and on the network.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Profile {
    pub name: String,
    pub avatar: Option<String>,
    /// The app's own TXT entries, such as a status.
    pub extras: BTreeMap<String, String>,
}

/// Someone this device can send to.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Peer {
    pub id: String,
    pub name: String,
    pub avatar: Option<String>,
    /// Their app's own TXT entries.
    pub properties: BTreeMap<String, String>,
    /// Empty while they are offline: sending then goes to the outbox.
    pub addresses: Vec<SocketAddr>,
}

/// What happened, for whoever shows it.
#[derive(Clone, Debug)]
pub enum Event {
    PeerFound(Peer),
    /// Their name, avatar, entries or addresses changed.
    PeerChanged(Peer),
    PeerLost(Peer),
    /// The host kept a message.
    Received {
        from: String,
        envelope: Envelope,
    },
    /// A message left the outbox: delivered, or given up on.
    Settled(Record),
    /// How much of a message's attachments has gone out on this try, in bytes.
    Progress {
        id: String,
        sent: u64,
        total: u64,
    },
    Problem(String),
}

/// How a send ended without an error.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Sent {
    Delivered,
    /// The receiver could not be reached; the message waits in the outbox.
    Queued(String),
}

/// What a sender does when the way to the receiver fails.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Delivery {
    /// One try: worth nothing later, such as a poke.
    Once,
    /// A couple more tries within seconds, while the receiver may still be there.
    Retry,
    /// One try, then the outbox until the receiver is back.
    Queue,
}

/// A message before the node signs it with its name.
#[derive(Clone, Debug, Default)]
pub struct Draft {
    /// A fresh one when none is given.
    pub id: Option<String>,
    pub kind: String,
    pub body: Map<String, Value>,
    /// Already in the blob store.
    pub attachments: Vec<Attachment>,
}
