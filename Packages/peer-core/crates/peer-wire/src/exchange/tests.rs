use std::collections::HashMap;
use std::io::Read;
use std::net::{TcpListener, TcpStream};
use std::thread;

use chrono::{SecondsFormat, Utc};
use serde_json::Map;

use super::*;
use crate::sha256_hex;

const ALICE: &str = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";
const BOB: &str = "6B0E2F1C-7A90-4E57-9A2D-0F8D6A523C1B";

/// A receiver that keeps everything in memory.
#[derive(Default)]
struct Memory {
    kept: Vec<(Sender, Envelope)>,
    files: HashMap<String, Vec<u8>>,
    refuse: Option<Refusal>,
    /// Gives up on attachments after this many bytes, as a full disk would.
    disk_full_after: Option<usize>,
}

impl Inbound for Memory {
    fn check(&mut self, _: &Sender, envelope: &Envelope) -> Result<Vec<String>, Refusal> {
        if let Some(refusal) = self.refuse.clone() {
            return Err(refusal);
        }
        Ok(envelope
            .attachments
            .iter()
            .filter(|a| !self.files.contains_key(&a.sha256))
            .map(|a| a.sha256.clone())
            .collect())
    }

    fn receive(&mut self, attachment: &Attachment, content: &mut dyn Read) -> Result<(), Refusal> {
        if let Some(limit) = self.disk_full_after {
            let mut some = vec![0u8; limit];
            content
                .read_exact(&mut some)
                .map_err(|_| Refusal::invalid("bad attachment"))?;
            return Err(Refusal::new("not_saved", "disk full"));
        }
        let mut bytes = Vec::new();
        content
            .read_to_end(&mut bytes)
            .map_err(|_| Refusal::invalid("bad attachment"))?;
        self.files.insert(attachment.sha256.clone(), bytes);
        Ok(())
    }

    fn keep(&mut self, sender: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        self.kept.push((sender.clone(), envelope.clone()));
        Ok(())
    }
}

struct Device {
    keys: DeviceKeys,
    card: Card,
}

fn device(id: &str, name: &str) -> Device {
    let keys = DeviceKeys::generate();
    let card = keys.card(id, name);
    Device { keys, card }
}

/// Serves one connection on a fresh port in a thread; gives the client stream and a
/// handle that returns how it ended plus the receiver.
fn serve_once(bob: Device, mut memory: Memory) -> (TcpStream, thread::JoinHandle<(Served, Memory)>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let handle = thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let served = serve(&mut stream, &bob.keys, &bob.card, &mut memory).unwrap();
        (served, memory)
    });
    (TcpStream::connect(address).unwrap(), handle)
}

fn text(body: &str) -> Envelope {
    let mut fields = Map::new();
    fields.insert("text".into(), body.into());
    Envelope::new("text", "认真的水獭", fields, vec![])
}

fn file(bytes: &[u8], name: &str) -> Envelope {
    let attachment = Attachment {
        sha256: sha256_hex(bytes),
        size: bytes.len() as u64,
        mime: "application/octet-stream".into(),
        name: Some(name.into()),
        ..Default::default()
    };
    Envelope::new("file", "认真的水獭", Map::new(), vec![attachment])
}

fn no_content(_: &Attachment) -> io::Result<Box<dyn Read>> {
    panic!("no attachment was expected")
}

#[test]
fn probe_returns_the_card() {
    let bob = device(BOB, "好奇的海豹");
    let expected = bob.card.clone();
    let (mut stream, handle) = serve_once(bob, Memory::default());
    assert_eq!(probe(&mut stream).unwrap(), expected);
    assert_eq!(handle.join().unwrap().0, Served::Probed);
}

#[test]
fn text_is_kept_with_its_sender() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let envelope = text("你好 / hello 👋");
    deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, no_content).unwrap();
    let (served, memory) = handle.join().unwrap();
    assert_eq!(served, Served::Kept);
    let (sender, kept) = &memory.kept[0];
    assert_eq!(
        sender,
        &Sender {
            id: ALICE.into(),
            sign_key: alice.keys.sign_public()
        }
    );
    assert_eq!(kept, &envelope);
}

