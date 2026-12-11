//! A C interface to `peer-runtime`, for an app in another language: LUMO's Swift, for one.
//! The header is `include/peer_core.h`. Requests, answers and events are UTF-8 JSON.
//!
//! Configuration for `peer_node_open`:
//!
//! ```json
//! { "root": "/path/core", "blobs": "/path/Attachments", "deviceId": "0F8D…", "maxAttachment": 104857600,
//!   "outboxLifetime": 604800, "kinds": ["message", "media"],
//!   "profile": { "name": "认真的水獭", "avatar": "🦦", "extras": {} },
//!   "limits": { "messagesPerDay": 500, "bytesPerDay": 1073741824 } }
//! ```
//!
//! Requests to `peer_node_call`, each `{"op": …}` with its fields:
//!
//! | op | fields | answer |
//! |---|---|---|
//! | `id` | | this device's id |
//! | `start` | | `{"port"}`: takes messages, looks for others, announces itself |
//! | `serve` | | `{"port"}`: takes messages, without mDNS |
//! | `stop` | | stops taking messages and looking for others; close the node after |
//! | `setKinds` | `kinds` | the kinds taken from now on, as the card tells |
//! | `setProfile` | `name`, `avatar`, `extras` | |
//! | `peers` | | the devices online |
//! | `addPeer` | `address` | the device answering there |
//! | `send` | `to`, `id`, `kind`, `body`, `attachments`, `delivery` (`once`, `retry`, `queue`), `address` | `{"sent": "delivered" \| "queued", "reason"}` |
//! | `queued` | | the outbox: `id`, `to`, `kind`, `attachments`, `queuedAt` |
//! | `cancel` | `id` | |
//! | `isSending` | `id` | true or false |
//! | `flush` | | tries the outbox now; what left it, as `settled` events would say |
//! | `capabilities` | `id`, `address` | `{"kinds", "maxAttachment"}` from the device's card |
//!
//! `address`, such as `192.168.1.20:52000`, is where the app last saw the device; it is
//! tried when the node does not know the device yet.
//! | `keyChanged` | `id` | true or false |
//! | `trustAgain` | `id` | |
//!
//! A failure answers `{"error": {"kind", "code", "reason", "message", "retryable"}}`; `kind` is one of
//! `unreachable`, `refused`, `keyChanged`, `outdated`, `invalid`, `notFound`, `io`.
//!
//! Events: `{"event": "peers", "peers": […]}` whenever someone comes, changes or goes;
//! `{"event": "settled", "id", "kind", "to", "error"}` when a message leaves the outbox,
//! `error` null once delivered; `{"event": "progress", "id", "sent", "total"}` in bytes, while
//! a message's attachments go out; `{"event": "problem", "message"}`.
//!
//! The event callback must return quickly: hand the event to the app's own queue. The
//! inbound callback may take its time, but not wait for the thread that closes the node.

use std::collections::BTreeMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::net::SocketAddr;
use std::path::PathBuf;
use std::ptr;
use std::sync::{Arc, RwLock};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use peer_runtime::{
    is_retryable, Delivery, Draft, Error, Event, Host, Limits, Node, Options, Peer, Profile, Queued, Record,
    Sent, Store, OUTBOX_LIFETIME,
};
use peer_wire::{Attachment, Envelope, Refusal, Sender, WireError};
use serde::Deserialize;
use serde_json::{json, Map, Value};

/// What the app hands over: its context and three functions.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct PeerCallbacks {
    pub context: *mut c_void,
    pub event: Option<unsafe extern "C" fn(*mut c_void, *const c_char)>,
    pub inbound: Option<unsafe extern "C" fn(*mut c_void, *const c_char) -> *mut c_char>,
    pub free_string: Option<unsafe extern "C" fn(*mut c_void, *mut c_char)>,
}

// The app gives callbacks that may be called from any thread, as the header says.
unsafe impl Send for PeerCallbacks {}
unsafe impl Sync for PeerCallbacks {}

/// The app's callbacks while the node is open, and none once it is closed: closing waits
/// for the write lock, so for every call still running.
#[derive(Clone)]
struct App(Arc<RwLock<Option<PeerCallbacks>>>);

impl App {
    fn event(&self, value: &Value) {
        let guard = self.0.read().unwrap_or_else(|p| p.into_inner());
        let Some(callbacks) = *guard else { return };
        let Some(event) = callbacks.event else { return };
        let text = c_string(&value.to_string());
        // SAFETY: the app's function, with its context, while the node is open.
        unsafe { event(callbacks.context, text.as_ptr()) };
    }

