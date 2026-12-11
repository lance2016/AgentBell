//! The dazi peer protocol, as `docs/protocol.md` describes it: frames, device keys and
//! cards, sealing, envelopes, and one exchange over any byte stream. No networking here,
//! so every part is tested over in-memory streams.

mod envelope;
mod error;
mod exchange;
mod frame;
mod keys;
mod seal;

pub use envelope::{is_device_id, is_file_name, sha256_hex, Attachment, Envelope, Refusal, Reply};
pub use error::WireError;
pub use exchange::{deliver, probe, serve, Inbound, Sender, Served, CHUNK};
pub use frame::{read_frame, write_frame, MAX_FRAME};
pub use keys::{Card, DeviceKeys};

/// The protocol version both sides write in `v`.
pub const VERSION: u32 = 1;
