//! A node opened through the C interface, talking over loopback with one of dazi's own,
//! as LUMO and dazi do.

use std::sync::mpsc::{self, Receiver};
use std::sync::Mutex;
use std::time::Duration;

use peer_runtime::kinds::{self, Chat};

use super::*;

const WAIT: Duration = Duration::from_secs(5);

/// What the test app saw, and how it answers.
struct TestApp {
    inbound: Mutex<mpsc::Sender<Value>>,
    events: Mutex<mpsc::Sender<Value>>,
    refuse: Option<&'static str>,
}

unsafe extern "C" fn on_event(context: *mut c_void, json: *const c_char) {
    let app = unsafe { &*(context as *const TestApp) };
    let value = serde_json::from_slice(unsafe { CStr::from_ptr(json) }.to_bytes()).unwrap();
    let _ = app.events.lock().unwrap().send(value);
}

unsafe extern "C" fn on_inbound(context: *mut c_void, json: *const c_char) -> *mut c_char {
    let app = unsafe { &*(context as *const TestApp) };
    let value: Value = serde_json::from_slice(unsafe { CStr::from_ptr(json) }.to_bytes()).unwrap();
    let keep = value["phase"] == "keep";
    let _ = app.inbound.lock().unwrap().send(value);
    match app.refuse {
        Some(code) if keep => CString::new(json!({ "code": code, "error": "不收" }).to_string())
            .unwrap()
            .into_raw(),
        _ => ptr::null_mut(),
    }
}

unsafe extern "C" fn free_string(_: *mut c_void, string: *mut c_char) {
    drop(unsafe { CString::from_raw(string) });
}

struct Opened {
    node: *mut PeerNode,
    inbound: Receiver<Value>,
    events: Receiver<Value>,
    _app: Box<TestApp>,
}

impl Opened {
    fn call(&self, request: Value) -> Value {
        let request = CString::new(request.to_string()).unwrap();
        let answer = unsafe { peer_node_call(self.node, request.as_ptr()) };
        let value = serde_json::from_slice(unsafe { CStr::from_ptr(answer) }.to_bytes()).unwrap();
        unsafe { peer_string_free(answer) };
        value
    }
}

impl Drop for Opened {
    fn drop(&mut self) {
        unsafe { peer_node_close(self.node) };
    }
}

fn temp_dir() -> PathBuf {
    std::env::temp_dir().join(format!("dazi-ffi-{}", uuid::Uuid::new_v4()))
}

fn open_app(refuse: Option<&'static str>) -> Opened {
    let (inbound_tx, inbound) = mpsc::channel();
    let (events_tx, events) = mpsc::channel();
    let app = Box::new(TestApp {
        inbound: Mutex::new(inbound_tx),
        events: Mutex::new(events_tx),
        refuse,
    });
    let callbacks = PeerCallbacks {
        context: &*app as *const TestApp as *mut c_void,
        event: Some(on_event),
        inbound: Some(on_inbound),
        free_string: Some(free_string),
    };
    let root = temp_dir();
    let config = json!({
        "root": root.join("core"),
        "blobs": root.join("Attachments"),
        "deviceId": "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90",
        "maxAttachment": 1 << 20,
        "kinds": ["message", "review"],
        "profile": { "name": "Alice Example", "avatar": "🦦" },
    });
    let config = CString::new(config.to_string()).unwrap();
    let mut error = ptr::null_mut();
    let node = unsafe { peer_node_open(config.as_ptr(), callbacks, &mut error) };
    assert!(!node.is_null(), "{:?}", unsafe { CStr::from_ptr(error) });
    Opened {
        node,
        inbound,
        events,
        _app: app,
    }
}

fn dazi_node() -> (Node, String) {
    let store = Store::open(temp_dir()).unwrap();
    let node = Node::open(
        store.clone(),
        Options {
            host: Arc::new(Chat::new(store)),
            max_attachment: kinds::MAX_ATTACHMENT,
            log_sent: true,
            outbox_lifetime: peer_runtime::OUTBOX_LIFETIME,
            device_id: None,
            limits: Limits::default(),
        },
    )
    .unwrap();
    let address = format!("127.0.0.1:{}", node.serve().unwrap());
    (node, address)
}

