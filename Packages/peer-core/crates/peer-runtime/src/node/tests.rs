//! Two or three nodes on this machine, talking over loopback. mDNS is left out: peers are
//! handed to each node as discovery would.

use std::net::{IpAddr, Ipv4Addr};
use std::path::Path;
use std::time::{Duration, Instant};

use peer_transport::Sighting;
use peer_wire::Sender;

use super::*;
use crate::kinds::{self, Chat};

const WAIT: Duration = Duration::from_secs(5);

fn temp_store() -> Store {
    Store::open(std::env::temp_dir().join(format!("dazi-node-{}", uuid::Uuid::new_v4()))).unwrap()
}

fn chat_node(store: Store) -> Node {
    let host = Arc::new(Chat::new(store.clone()));
    Node::open(
        store,
        Options {
            host,
            max_attachment: kinds::MAX_ATTACHMENT,
            log_sent: true,
            outbox_lifetime: OUTBOX_LIFETIME,
            device_id: None,
            limits: Limits::default(),
        },
    )
    .unwrap()
}

fn loopback(port: u16) -> Vec<SocketAddr> {
    vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port)]
}

/// A node that takes messages, and how to reach it.
fn listening() -> (Node, Peer) {
    listening_as(None)
}

fn listening_as(name: Option<&str>) -> (Node, Peer) {
    let store = temp_store();
    if let Some(name) = name {
        Node::rename(&store, name).unwrap();
    }
    let node = chat_node(store);
    let port = node.serve().unwrap();
    let peer = Peer {
        id: node.id().into(),
        name: node.name(),
        addresses: loopback(port),
        ..Peer::default()
    };
    (node, peer)
}

fn see(node: &Node, peer: &Peer) {
    node.on_seen(Seen::Found(Sighting {
        id: peer.id.clone(),
        name: peer.name.clone(),
        addresses: peer.addresses.clone(),
        properties: peer.properties.clone(),
    }));
}

fn next_received(events: &Receiver<Event>) -> Envelope {
    loop {
        match events.recv_timeout(WAIT).expect("an event") {
            Event::Received { envelope, .. } => return envelope,
            _ => continue,
        }
    }
}

fn text(node: &Node, to: &Peer, text: &str) -> Result<Sent, Error> {
    see(node, to);
    node.send(&to.id, kinds::message(text, None)?, Delivery::Queue)
}

#[test]
fn text_arrives_and_both_sides_log_it() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    let events = bob.events();

    assert_eq!(text(&alice, &bob_peer, "下午三点评审").unwrap(), Sent::Delivered);

    let envelope = next_received(&events);
    assert_eq!(envelope.text("text"), Some("下午三点评审"));
    let kept = bob.history().unwrap();
    assert_eq!((kept.len(), kept[0].peer.as_str()), (1, alice.id()));
    let sent = alice.history().unwrap();
    assert_eq!((sent.len(), sent[0].state), (1, State::Delivered));
}

#[test]
fn file_arrives_under_its_name() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    let events = bob.events();
    let bytes: Vec<u8> = (0..700_000u32).map(|i| (i % 253) as u8).collect();
    let path = alice.store().root().join("设计稿.sketch");
    std::fs::write(&path, &bytes).unwrap();

    see(&alice, &bob_peer);
    let draft = kinds::media(alice.store(), &path, "设计稿.sketch").unwrap();
    assert_eq!(
        alice.send(&bob_peer.id, draft, Delivery::Queue).unwrap(),
        Sent::Delivered
    );

    next_received(&events);
    let saved = bob.history().unwrap()[0].file.clone().expect("a saved file");
    assert_eq!(saved.file_name().unwrap(), "设计稿.sketch");
    assert_eq!(std::fs::read(saved).unwrap(), bytes);
}