#[test]
fn attachment_spanning_several_frames_arrives_whole() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let bytes: Vec<u8> = (0..(CHUNK * 2 + 1234)).map(|i| (i % 251) as u8).collect();
    let envelope = file(&bytes, "build.log");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let source = bytes.clone();
    deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, move |_| {
        Ok(Box::new(io::Cursor::new(source.clone())))
    })
    .unwrap();
    let (served, memory) = handle.join().unwrap();
    assert_eq!(served, Served::Kept);
    assert_eq!(memory.files[&sha256_hex(&bytes)], bytes);
}

#[test]
fn attachment_the_receiver_has_is_not_sent() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let envelope = file(b"same sticker", "a.png");
    let mut memory = Memory::default();
    memory
        .files
        .insert(sha256_hex(b"same sticker"), b"same sticker".to_vec());
    let (mut stream, handle) = serve_once(bob, memory);
    deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, no_content).unwrap();
    assert_eq!(handle.join().unwrap().0, Served::Kept);
}

#[test]
fn wrong_attachment_bytes_are_refused() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let envelope = file(b"the real file", "a.txt");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let result = deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, |_| {
        Ok(Box::new(io::Cursor::new(b"not the file!".to_vec())))
    });
    assert!(matches!(result, Err(WireError::Refused(r)) if r.code == "invalid"));
    let (served, memory) = handle.join().unwrap();
    assert!(matches!(served, Served::Refused(_)));
    assert!(memory.kept.is_empty());
}

#[test]
fn receiver_refusal_reaches_the_sender() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let memory = Memory {
        refuse: Some(Refusal::new("unsupported_kind", "不认识")),
        ..Memory::default()
    };
    let (mut stream, handle) = serve_once(bob, memory);
    let result = deliver(&mut stream, &alice.keys, ALICE, &card, &text("hi"), no_content);
    assert!(matches!(result, Err(WireError::Refused(r)) if r.code == "unsupported_kind"));
    handle.join().unwrap();
}

#[test]
fn message_for_another_device_is_refused() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let carol = device("11111111-2222-3333-4444-555555555555", "安静的企鹅");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let result = deliver(
        &mut stream,
        &alice.keys,
        ALICE,
        &carol.card,
        &text("hi"),
        no_content,
    );
    assert!(matches!(result, Err(WireError::Unconfirmed(r)) if r.code == "unverified"));
    assert!(handle.join().unwrap().1.kept.is_empty());
}

#[test]
fn stale_box_key_is_refused_in_plain() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    // Bob reinstalled: same id, new keys; Alice still holds the old card.
    let old_card = DeviceKeys::generate().card(BOB, "好奇的海豹");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let result = deliver(
        &mut stream,
        &alice.keys,
        ALICE,
        &old_card,
        &text("hi"),
        no_content,
    );
    assert!(matches!(result, Err(WireError::Unconfirmed(r)) if r.code == "unverified"));
    handle.join().unwrap();
}

#[test]
fn signature_by_another_key_is_refused() {
    let alice = device(ALICE, "认真的水獭");
    let mallory = DeviceKeys::generate();
    let bob = device(BOB, "好奇的海豹");
    let peer_box = bob.card.box_public().unwrap();
    let (mut stream, handle) = serve_once(bob, Memory::default());

    // Claims Alice's sign key but signs with another one.
    let ephemeral = StaticSecret::from(random32());
    let header = serde_json::to_vec(&OpenHeader {
        kind: "open".into(),
        v: VERSION,
        from: ALICE.into(),
        to: BOB.into(),
        sign_key: alice.keys.sign_public(),
        eph: encode(PublicKey::from(&ephemeral).as_bytes()),
        at: Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
    })
    .unwrap();
    let (mut send, mut reply) = derive(ephemeral.diffie_hellman(&peer_box).as_bytes(), &header);
    let body = text("hi").to_bytes();
    let mut plain = mallory.sign(&signed(&header, &body)).to_bytes().to_vec();
    plain.extend_from_slice(&body);
    write_frame(&mut stream, &header).unwrap();
    write_frame(&mut stream, &send.seal(&plain)).unwrap();

    let answer = read_reply(&mut stream, &mut reply).unwrap();
    assert!(matches!(answer, Reply::Refused(r) if r.code == "unverified"));
    assert!(handle.join().unwrap().1.kept.is_empty());
}