#[test]
fn messages_both_ways() {
    let app = open_app(None);
    let port = app.call(json!({ "op": "serve" }))["ok"]["port"].as_u64().unwrap();
    let (dazi, dazi_address) = dazi_node();
    let dazi_events = dazi.events();

    // The app learns of dazi by hand; the event lists it.
    let added = app.call(json!({ "op": "addPeer", "address": dazi_address }));
    assert_eq!(added["ok"]["id"], dazi.id());
    let peers = loop {
        let event = app.events.recv_timeout(WAIT).unwrap();
        if event["event"] == "peers" {
            break event;
        }
    };
    assert_eq!(peers["peers"][0]["id"], dazi.id());

    // App to dazi: a chat message, signed with the app's name and avatar.
    let id = "11111111-2222-3333-4444-555555555555";
    let sent = app.call(json!({
        "op": "send", "to": dazi.id(), "id": id, "kind": "message",
        "body": { "text": "从 LUMO 来" }, "delivery": "retry",
    }));
    assert_eq!(sent["ok"]["sent"], "delivered", "{sent}");
    let received = loop {
        if let Event::Received { envelope, .. } = dazi_events.recv_timeout(WAIT).unwrap() {
            break envelope;
        }
    };
    assert_eq!(received.id, id);
    assert_eq!(
        (received.sender.as_str(), received.avatar.as_deref()),
        ("Alice Example", Some("🦦"))
    );

    // dazi to the app: asked to check, then to keep, with who sent it.
    dazi.add_manual_peer(&format!("127.0.0.1:{port}")).unwrap();
    let draft = kinds::message("从搭子来", None).unwrap();
    assert_eq!(
        dazi.send("0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90", draft, Delivery::Once)
            .unwrap(),
        Sent::Delivered
    );
    let check = app.inbound.recv_timeout(WAIT).unwrap();
    let keep = app.inbound.recv_timeout(WAIT).unwrap();
    assert_eq!(
        (check["phase"].as_str(), keep["phase"].as_str()),
        (Some("check"), Some("keep"))
    );
    assert_eq!(keep["from"]["id"], dazi.id());
    assert_eq!(keep["envelope"]["body"]["text"], "从搭子来");
}

#[test]
fn refusal_from_the_app_reaches_the_sender() {
    let app = open_app(Some("nudges_off"));
    let port = app.call(json!({ "op": "serve" }))["ok"]["port"].as_u64().unwrap();
    let (dazi, _) = dazi_node();
    dazi.add_manual_peer(&format!("127.0.0.1:{port}")).unwrap();
    let draft = kinds::message("戳", None).unwrap();
    let refused = dazi.send("0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90", draft, Delivery::Once);
    assert!(matches!(refused, Err(Error::Wire(WireError::Refused(r))) if r.code == "nudges_off"));

    // And from the app's side, a refusal names its code and the receiver's own words.
    let (_other, other_address) = dazi_node();
    let added = app.call(json!({ "op": "addPeer", "address": other_address }));
    let sent = app.call(json!({
        "op": "send", "to": added["ok"]["id"], "kind": "message", "body": { "text": " " }, "delivery": "once",
    }));
    assert_eq!(
        (sent["error"]["kind"].as_str(), sent["error"]["code"].as_str()),
        (Some("refused"), Some("invalid")),
        "{sent}"
    );
    assert!(!sent["error"]["reason"].as_str().unwrap().starts_with("对方拒收"));
}

#[test]
fn a_kind_the_receiver_does_not_take_is_named() {
    let app = open_app(None);
    let (dazi, dazi_address) = dazi_node();
    app.call(json!({ "op": "addPeer", "address": dazi_address }));
    let sent = app.call(json!({
        "op": "send", "to": dazi.id(), "kind": "read", "body": { "upTo": "x" }, "delivery": "once",
    }));
    assert_eq!(sent["error"]["kind"], "outdated", "{sent}");
}

#[test]
fn offline_message_waits_in_the_outbox() {
    let app = open_app(None);
    let offline = "22222222-3333-4444-5555-666666666666";
    let sent = app.call(json!({
        "op": "send", "to": offline, "id": "33333333-4444-5555-6666-777777777777",
        "kind": "message", "body": { "text": "等你" }, "delivery": "queue",
    }));
    assert_eq!(sent["ok"]["sent"], "queued", "{sent}");
    let queued = app.call(json!({ "op": "queued" }));
    assert_eq!(queued["ok"][0]["to"], offline);
    app.call(json!({ "op": "cancel", "id": "33333333-4444-5555-6666-777777777777" }));
    assert_eq!(app.call(json!({ "op": "queued" }))["ok"], json!([]));
}

#[test]
fn kinds_named_later_reach_the_card() {
    let app = open_app(None);
    let (dazi, dazi_address) = dazi_node();
    app.call(json!({ "op": "addPeer", "address": dazi_address }));
    let port = app.call(json!({ "op": "serve" }))["ok"]["port"].as_u64().unwrap();
    dazi.add_manual_peer(&format!("127.0.0.1:{port}")).unwrap();
    let id = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";
    assert!(!dazi
        .capabilities(id, &[])
        .unwrap()
        .kinds
        .contains(&"nudge".to_owned()));
    app.call(json!({ "op": "setKinds", "kinds": ["message", "nudge"] }));
    assert!(dazi
        .capabilities(id, &[])
        .unwrap()
        .kinds
        .contains(&"nudge".to_owned()));
    let caps = app.call(json!({ "op": "capabilities", "id": dazi.id() }));
    assert_eq!(caps["ok"]["kinds"].as_array().unwrap().len(), kinds::KINDS.len());
}

#[test]
fn bad_requests_answer_with_an_error() {
    let app = open_app(None);
    assert_eq!(app.call(json!({ "op": "fly" }))["error"]["kind"], "invalid");
    assert_eq!(
        app.call(json!({ "op": "id" }))["ok"],
        "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90"
    );
    let config = CString::new("{}").unwrap();
    let mut error = ptr::null_mut();
    let callbacks = PeerCallbacks {
        context: ptr::null_mut(),
        event: None,
        inbound: None,
        free_string: None,
    };
    let node = unsafe { peer_node_open(config.as_ptr(), callbacks, &mut error) };
    assert!(node.is_null() && !error.is_null());
    unsafe { peer_string_free(error) };
}