#[test]
fn sending_a_file_tells_how_far_it_got() {
    let alice = chat_node(temp_store());
    let alice_events = alice.events();
    let (_bob, bob_peer) = listening();
    let path = alice.store().root().join("录屏.mov");
    std::fs::write(&path, vec![7u8; 700_000]).unwrap();

    see(&alice, &bob_peer);
    let id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let draft = Draft {
        id: Some(id.clone()),
        ..kinds::media(alice.store(), &path, "录屏.mov").unwrap()
    };
    alice.send(&bob_peer.id, draft, Delivery::Once).unwrap();

    let steps: Vec<(u64, u64)> = alice_events
        .try_iter()
        .filter_map(|event| match event {
            Event::Progress { id: of, sent, total } if of == id => Some((sent, total)),
            _ => None,
        })
        .collect();
    assert!(steps.len() > 1, "more than one step: {steps:?}");
    assert!(
        steps.windows(2).all(|w| w[0].0 < w[1].0),
        "only forward: {steps:?}"
    );
    assert_eq!(steps.last(), Some(&(700_000, 700_000)));
}

#[test]
fn same_message_twice_is_kept_once() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    let envelope = alice.envelope(kinds::message("只算一次", None).unwrap()).unwrap();
    alice.try_deliver(&bob_peer, &envelope).unwrap();
    alice.try_deliver(&bob_peer, &envelope).unwrap();
    assert_eq!(bob.store().log().unwrap().len(), 1);

    // Still once after a restart: the ids kept are on disk.
    let again = chat_node(Store::open(bob.store().root()).unwrap());
    let port = again.serve().unwrap();
    let again_peer = Peer {
        addresses: loopback(port),
        ..bob_peer
    };
    alice.try_deliver(&again_peer, &envelope).unwrap();
    assert_eq!(again.store().log().unwrap().len(), 1);
}

#[test]
fn offline_message_waits_then_goes_when_they_appear() {
    let alice = chat_node(temp_store());
    let alice_events = alice.events();
    let (bob, bob_peer) = listening();

    // Never seen: only the id is known.
    let draft = kinds::message("等你上线", None).unwrap();
    assert!(matches!(
        alice.send(&bob_peer.id, draft, Delivery::Queue).unwrap(),
        Sent::Queued(_)
    ));
    assert_eq!(alice.queued().unwrap().len(), 1);

    let bob_events = bob.events();
    see(&alice, &bob_peer);
    assert_eq!(next_received(&bob_events).text("text"), Some("等你上线"));
    let settled = loop {
        if let Event::Settled(record) = alice_events.recv_timeout(WAIT).expect("settled") {
            break record;
        }
    };
    assert_eq!(settled.state, State::Delivered);
    assert!(alice.queued().unwrap().is_empty());
    let history = alice.history().unwrap();
    assert_eq!((history.len(), history[0].state), (1, State::Delivered));
}

#[test]
fn once_and_retry_never_queue() {
    let alice = chat_node(temp_store());
    let (_bob, bob_peer) = listening();
    for delivery in [Delivery::Once, Delivery::Retry] {
        let started = Instant::now();
        let sent = alice.send(&bob_peer.id, kinds::poke(), delivery);
        assert!(matches!(sent, Err(Error::Unreachable(_))), "{sent:?}");
        // Offline is known at once: no point waiting between tries.
        assert!(started.elapsed() < Duration::from_secs(1));
    }
    assert!(alice.queued().unwrap().is_empty());
    see(&alice, &bob_peer);
    assert_eq!(
        alice.send(&bob_peer.id, kinds::poke(), Delivery::Once).unwrap(),
        Sent::Delivered
    );
}

/// Takes only reviews: an app on another version.
struct ReviewsOnly;

impl Host for ReviewsOnly {
    fn kinds(&self) -> Vec<String> {
        vec![kinds::REVIEW.into()]
    }

    fn check(&self, _: &Sender, _: &Envelope) -> Result<(), Refusal> {
        Ok(())
    }

