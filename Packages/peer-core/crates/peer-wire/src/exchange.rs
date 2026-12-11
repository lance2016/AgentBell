//! One exchange on one connection: a probe for a card, or one sealed message with its
//! attachments. Steps and checks follow `docs/protocol.md` sections 4 and 5.

use std::io::{self, Read, Write};

use chrono::{DateTime, SecondsFormat, Utc};
use ed25519_dalek::Signature;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};

use crate::envelope::hex;
use crate::keys::{decode32, encode, random32, verifying_key};
use crate::seal::{derive, Direction};
use crate::{
    is_device_id, read_frame, write_frame, Attachment, Card, DeviceKeys, Envelope, Refusal, Reply, WireError,
    VERSION,
};

/// The most plain bytes one attachment frame carries: 256 KiB.
pub const CHUNK: usize = 256 * 1024;
const MESSAGE_CONTEXT: &[u8] = b"dazi/1 message\n";
const SIGNATURE_LENGTH: usize = 64;
/// How far the opening frame's time may be from the receiver's clock, either way.
const MAX_CLOCK_SKEW_SECONDS: i64 = 10 * 60;

#[derive(Deserialize)]
struct Opening {
    #[serde(rename = "type")]
    kind: String,
    v: u32,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct OpenHeader {
    #[serde(rename = "type")]
    kind: String,
    v: u32,
    from: String,
    to: String,
    sign_key: String,
    eph: String,
    /// When the frame was written, RFC 3339 UTC. Signed with the rest, so a message that
    /// was refused cannot be played again much later.
    at: String,
}

/// The device a message came from, as its opening frame names it. The signature proves
/// the message was made with `sign_key`; whether that key is the one this device was
/// first seen with is for the receiver's trust store.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sender {
    pub id: String,
    pub sign_key: String,
}

/// What a receiver decides, once a message is opened and its signature checked.
pub trait Inbound {
    /// Whether to take the message, and which of its attachments are still missing.
    fn check(&mut self, sender: &Sender, envelope: &Envelope) -> Result<Vec<String>, Refusal>;
    /// One missing attachment's bytes. Read to the end: the reader then fails when the
    /// bytes do not match the manifest, and the exchange is refused.
    fn receive(&mut self, attachment: &Attachment, content: &mut dyn Read) -> Result<(), Refusal>;
    /// Keeps the message once every missing attachment is in.
    fn keep(&mut self, sender: &Sender, envelope: &Envelope) -> Result<(), Refusal>;
}

/// How a served connection ended.
#[derive(Debug, PartialEq, Eq)]
pub enum Served {
    Probed,
    Kept,
    Refused(Refusal),
}

/// Asks a device for its card and checks the card's own signature.
pub fn probe<S: Read + Write>(stream: &mut S) -> Result<Card, WireError> {
    let request = serde_json::json!({ "type": "probe", "v": VERSION });
    write_frame(stream, &serde_json::to_vec(&request).expect("json"))?;
    let answer = read_frame(stream)?;
    if let Ok(card) = serde_json::from_slice::<Card>(&answer) {
        card.verify()?;
        return Ok(card);
    }
    match Reply::parse(&answer) {
        Some(Reply::Refused(refusal)) => Err(WireError::Unconfirmed(refusal)),
        _ => Err(WireError::Malformed("probe answer")),
    }
}

