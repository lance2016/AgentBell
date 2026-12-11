use chacha20poly1305::aead::Aead;
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;

const SEND_INFO: &[u8] = b"dazi/1 send";
const REPLY_INFO: &[u8] = b"dazi/1 reply";

/// One direction of a sealed exchange: a ChaCha20-Poly1305 key and a frame counter that
/// becomes the nonce.
pub(crate) struct Direction {
    cipher: ChaCha20Poly1305,
    counter: u64,
}

impl Direction {
    fn new(key: [u8; 32]) -> Self {
        Self {
            cipher: ChaCha20Poly1305::new_from_slice(&key).expect("32-byte key"),
            counter: 0,
        }
    }

    fn nonce(&self) -> Nonce {
        let mut bytes = [0u8; 12];
        bytes[4..].copy_from_slice(&self.counter.to_be_bytes());
        Nonce::from(bytes)
    }

    pub(crate) fn seal(&mut self, plain: &[u8]) -> Vec<u8> {
        let sealed = self
            .cipher
            .encrypt(&self.nonce(), plain)
            .expect("encryption cannot fail");
        self.counter += 1;
        sealed
    }

    /// The plain bytes, or nil when the frame was not sealed with this key and counter.
    /// The counter moves only on success.
    pub(crate) fn open(&mut self, sealed: &[u8]) -> Option<Vec<u8>> {
        let plain = self.cipher.decrypt(&self.nonce(), sealed).ok()?;
        self.counter += 1;
        Some(plain)
    }
}

/// The two directions of an exchange, from the shared secret and the opening frame's
/// exact bytes.
pub(crate) fn derive(shared: &[u8; 32], header: &[u8]) -> (Direction, Direction) {
    let hkdf = Hkdf::<Sha256>::new(Some(header), shared);
    let mut send = [0u8; 32];
    let mut reply = [0u8; 32];
    hkdf.expand(SEND_INFO, &mut send)
        .expect("32 bytes is a valid length");
    hkdf.expand(REPLY_INFO, &mut reply)
        .expect("32 bytes is a valid length");
    (Direction::new(send), Direction::new(reply))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_sides_agree_and_directions_differ() {
        let (mut send, mut reply) = derive(&[7; 32], b"header");
        let (mut their_send, mut their_reply) = derive(&[7; 32], b"header");
        let sealed = send.seal(b"hi");
        assert_eq!(their_send.open(&sealed).unwrap(), b"hi");
        let answer = their_reply.seal(b"{}");
        assert!(send.open(&answer).is_none(), "send key must not open replies");
        assert_eq!(reply.open(&answer).unwrap(), b"{}");
    }

    #[test]
    fn replayed_frame_fails_after_counter_moves() {
        let (mut send, _) = derive(&[1; 32], b"h");
        let (mut theirs, _) = derive(&[1; 32], b"h");
        let first = send.seal(b"one");
        assert!(theirs.open(&first).is_some());
        assert!(theirs.open(&first).is_none());
    }

    #[test]
    fn other_header_gives_other_keys() {
        let (mut send, _) = derive(&[1; 32], b"h1");
        let (mut theirs, _) = derive(&[1; 32], b"h2");
        assert!(theirs.open(&send.seal(b"x")).is_none());
    }
}