    fn keep(&self, _: &Sender, _: &Envelope) -> Result<(), Refusal> {
        Ok(())
    }
}

#[test]
fn a_kind_the_receiver_does_not_take_never_leaves() {
    let alice = chat_node(temp_store());
    let bob = Node::open(
        temp_store(),
        Options {
            host: Arc::new(ReviewsOnly),
            max_attachment: 0,
            log_sent: false,
            outbox_lifetime: OUTBOX_LIFETIME,
            device_id: None,
            limits: Limits::default(),
        },
    )
    .unwrap();
    let bob_peer = Peer {
        id: bob.id().into(),
        addresses: loopback(bob.serve().unwrap()),
        ..Peer::default()
    };
    let sent = text(&alice, &bob_peer, "你好");
    assert!(matches!(sent, Err(Error::Outdated(_))), "{sent:?}");
    // Not worth waiting for: a newer version is not coming by itself.
    assert!(alice.queued().unwrap().is_empty());
}

#[test]
fn attachment_over_the_receivers_limit_never_leaves() {
    let alice = chat_node(temp_store());
    let (_bob, bob_peer) = listening();
    let path = alice.store().root().join("a.bin");
    std::fs::write(&path, b"data").unwrap();
    let mut draft = kinds::media(alice.store(), &path, "a.bin").unwrap();
    draft.attachments[0].size = kinds::MAX_ATTACHMENT + 1;
    see(&alice, &bob_peer);
    let sent = alice.send(&bob_peer.id, draft, Delivery::Queue);
    assert!(
        matches!(&sent, Err(Error::Wire(WireError::Refused(r))) if r.code == "too_large"),
        "{sent:?}"
    );
}

fn impostor_of(root: &Path) -> Node {
    let mut identity = Store::open(root).unwrap().identity().unwrap().unwrap();
    let keys = DeviceKeys::generate();
    identity.sign_secret = STANDARD.encode(keys.sign_secret());
    identity.box_secret = STANDARD.encode(keys.box_secret());
    let store = temp_store();
    store.save_identity(&identity).unwrap();
    chat_node(store)
}

#[test]
fn changed_key_stops_sending_until_trusted_again() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    text(&alice, &bob_peer, "第一次").unwrap();
    assert!(!alice.key_changed(bob.id()));

    // Someone answers with Bob's id but other keys.
    let impostor = impostor_of(bob.store().root());
    let impostor_peer = Peer {
        addresses: loopback(impostor.serve().unwrap()),
        ..bob_peer
    };
    assert!(matches!(
        text(&alice, &impostor_peer, "第二次"),
        Err(Error::KeyChanged(_))
    ));
    assert!(impostor.store().log().unwrap().is_empty());
    assert!(alice.key_changed(bob.id()));

    // Bob did set his computer up again, and Alice was told in person.
    alice.trust_again(bob.id()).unwrap();
    assert!(!alice.key_changed(bob.id()));
    assert_eq!(text(&alice, &impostor_peer, "第三次").unwrap(), Sent::Delivered);
}

#[test]
fn receiver_refuses_someone_using_a_known_id() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    text(&alice, &bob_peer, "我是 Alice").unwrap();

    let mallory = impostor_of(alice.store().root());
    let refused = text(&mallory, &bob_peer, "我也是 Alice");
    assert!(matches!(refused, Err(Error::Wire(WireError::Refused(r))) if r.code == "unverified"));
    assert_eq!(bob.store().log().unwrap().len(), 1);
    assert!(bob.key_changed(alice.id()));
}