/// Sends one message to the device behind `peer`, then whatever attachments it asks
/// for. `content` opens an attachment's bytes; they are sent as they are, the receiver
/// checks them against the manifest.
pub fn deliver<S: Read + Write>(
    stream: &mut S,
    keys: &DeviceKeys,
    my_id: &str,
    peer: &Card,
    envelope: &Envelope,
    mut content: impl FnMut(&Attachment) -> io::Result<Box<dyn Read>>,
) -> Result<(), WireError> {
    let peer_box = peer.box_public().ok_or(WireError::Malformed("card box key"))?;
    let ephemeral = StaticSecret::from(random32());
    let header = OpenHeader {
        kind: "open".into(),
        v: VERSION,
        from: my_id.to_owned(),
        to: peer.id.clone(),
        sign_key: keys.sign_public(),
        eph: encode(PublicKey::from(&ephemeral).as_bytes()),
        at: Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
    };
    let header = serde_json::to_vec(&header).expect("json");
    let shared = ephemeral.diffie_hellman(&peer_box);
    if !shared.was_contributory() {
        return Err(WireError::Malformed("card box key"));
    }
    let (mut send, mut reply) = derive(shared.as_bytes(), &header);

    let body = envelope.to_bytes();
    let mut plain = keys.sign(&signed(&header, &body)).to_bytes().to_vec();
    plain.extend_from_slice(&body);
    write_frame(stream, &header)?;
    write_frame(stream, &send.seal(&plain))?;

    let need = match read_reply(stream, &mut reply)? {
        Reply::Kept => return Ok(()),
        Reply::Refused(refusal) => return Err(WireError::Refused(refusal)),
        Reply::Need(need) => need,
    };
    let manifest_order: Vec<&Attachment> = envelope
        .attachments
        .iter()
        .filter(|a| need.contains(&a.sha256))
        .collect();
    if manifest_order.iter().map(|a| &a.sha256).ne(need.iter()) {
        return Err(WireError::Malformed("asked for attachments not in the manifest"));
    }
    for attachment in manifest_order {
        let source = content(attachment).map_err(WireError::Source)?;
        if let Err(error) = send_attachment(stream, &mut send, attachment, source) {
            // A receiver that gives up midway may have answered and closed before all the
            // chunks were written: its reason is worth more than the broken pipe.
            if matches!(error, WireError::Io(_)) {
                if let Ok(Reply::Refused(refusal)) = read_reply(stream, &mut reply) {
                    return Err(WireError::Refused(refusal));
                }
            }
            return Err(error);
        }
    }
    match read_reply(stream, &mut reply)? {
        Reply::Kept => Ok(()),
        Reply::Refused(refusal) => Err(WireError::Refused(refusal)),
        Reply::Need(_) => Err(WireError::Malformed("asked for attachments twice")),
    }
}

/// Answers one connection: a probe with this device's card, or a message through
/// `inbound`. A refusal is written to the other side and returned, not raised.
pub fn serve<S: Read + Write>(
    stream: &mut S,
    keys: &DeviceKeys,
    card: &Card,
    inbound: &mut impl Inbound,
) -> Result<Served, WireError> {
    let header = read_frame(stream)?;
    let Ok(opening) = serde_json::from_slice::<Opening>(&header) else {
        return refuse_plain(stream, Refusal::invalid("看不懂的开头"));
    };
    if opening.v != VERSION {
        return refuse_plain(stream, Refusal::new("version_mismatch", "协议版本不同"));
    }
    match opening.kind.as_str() {
        "probe" => {
            write_frame(stream, &serde_json::to_vec(card).expect("json"))?;
            Ok(Served::Probed)
        }
        "open" => receive(stream, keys, card, &header, inbound),
        _ => refuse_plain(stream, Refusal::invalid("看不懂的开头")),
    }
}