    /// The app's answer to a message coming in: nothing to take it, else its refusal.
    fn inbound(&self, value: &Value) -> Result<(), Refusal> {
        let guard = self.0.read().unwrap_or_else(|p| p.into_inner());
        let Some(callbacks) = *guard else {
            return Err(Refusal::new("busy", "对方正在退出，稍后再试"));
        };
        let Some(inbound) = callbacks.inbound else {
            return Ok(());
        };
        let text = c_string(&value.to_string());
        // SAFETY: the app's function, with its context, while the node is open.
        let answer = unsafe { inbound(callbacks.context, text.as_ptr()) };
        if answer.is_null() {
            return Ok(());
        }
        // SAFETY: the app returned a C string it owns, freed below with its own function.
        let refusal = serde_json::from_slice::<Refusal>(unsafe { CStr::from_ptr(answer) }.to_bytes())
            .unwrap_or_else(|_| Refusal::new("not_saved", "对方没能处理这条消息"));
        if let Some(free) = callbacks.free_string {
            // SAFETY: as above.
            unsafe { free(callbacks.context, answer) };
        }
        Err(refusal)
    }
}

/// Takes the kinds the app names and asks the app about each message.
struct AppHost {
    app: App,
    kinds: RwLock<Vec<String>>,
}

impl AppHost {
    fn ask(&self, phase: &str, from: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        self.app.inbound(&json!({
            "phase": phase,
            "from": { "id": from.id, "signKey": from.sign_key },
            "envelope": envelope,
        }))
    }
}

impl Host for AppHost {
    fn kinds(&self) -> Vec<String> {
        self.kinds.read().unwrap_or_else(|p| p.into_inner()).clone()
    }

    fn check(&self, from: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        self.ask("check", from, envelope)
    }