#[test]
fn find_by_name_id_and_offline_contact() {
    let alice = chat_node(temp_store());
    let (_bob, bob_peer) = listening_as(Some("张三"));
    let (_carol, carol_peer) = listening_as(Some("李四"));
    let (_dave, dave_peer) = listening_as(Some("李四"));
    for peer in [&bob_peer, &carol_peer, &dave_peer] {
        see(&alice, peer);
    }

    assert_eq!(alice.find("张三").unwrap().id, bob_peer.id);
    assert!(matches!(alice.find("李四"), Err(Error::Ambiguous(names)) if names.len() == 2));
    assert_eq!(
        alice.find(&carol_peer.id[..8].to_lowercase()).unwrap().id,
        carol_peer.id
    );
    assert!(matches!(alice.find("王五"), Err(Error::NotFound(_))));

    alice.on_seen(Seen::Lost(bob_peer.id.clone()));
    let offline = alice.find("张三").unwrap();
    assert!(offline.addresses.is_empty());
}

#[test]
fn rename_checks_the_name() {
    let store = temp_store();
    assert!(Node::rename(&store, "  ").is_err());
    Node::rename(&store, " 王五 ").unwrap();
    assert_eq!(chat_node(store).name(), "王五");
}

#[test]
fn profile_shows_on_the_card_and_in_messages() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    let events = bob.events();
    alice
        .set_profile(Profile {
            name: "Alice Example".into(),
            avatar: Some("🦦".into()),
            extras: BTreeMap::new(),
        })
        .unwrap();
    assert!(alice
        .set_profile(Profile {
            name: String::new(),
            ..Profile::default()
        })
        .is_err());
    text(&alice, &bob_peer, "看头像").unwrap();
    let envelope = next_received(&events);
    assert_eq!(
        (envelope.sender.as_str(), envelope.avatar.as_deref()),
        ("Alice Example", Some("🦦"))
    );

    let card = alice.shared.card.lock().unwrap().clone();
    assert_eq!(card.avatar.as_deref(), Some("🦦"));
    assert_eq!(card.kinds.len(), kinds::KINDS.len());
}

#[test]
fn a_peer_that_changes_is_told_and_its_avatar_read() {
    let alice = chat_node(temp_store());
    let events = alice.events();
    let mut bob = Peer {
        id: "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90".into(),
        name: "Bob".into(),
        addresses: loopback(9),
        ..Peer::default()
    };
    bob.properties.insert(AVATAR_KEY.into(), "🐻".into());
    see(&alice, &bob);
    bob.properties.insert("st".into(), "meeting".into());
    see(&alice, &bob);
    see(&alice, &bob);

    let mut seen = Vec::new();
    while let Ok(event) = events.recv_timeout(Duration::from_millis(200)) {
        match event {
            Event::PeerFound(peer) | Event::PeerChanged(peer) => seen.push(peer),
            _ => {}
        }
    }
    assert_eq!(seen.len(), 2, "found, then changed once");
    assert_eq!(seen[1].avatar.as_deref(), Some("🐻"));
    assert_eq!(seen[1].properties.get("st").map(String::as_str), Some("meeting"));
    assert!(!seen[1].properties.contains_key(AVATAR_KEY));
}

#[test]
fn a_message_to_itself_goes_over_loopback() {
    let alice = chat_node(temp_store());
    let events = alice.events();
    alice.serve().unwrap();
    let draft = kinds::message("提醒自己", None).unwrap();
    assert_eq!(
        alice.send(alice.id(), draft, Delivery::Once).unwrap(),
        Sent::Delivered
    );
    assert_eq!(next_received(&events).text("text"), Some("提醒自己"));
}

#[test]
fn new_identity_takes_the_device_id_it_is_given() {
    let id = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";
    let options = |device_id: &str| Options {
        host: Arc::new(ReviewsOnly),
        max_attachment: 0,
        log_sent: false,
        outbox_lifetime: OUTBOX_LIFETIME,
        device_id: Some(device_id.into()),
        limits: Limits::default(),
    };
    let store = temp_store();
    let node = Node::open(store.clone(), options(id)).unwrap();
    assert_eq!(node.id(), id);
    // Afterwards the kept identity wins.
    let again = Node::open(store, options("11111111-2222-3333-4444-555555555555")).unwrap();
    assert_eq!(again.id(), id);
    assert!(Node::open(temp_store(), options("not-an-id")).is_err());
}