fn receive<S: Read + Write>(
    stream: &mut S,
    keys: &DeviceKeys,
    card: &Card,
    header: &[u8],
    inbound: &mut impl Inbound,
) -> Result<Served, WireError> {
    // The sender writes both frames before it reads, so read both before answering:
    // closing early would leave it a broken pipe instead of the reason.
    let sealed = read_frame(stream)?;
    let Ok(open) = serde_json::from_slice::<OpenHeader>(header) else {
        return refuse_plain(stream, Refusal::invalid("看不懂的开头"));
    };
    if open.to != card.id {
        return refuse_plain(stream, Refusal::unverified("这条消息不是发给本机的"));
    }
    let (Some(sign_key), Some(eph)) = (verifying_key(&open.sign_key), decode32(&open.eph)) else {
        return refuse_plain(stream, Refusal::invalid("看不懂的开头"));
    };
    if !is_device_id(&open.from) {
        return refuse_plain(stream, Refusal::invalid("看不懂的开头"));
    }
    let shared = keys.box_secret_key().diffie_hellman(&PublicKey::from(eph));
    if !shared.was_contributory() {
        return refuse_plain(stream, Refusal::invalid("看不懂的开头"));
    }
    let (mut send, mut reply) = derive(shared.as_bytes(), header);

    let Some(plain) = send.open(&sealed) else {
        return refuse_plain(
            stream,
            Refusal::unverified("解不开这条消息，对方可能拿着本机旧的密钥"),
        );
    };
    if plain.len() <= SIGNATURE_LENGTH {
        return refuse_sealed(stream, &mut reply, Refusal::invalid("消息格式不对"));
    }
    let (signature, body) = plain.split_at(SIGNATURE_LENGTH);
    let signature = Signature::from_bytes(signature.try_into().expect("64 bytes"));
    if sign_key.verify_strict(&signed(header, body), &signature).is_err() {
        return refuse_sealed(stream, &mut reply, Refusal::unverified("签名不对"));
    }
    if !is_recent(&open.at) {
        return refuse_sealed(
            stream,
            &mut reply,
            Refusal::new("clock_skew", "两台电脑的时间差超过 10 分钟"),
        );
    }
    let envelope = match serde_json::from_slice::<Envelope>(body) {
        Ok(envelope) => envelope,
        Err(_) => return refuse_sealed(stream, &mut reply, Refusal::invalid("消息格式不对")),
    };
    if let Err(refusal) = envelope.validate() {
        return refuse_sealed(stream, &mut reply, refusal);
    }

    let sender = Sender {
        id: open.from,
        sign_key: open.sign_key,
    };
    let need = match inbound.check(&sender, &envelope) {
        Ok(need) => need,
        Err(refusal) => return refuse_sealed(stream, &mut reply, refusal),
    };
    let need: Vec<&Attachment> = envelope
        .attachments
        .iter()
        .filter(|a| need.contains(&a.sha256))
        .collect();
    if !need.is_empty() {
        let digests = need.iter().map(|a| a.sha256.clone()).collect();
        write_frame(stream, &reply.seal(&Reply::Need(digests).to_bytes()))?;
        for (index, attachment) in need.iter().enumerate() {
            let mut reader = ChunkReader::new(stream, &mut send, attachment);
            let taken = inbound.receive(attachment, &mut reader);
            let (failed, verified, left) = (reader.failed, reader.verified, reader.frames_left());
            if failed {
                return refuse_sealed(stream, &mut reply, Refusal::invalid("附件和清单对不上"));
            }
            let refusal = match taken {
                Err(refusal) => refusal,
                Ok(()) if !verified => Refusal::invalid("附件没有收完"),
                Ok(()) => continue,
            };
            // The sender is still writing chunks. Read them, so it is reading when the
            // reason comes instead of writing into a closed connection.
            let later: u64 = need[index + 1..]
                .iter()
                .map(|a| a.size.div_ceil(CHUNK as u64))
                .sum();
            for _ in 0..left + later {
                read_frame(stream)?;
            }
            return refuse_sealed(stream, &mut reply, refusal);
        }
    }
    match inbound.keep(&sender, &envelope) {
        Ok(()) => {
            write_frame(stream, &reply.seal(&Reply::Kept.to_bytes()))?;
            Ok(Served::Kept)
        }
        Err(refusal) => refuse_sealed(stream, &mut reply, refusal),
    }
}

fn signed(header: &[u8], body: &[u8]) -> Vec<u8> {
    [MESSAGE_CONTEXT, header, body].concat()
}

/// A sealed reply, or a plain one that may only say no.
fn read_reply<S: Read>(stream: &mut S, reply: &mut Direction) -> Result<Reply, WireError> {
    let frame = read_frame(stream)?;
    if let Some(plain) = reply.open(&frame) {
        return Reply::parse(&plain).ok_or(WireError::Malformed("reply"));
    }
    match Reply::parse(&frame) {
        Some(Reply::Refused(refusal)) => Err(WireError::Unconfirmed(refusal)),
        _ => Err(WireError::Malformed("reply is neither sealed nor a refusal")),
    }
}

