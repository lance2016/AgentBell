//! What an app holds to take part: its identity and keys, who it trusts, the people
//! around, a log of messages, an outbox for whoever is offline, and attachments kept by
//! digest. The user interface is up to the app.

pub mod kinds;
mod names;
mod node;
mod store;

use std::fmt;
use std::io;

use peer_wire::WireError;

pub use node::{
    is_retryable, Delivery, Draft, Event, Host, Limits, Node, Options, Peer, Profile, Sent, AVATAR_KEY,
    OUTBOX_LIFETIME,
};
pub use store::{Direction, Queued, Record, State, Store};

#[derive(Debug)]
pub enum Error {
    Io(io::Error),
    /// The other side could not be reached, or the connection broke.
    Unreachable(io::Error),
    Wire(WireError),
    /// No one by that name or id.
    NotFound(String),
    /// Several matched; each described as "name (id start)".
    Ambiguous(Vec<String>),
    /// The device now signs with another key than the one first seen: it was set up again,
    /// or someone else is using its id.
    KeyChanged(String),
    /// The receiver does not take this kind: its app is older, or another app.
    Outdated(String),
    Invalid(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(f, "{error}"),
            Self::Unreachable(error) => write!(f, "连不上对方：{error}"),
            Self::Wire(WireError::Refused(refusal)) if !refusal.error.is_empty() => {
                write!(f, "对方拒收：{}", refusal.error)
            }
            Self::Wire(WireError::Unconfirmed(refusal)) => {
                write!(
                    f,
                    "对方拒收（这条拒收没有加密，不一定是对方发的）：{}",
                    refusal.error
                )
            }
            Self::Wire(error) => write!(f, "{error}"),
            Self::NotFound(query) => write!(f, "找不到「{query}」"),
            Self::Ambiguous(names) => write!(f, "有好几个对得上：{}", names.join("、")),
            Self::KeyChanged(name) => {
                write!(
                    f,
                    "{name} 的密钥变了：可能重装过，也可能有人冒充。确认是本人后，再重新信任这台设备"
                )
            }
            Self::Outdated(name) => write!(f, "{name} 的版本太旧，还收不了这种消息，请对方更新到最新版"),
            Self::Invalid(reason) => write!(f, "{reason}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<WireError> for Error {
    fn from(error: WireError) -> Self {
        match error {
            WireError::Io(error) => Self::Unreachable(error),
            WireError::Source(error) => Self::Io(error),
            other => Self::Wire(other),
        }
    }
}