    fn keep(&self, from: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        self.ask("keep", from, envelope)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    root: PathBuf,
    blobs: Option<PathBuf>,
    device_id: Option<String>,
    max_attachment: u64,
    /// Seconds a message waits in the outbox; a week when not given.
    outbox_lifetime: Option<f64>,
    kinds: Vec<String>,
    profile: ProfileFields,
    /// What one sender may send in a day; 500 messages and 1 GiB when not given.
    limits: Option<LimitFields>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LimitFields {
    messages_per_day: u32,
    bytes_per_day: u64,
}

impl From<LimitFields> for Limits {
    fn from(fields: LimitFields) -> Self {
        Self {
            messages_per_day: fields.messages_per_day,
            bytes_per_day: fields.bytes_per_day,
        }
    }
}

#[derive(Deserialize)]
struct ProfileFields {
    name: String,
    avatar: Option<String>,
    #[serde(default)]
    extras: BTreeMap<String, String>,
}

impl From<ProfileFields> for Profile {
    fn from(fields: ProfileFields) -> Self {
        Self {
            name: fields.name,
            avatar: fields.avatar,
            extras: fields.extras,
        }
    }
}

/// An open node, as the app holds it.
pub struct PeerNode {
    node: Node,
    host: Arc<AppHost>,
    app: App,
    events: Option<JoinHandle<()>>,
}

fn open(config: &str, callbacks: PeerCallbacks) -> Result<PeerNode, String> {
    let config: Config = serde_json::from_str(config).map_err(|e| format!("配置看不懂：{e}"))?;
    let store = match &config.blobs {
        Some(blobs) => Store::with_blobs(&config.root, blobs),
        None => Store::open(&config.root),
    }
    .map_err(|e| e.to_string())?;
    let app = App(Arc::new(RwLock::new(Some(callbacks))));
    let host = Arc::new(AppHost {
        app: app.clone(),
        kinds: RwLock::new(config.kinds),
    });
    let node = Node::open(
        store,
        Options {
            host: host.clone(),
            max_attachment: config.max_attachment,
            log_sent: false,
            outbox_lifetime: config
                .outbox_lifetime
                .map_or(OUTBOX_LIFETIME, Duration::from_secs_f64),
            device_id: config.device_id,
            limits: config.limits.map_or_else(Limits::default, Into::into),
        },
    )
    .map_err(|e| e.to_string())?;
    node.set_profile(config.profile.into())
        .map_err(|e| e.to_string())?;
    let events = node.events();
    let watcher = (node.clone(), app.clone());
    let events = thread::spawn(move || {
        let (node, app) = watcher;
        for event in events {
            if let Some(value) = event_json(&node, event) {
                app.event(&value);
            }
        }
    });
    Ok(PeerNode {
        node,
        host,
        app,
        events: Some(events),
    })
}

fn event_json(node: &Node, event: Event) -> Option<Value> {
    Some(match event {
        Event::PeerFound(_) | Event::PeerChanged(_) | Event::PeerLost(_) => {
            json!({ "event": "peers", "peers": node.peers().iter().map(peer_json).collect::<Vec<_>>() })
        }
        Event::Settled(record) => settled_json(&record),
        Event::Problem(message) => json!({ "event": "problem", "message": message }),
        Event::Progress { id, sent, total } => {
            json!({ "event": "progress", "id": id, "sent": sent, "total": total })
        }
        Event::Received { .. } => return None,
    })
}

fn settled_json(record: &Record) -> Value {
    json!({
        "event": "settled",
        "id": record.envelope.id,
        "kind": record.envelope.kind,
        "to": record.peer,
        "error": record.error,
    })
}

fn peer_json(peer: &Peer) -> Value {
    json!({
        "id": peer.id,
        "name": peer.name,
        "avatar": peer.avatar,
        "properties": peer.properties,
        "addresses": peer.addresses.iter().map(ToString::to_string).collect::<Vec<_>>(),
    })
}

fn queued_json(item: &Queued) -> Value {
    json!({
        "id": item.envelope.id,
        "to": item.to,
        "kind": item.envelope.kind,
        "attachments": item.envelope.attachments,
        "queuedAt": item.queued_at,
    })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SendRequest {
    to: String,
    id: Option<String>,
    kind: String,
    #[serde(default)]
    body: Map<String, Value>,
    #[serde(default)]
    attachments: Vec<Attachment>,
    delivery: String,
    /// Where the device was last seen by the app, tried when the node does not know.
    address: Option<String>,
}

fn call(opened: &PeerNode, request: &str) -> Result<Value, Error> {
    let node = &opened.node;
    let request: Value = serde_json::from_str(request).map_err(|_| Error::Invalid("请求看不懂".into()))?;
    let field = |name: &str| request[name].as_str().unwrap_or_default().to_owned();
    Ok(match request["op"].as_str().unwrap_or_default() {
        "id" => json!(node.id()),
        "start" => json!({ "port": node.start()? }),
        "serve" => json!({ "port": node.serve()? }),
        "stop" => {
            node.stop();
            Value::Null
        }
        "setKinds" => {
            let kinds: Vec<String> = serde_json::from_value(request["kinds"].clone())
                .map_err(|_| Error::Invalid("类型看不懂".into()))?;
            *opened.host.kinds.write().unwrap_or_else(|p| p.into_inner()) = kinds;
            node.refresh_card();
            Value::Null
        }
        "setProfile" => {
            let fields: ProfileFields =
                serde_json::from_value(request.clone()).map_err(|_| Error::Invalid("资料看不懂".into()))?;
            node.set_profile(fields.into())?;
            Value::Null
        }
        "peers" => json!(node.peers().iter().map(peer_json).collect::<Vec<_>>()),
        "addPeer" => peer_json(&node.add_manual_peer(&field("address"))?),
        "send" => {
            let send: SendRequest = serde_json::from_value(request.clone())
                .map_err(|_| Error::Invalid("发送请求看不懂".into()))?;
            let delivery = match send.delivery.as_str() {
                "once" => Delivery::Once,
                "retry" => Delivery::Retry,
                "queue" => Delivery::Queue,
                other => return Err(Error::Invalid(format!("不认识的投递方式 {other}"))),
            };
            let draft = Draft {
                id: send.id,
                kind: send.kind,
                body: send.body,
                attachments: send.attachments,
            };
            let hint = hint(send.address.as_deref());
            match node.send_at(&send.to, &hint, draft, delivery)? {
                Sent::Delivered => json!({ "sent": "delivered" }),
                Sent::Queued(reason) => json!({ "sent": "queued", "reason": reason }),
            }
        }
        "queued" => json!(node.queued()?.iter().map(queued_json).collect::<Vec<_>>()),
        "cancel" => {
            node.cancel(&field("id"))?;
            Value::Null
        }
        "isSending" => json!(node.is_sending(&field("id"))),
        "flush" => json!(node
            .flush_outbox(None)
            .iter()
            .map(settled_json)
            .collect::<Vec<_>>()),
        "capabilities" => {
            let card = node.capabilities(&field("id"), &hint(request["address"].as_str()))?;
            json!({ "kinds": card.kinds, "maxAttachment": card.max_attachment })
        }
        "keyChanged" => json!(node.key_changed(&field("id"))),
        "trustAgain" => {
            node.trust_again(&field("id"))?;
            Value::Null
        }
        other => return Err(Error::Invalid(format!("不认识的请求 {other}"))),
    })
}

fn hint(address: Option<&str>) -> Vec<SocketAddr> {
    address.and_then(|a| a.parse().ok()).into_iter().collect()
}

fn error_json(error: &Error) -> Value {
    let (kind, refusal) = match error {
        Error::Unreachable(_) => ("unreachable", None),
        Error::Wire(WireError::Refused(refusal) | WireError::Unconfirmed(refusal)) => {
            ("refused", Some(refusal))
        }
        Error::Wire(_) => ("unreachable", None),
        Error::KeyChanged(_) => ("keyChanged", None),
        Error::Outdated(_) => ("outdated", None),
        Error::Invalid(_) => ("invalid", None),
        Error::NotFound(_) | Error::Ambiguous(_) => ("notFound", None),
        Error::Io(_) => ("io", None),
    };
    json!({ "error": {
        "kind": kind,
        "code": refusal.map(|r| &r.code),
        // The receiver's own words, for a refusal; otherwise the same as `message`.
        "reason": refusal.map_or_else(|| error.to_string(), |r| r.error.clone()),
        "message": error.to_string(),
        "retryable": is_retryable(error),
    }})
}

fn c_string(text: &str) -> CString {
    // JSON escapes every control character, NUL too, so there is none to refuse.
    CString::new(text).unwrap_or_default()
}

fn into_raw(text: &str) -> *mut c_char {
    c_string(text).into_raw()
}

/// # Safety
///
/// `config` is a NUL-terminated UTF-8 string; `error`, when not null, points to where a
/// string may be written, which the caller frees with `peer_string_free`.
#[no_mangle]
pub unsafe extern "C" fn peer_node_open(
    config: *const c_char,
    callbacks: PeerCallbacks,
    error: *mut *mut c_char,
) -> *mut PeerNode {
    let config = if config.is_null() {
        ""
    } else {
        // SAFETY: as the caller promises.
        unsafe { CStr::from_ptr(config) }.to_str().unwrap_or_default()
    };
    match open(config, callbacks) {
        Ok(node) => Box::into_raw(Box::new(node)),
        Err(reason) => {
            if !error.is_null() {
                // SAFETY: as the caller promises.
                unsafe { *error = into_raw(&reason) };
            }
            ptr::null_mut()
        }
    }
}

/// # Safety
///
/// `node` came from `peer_node_open` and is not closed; `request` is a NUL-terminated
/// UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn peer_node_call(node: *mut PeerNode, request: *const c_char) -> *mut c_char {
    if node.is_null() || request.is_null() {
        return into_raw(&error_json(&Error::Invalid("没有节点或请求".into())).to_string());
    }
    // SAFETY: as the caller promises.
    let (node, request) = unsafe { (&*node, CStr::from_ptr(request)) };
    let answer = match call(node, request.to_str().unwrap_or_default()) {
        Ok(value) => json!({ "ok": value }),
        Err(error) => error_json(&error),
    };
    into_raw(&answer.to_string())
}

/// # Safety
///
/// `node` came from `peer_node_open` and is not used again.
#[no_mangle]
pub unsafe extern "C" fn peer_node_close(node: *mut PeerNode) {
    if node.is_null() {
        return;
    }
    // SAFETY: as the caller promises.
    let mut node = unsafe { Box::from_raw(node) };
    node.node.stop();
    if let Some(events) = node.events.take() {
        let _ = events.join();
    }
    *node.app.0.write().unwrap_or_else(|p| p.into_inner()) = None;
}

/// # Safety
///
/// `string` came from this library and is not used again.
#[no_mangle]
pub unsafe extern "C" fn peer_string_free(string: *mut c_char) {
    if !string.is_null() {
        // SAFETY: as the caller promises.
        drop(unsafe { CString::from_raw(string) });
    }
}

#[cfg(test)]
mod tests;