#[test]
fn plain_refusal_from_an_impostor_keeps_the_message_queued() {
    let alice = chat_node(temp_store());
    let bob = chat_node(temp_store());
    let bob_card = bob.shared.card.lock().unwrap().clone();

    // Answers probes with Bob's real card, but holds other keys: it cannot open what is
    // sealed for Bob, and can only refuse in plain text.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        let impostor = DeviceKeys::generate();
        for stream in listener.incoming().take(2).flatten() {
            let mut stream = Paced::new(stream).unwrap();
            let _ = serve(&mut stream, &impostor, &bob_card, &mut Busy);
        }
    });
    let fake_bob = Peer {
        id: bob.id().into(),
        name: bob.name(),
        addresses: loopback(port),
        ..Peer::default()
    };

    let sent = text(&alice, &fake_bob, "别丢").unwrap();
    assert!(matches!(sent, Sent::Queued(_)), "{sent:?}");
    assert_eq!(alice.queued().unwrap().len(), 1);
}

#[test]
fn a_host_that_refuses_leaves_the_message_unseen() {
    struct Refusing;
    impl Host for Refusing {
        fn kinds(&self) -> Vec<String> {
            vec![kinds::MESSAGE.into()]
        }
        fn check(&self, _: &Sender, _: &Envelope) -> Result<(), Refusal> {
            Ok(())
        }
        fn keep(&self, _: &Sender, _: &Envelope) -> Result<(), Refusal> {
            Err(Refusal::new("nudges_off", "对方关闭了戳一戳"))
        }
    }
    let alice = chat_node(temp_store());
    let bob = Node::open(
        temp_store(),
        Options {
            host: Arc::new(Refusing),
            max_attachment: 0,
            log_sent: false,
            outbox_lifetime: OUTBOX_LIFETIME,
            device_id: None,
            limits: Limits::default(),
        },
    )
    .unwrap();
    let bob_peer = Peer {
        id: bob.id().into(),
        addresses: loopback(bob.serve().unwrap()),
        ..Peer::default()
    };
    let refused = text(&alice, &bob_peer, "x");
    assert!(matches!(refused, Err(Error::Wire(WireError::Refused(r))) if r.code == "nudges_off"));
    assert!(bob.store().seen().unwrap().is_empty());
}

#[test]
fn blobs_kept_where_the_app_keeps_them() {
    let root = std::env::temp_dir().join(format!("dazi-node-{}", uuid::Uuid::new_v4()));
    let store = Store::with_blobs(root.join("core"), root.join("Attachments")).unwrap();
    let alice = chat_node(temp_store());
    let bob = chat_node(store);
    let bob_peer = Peer {
        id: bob.id().into(),
        addresses: loopback(bob.serve().unwrap()),
        ..Peer::default()
    };
    let path = alice.store().root().join("x.png");
    std::fs::write(&path, b"\x89PNG\r\n\x1a\npicture").unwrap();
    see(&alice, &bob_peer);
    let draft = kinds::media(alice.store(), &path, "x.png").unwrap();
    let sha = draft.attachments[0].sha256.clone();
    alice.send(&bob_peer.id, draft, Delivery::Once).unwrap();
    assert!(root.join("Attachments").join(&sha[..2]).join(&sha).is_file());
}

#[test]
fn stopped_node_takes_nothing() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    bob.stop();
    thread::sleep(Duration::from_millis(100));
    assert!(text(&alice, &bob_peer, "还在吗").is_ok_and(|sent| matches!(sent, Sent::Queued(_))));
}

