use std::fmt;
use std::io;

use crate::Refusal;

/// Why an exchange did not end with the message kept.
#[derive(Debug)]
pub enum WireError {
    /// The connection failed or timed out.
    Io(io::Error),
    /// The other side said no, with a reason, in a sealed reply: it is the device the
    /// message was for.
    Refused(Refusal),
    /// A no in plain text. Anyone on the network could have written it, so it proves
    /// nothing; a sender should not give up on a message because of it.
    Unconfirmed(Refusal),
    /// An attachment's own bytes could not be read on this side.
    Source(io::Error),
    /// The other side sent something this side cannot accept.
    Malformed(&'static str),
}

impl fmt::Display for WireError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io(error) => write!(f, "connection failed: {error}"),
            Self::Refused(refusal) => write!(f, "refused ({}): {}", refusal.code, refusal.error),
            Self::Unconfirmed(refusal) => {
                write!(f, "unconfirmed refusal ({}): {}", refusal.code, refusal.error)
            }
            Self::Source(error) => write!(f, "attachment could not be read: {error}"),
            Self::Malformed(what) => write!(f, "malformed: {what}"),
        }
    }
}

impl std::error::Error for WireError {}

impl From<io::Error> for WireError {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}