#[test]
fn plain_yes_is_not_believed() {
    let (_, mut reply) = derive(&[3; 32], b"h");
    let mut frames = Vec::new();
    write_frame(&mut frames, b"{}").unwrap();
    assert!(read_reply(&mut frames.as_slice(), &mut reply).is_err());
}

#[test]
fn other_version_is_refused() {
    let bob = device(BOB, "好奇的海豹");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    write_frame(&mut stream, br#"{"type":"probe","v":2}"#).unwrap();
    let answer = Reply::parse(&read_frame(&mut stream).unwrap());
    assert!(matches!(answer, Some(Reply::Refused(r)) if r.code == "version_mismatch"));
    handle.join().unwrap();
}

/// Writes a properly signed message whose opening frame says it was written at `at`.
fn send_signed_at(stream: &mut TcpStream, alice: &Device, bob_card: &Card, at: &str) -> Reply {
    let ephemeral = StaticSecret::from(random32());
    let header = serde_json::to_vec(&OpenHeader {
        kind: "open".into(),
        v: VERSION,
        from: ALICE.into(),
        to: BOB.into(),
        sign_key: alice.keys.sign_public(),
        eph: encode(PublicKey::from(&ephemeral).as_bytes()),
        at: at.into(),
    })
    .unwrap();
    let shared = ephemeral.diffie_hellman(&bob_card.box_public().unwrap());
    let (mut send, mut reply) = derive(shared.as_bytes(), &header);
    let body = text("hi").to_bytes();
    let mut plain = alice.keys.sign(&signed(&header, &body)).to_bytes().to_vec();
    plain.extend_from_slice(&body);
    write_frame(stream, &header).unwrap();
    write_frame(stream, &send.seal(&plain)).unwrap();
    read_reply(stream, &mut reply).unwrap()
}

#[test]
fn old_message_played_again_is_refused() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let answer = send_signed_at(&mut stream, &alice, &card, "2026-01-01T00:00:00Z");
    assert!(matches!(answer, Reply::Refused(r) if r.code == "clock_skew"));
    assert!(handle.join().unwrap().1.kept.is_empty());
}

#[test]
fn refusal_midway_through_an_attachment_reaches_the_sender() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let bytes = vec![7u8; CHUNK * 3];
    let envelope = file(&bytes, "big.bin");
    let memory = Memory {
        disk_full_after: Some(10),
        ..Memory::default()
    };
    let (mut stream, handle) = serve_once(bob, memory);
    let result = deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, move |_| {
        Ok(Box::new(io::Cursor::new(bytes.clone())))
    });
    assert!(
        matches!(&result, Err(WireError::Refused(r)) if r.code == "not_saved"),
        "{result:?}"
    );
    assert!(handle.join().unwrap().1.kept.is_empty());
}

#[test]
fn unreadable_attachment_source_is_a_local_error() {
    let alice = device(ALICE, "认真的水獭");
    let bob = device(BOB, "好奇的海豹");
    let card = bob.card.clone();
    let envelope = file(b"0123456789", "a.txt");
    let (mut stream, handle) = serve_once(bob, Memory::default());
    let result = deliver(&mut stream, &alice.keys, ALICE, &card, &envelope, |_| {
        Ok(Box::new(io::Cursor::new(b"short".to_vec())))
    });
    assert!(matches!(result, Err(WireError::Source(_))));
    drop(stream);
    let _ = handle.join();
}