#[test]
fn a_message_waiting_too_long_is_given_up() {
    let store = temp_store();
    let alice = Node::open(
        store.clone(),
        Options {
            host: Arc::new(Chat::new(store)),
            max_attachment: 0,
            log_sent: false,
            outbox_lifetime: Duration::ZERO,
            device_id: None,
            limits: Limits::default(),
        },
    )
    .unwrap();
    let draft = kinds::message("在吗", None).unwrap();
    let offline = "22222222-3333-4444-5555-666666666666";
    assert!(matches!(
        alice.send(offline, draft, Delivery::Queue).unwrap(),
        Sent::Queued(_)
    ));
    let settled = alice.flush_outbox(None);
    assert_eq!(settled.len(), 1);
    assert!(settled[0].error.as_deref().unwrap().contains("不再等待"));
    assert!(alice.queued().unwrap().is_empty());
}

fn searched(node: &Node) -> bool {
    lock(&node.shared.network).searched.is_some()
}

#[test]
fn a_message_from_someone_unseen_makes_the_node_search_again() {
    let alice = chat_node(temp_store());
    let (bob, bob_peer) = listening();
    let events = bob.events();

    text(&alice, &bob_peer, "你那边看我是离线吗").unwrap();
    next_received(&events);
    assert!(
        searched(&bob),
        "bob never saw alice on the network: he asks again"
    );
}

#[test]
fn a_message_from_someone_seen_needs_no_search() {
    let (alice, alice_peer) = listening();
    let (bob, bob_peer) = listening();
    see(&bob, &alice_peer);
    let events = bob.events();

    text(&alice, &bob_peer, "在线的").unwrap();
    next_received(&events);
    assert!(!searched(&bob));
}

#[test]
fn sending_to_someone_offline_makes_the_node_search_again() {
    let alice = chat_node(temp_store());
    let offline = "22222222-3333-4444-5555-666666666666";
    let sent = alice.send(offline, kinds::message("在吗", None).unwrap(), Delivery::Queue);
    assert!(matches!(sent.unwrap(), Sent::Queued(_)));
    assert!(searched(&alice));
}

#[test]
fn look_for_waits_until_they_show_up() {
    let alice = chat_node(temp_store());
    let (_bob, bob_peer) = listening();
    let later = {
        let (alice, bob_peer) = (alice.clone(), bob_peer.clone());
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(300));
            see(&alice, &bob_peer);
        })
    };
    let found = alice.look_for(&bob_peer.id, WAIT);
    later.join().unwrap();
    assert_eq!(found.addresses, bob_peer.addresses);
    assert!(searched(&alice));
}

#[test]
fn look_for_gives_up_on_someone_away() {
    let alice = chat_node(temp_store());
    let started = Instant::now();
    let found = alice.look_for("22222222-3333-4444-5555-666666666666", Duration::from_millis(300));
    assert!(found.addresses.is_empty());
    assert!(started.elapsed() >= Duration::from_millis(300));
}

#[test]
fn a_sender_over_todays_limit_is_turned_down() {
    let store = temp_store();
    let host = Arc::new(Chat::new(store.clone()));
    let bob = Node::open(
        store,
        Options {
            host,
            max_attachment: kinds::MAX_ATTACHMENT,
            log_sent: true,
            outbox_lifetime: OUTBOX_LIFETIME,
            device_id: None,
            limits: Limits {
                messages_per_day: 1,
                bytes_per_day: 1 << 30,
            },
        },
    )
    .unwrap();
    let bob_peer = Peer {
        id: bob.id().into(),
        name: bob.name(),
        addresses: loopback(bob.serve().unwrap()),
        ..Peer::default()
    };
    let alice = chat_node(temp_store());

    assert_eq!(text(&alice, &bob_peer, "第一条").unwrap(), Sent::Delivered);
    match text(&alice, &bob_peer, "第二条") {
        Err(Error::Wire(WireError::Refused(refusal))) => assert_eq!(refusal.code, "limited"),
        other => panic!("expected a refusal, got {other:?}"),
    }
    // Not worth waiting for: the outbox does not keep it.
    assert!(alice.queued().unwrap().is_empty());
}