fn refuse_plain<S: Write>(stream: &mut S, refusal: Refusal) -> Result<Served, WireError> {
    write_frame(stream, &Reply::Refused(refusal.clone()).to_bytes())?;
    Ok(Served::Refused(refusal))
}

fn refuse_sealed<S: Write>(
    stream: &mut S,
    reply: &mut Direction,
    refusal: Refusal,
) -> Result<Served, WireError> {
    write_frame(stream, &reply.seal(&Reply::Refused(refusal.clone()).to_bytes()))?;
    Ok(Served::Refused(refusal))
}

fn send_attachment<S: Write>(
    stream: &mut S,
    send: &mut Direction,
    attachment: &Attachment,
    mut content: Box<dyn Read>,
) -> Result<(), WireError> {
    let mut remaining = attachment.size;
    let mut buffer = vec![0u8; CHUNK];
    while remaining > 0 {
        let length = remaining.min(CHUNK as u64) as usize;
        content
            .read_exact(&mut buffer[..length])
            .map_err(WireError::Source)?;
        write_frame(stream, &send.seal(&buffer[..length]))?;
        remaining -= length as u64;
    }
    Ok(())
}

/// One attachment's sealed frames as a plain byte stream. At the end it checks the
/// digest before it reports end of file.
struct ChunkReader<'a, S> {
    stream: &'a mut S,
    send: &'a mut Direction,
    expected: &'a str,
    remaining: u64,
    chunk: Vec<u8>,
    at: usize,
    hasher: Sha256,
    verified: bool,
    failed: bool,
}

impl<'a, S: Read> ChunkReader<'a, S> {
    fn new(stream: &'a mut S, send: &'a mut Direction, attachment: &'a Attachment) -> Self {
        Self {
            stream,
            send,
            expected: &attachment.sha256,
            remaining: attachment.size,
            chunk: Vec::new(),
            at: 0,
            hasher: Sha256::new(),
            verified: false,
            failed: false,
        }
    }

    /// Frames of this attachment not read yet.
    fn frames_left(&self) -> u64 {
        self.remaining.div_ceil(CHUNK as u64)
    }

    fn next_chunk(&mut self) -> io::Result<()> {
        let frame = read_frame(self.stream)?;
        let plain = self
            .send
            .open(&frame)
            .ok_or_else(|| invalid_data("attachment frame does not open"))?;
        if plain.len() as u64 != self.remaining.min(CHUNK as u64) {
            return Err(invalid_data("attachment frame has the wrong length"));
        }
        self.hasher.update(&plain);
        self.remaining -= plain.len() as u64;
        self.chunk = plain;
        self.at = 0;
        Ok(())
    }

    fn finish(&mut self) -> io::Result<()> {
        if !self.verified {
            if hex(&std::mem::take(&mut self.hasher).finalize()) != self.expected {
                return Err(invalid_data("attachment does not match its digest"));
            }
            self.verified = true;
        }
        Ok(())
    }
}

impl<S: Read> Read for ChunkReader<'_, S> {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        if self.at == self.chunk.len() {
            let step = if self.remaining == 0 {
                self.finish()
            } else {
                self.next_chunk()
            };
            if let Err(error) = step {
                self.failed = true;
                return Err(error);
            }
            if self.remaining == 0 && self.at == self.chunk.len() {
                return Ok(0);
            }
        }
        let length = out.len().min(self.chunk.len() - self.at);
        out[..length].copy_from_slice(&self.chunk[self.at..self.at + length]);
        self.at += length;
        Ok(length)
    }
}

fn is_recent(at: &str) -> bool {
    DateTime::parse_from_rfc3339(at)
        .is_ok_and(|at| Utc::now().signed_duration_since(at).num_seconds().abs() <= MAX_CLOCK_SKEW_SECONDS)
}

fn invalid_data(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message.to_owned())
}

#[cfg(test)]
mod tests;
