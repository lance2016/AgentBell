//! dazi's own kinds, written the way LUMO writes them so the two talk: chat (`message`,
//! `media`, `interaction`) and reviews (`review`, `test`, `nudge`). `Chat` is the host that
//! checks them and keeps them in the store's log; the exchange underneath does not change.

use std::fs::File;
use std::io::Read;
use std::path::Path;

use peer_wire::{is_device_id, Attachment, Envelope, Refusal, Sender};
use serde_json::{Map, Value};

use crate::node::{record, Draft, Host};
use crate::store::{Direction, State, Store};
use crate::Error;

pub const MESSAGE: &str = "message";
pub const MEDIA: &str = "media";
pub const INTERACTION: &str = "interaction";
pub const REVIEW: &str = "review";
pub const TEST: &str = "test";
pub const NUDGE: &str = "nudge";
pub const KINDS: [&str; 6] = [MESSAGE, MEDIA, INTERACTION, REVIEW, TEST, NUDGE];

/// What a `media` attachment is, by its `role`.
pub const IMAGE: &str = "image";
pub const STICKER: &str = "sticker";
pub const FILE: &str = "file";

/// The interaction a poke button sends.
pub const POKE: &str = "poke";
const POKE_FALLBACK: &str = "戳了戳你";

/// The largest attachment this device takes: 100 MiB, a file.
pub const MAX_ATTACHMENT: u64 = 100 * 1024 * 1024;
const MAX_IMAGE: u64 = 20 * 1024 * 1024;
const MAX_STICKER: u64 = 2 * 1024 * 1024;
const MAX_TEXT: usize = 2000;
const MAX_PREVIEW: usize = 120;
const MAX_ACTION: usize = 32;
const MAX_FALLBACK: usize = 40;
const MAX_REPOSITORY: usize = 200;
const MAX_TITLE: usize = 500;
const MAX_HEAD: usize = 100;

/// Takes the kinds above and keeps each in the log; a file is also copied to `received/`
/// under its name.
pub struct Chat {
    store: Store,
}

impl Chat {
    pub fn new(store: Store) -> Self {
        Self { store }
    }
}

impl Host for Chat {
    fn kinds(&self) -> Vec<String> {
        KINDS.iter().map(|k| (*k).to_owned()).collect()
    }

    fn check(&self, _: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        check(envelope)
    }

    fn keep(&self, from: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        let not_saved = || Refusal::new("not_saved", "消息存不进去");
        let file = match (envelope.kind.as_str(), envelope.attachments.first()) {
            (MEDIA, Some(a)) if a.role.as_deref() == Some(FILE) => {
                let name = envelope.text("name").unwrap_or("file");
                Some(
                    self.store
                        .save_received(&a.sha256, name)
                        .map_err(|_| not_saved())?,
                )
            }
            _ => None,
        };
        let peer = crate::Peer {
            id: from.id.clone(),
            name: envelope.sender.clone(),
            ..crate::Peer::default()
        };
        let mut record = record(Direction::In, &peer, envelope, State::Kept, None);
        record.file = file;
        self.store.append_log(&record).map_err(|_| not_saved())
    }
}

/// The checks a kind adds to the ones every envelope gets.
pub fn check(envelope: &Envelope) -> Result<(), Refusal> {
    let body = &envelope.body;
    let attachments = &envelope.attachments;
    let valid = match envelope.kind.as_str() {
        MESSAGE => {
            attachments.is_empty() && text(body, "text", MAX_TEXT) && body.get("replyTo").is_none_or(is_quote)
        }
        MEDIA => attachments.len() == 1 && is_media(body, &attachments[0]),
        INTERACTION => {
            attachments.is_empty()
                && body.get("action").and_then(Value::as_str).is_some_and(is_action)
                && text(body, "fallback", MAX_FALLBACK)
        }
        REVIEW => attachments.is_empty() && report(body) && optional(body, "repository", MAX_REPOSITORY),
        TEST => attachments.is_empty() && report(body),
        NUDGE => {
            attachments.is_empty()
                && body
                    .get("mergeRequest")
                    .and_then(Value::as_str)
                    .is_some_and(is_merge_request)
                && optional(body, "title", MAX_TITLE)
                && optional(body, "head", MAX_HEAD)
        }
        _ => return Err(Refusal::new("unsupported_kind", "对方不认识这种消息")),
    };
    if valid {
        Ok(())
    } else {
        Err(Refusal::invalid("消息缺了这个类型要的内容，或者内容不合规矩"))
    }
}

/// A non-blank string of at most `max` characters.
fn text(body: &Map<String, Value>, field: &str, max: usize) -> bool {
    body.get(field)
        .and_then(Value::as_str)
        .is_some_and(|t| !t.trim().is_empty() && t.chars().count() <= max)
}

fn optional(body: &Map<String, Value>, field: &str, max: usize) -> bool {
    match body.get(field) {
        None => true,
        Some(value) => value.as_str().is_some_and(|t| t.chars().count() <= max),
    }
}

fn report(body: &Map<String, Value>) -> bool {
    body.get("report")
        .and_then(Value::as_str)
        .is_some_and(|t| !t.trim().is_empty())
}

fn is_quote(value: &Value) -> bool {
    let id = value["id"].as_str().map(str::to_uppercase);
    let preview = value["preview"].as_str().unwrap_or_default();
    id.is_some_and(|id| is_device_id(&id)) && !preview.is_empty() && preview.chars().count() <= MAX_PREVIEW
}

fn is_action(action: &str) -> bool {
    !action.is_empty()
        && action.len() <= MAX_ACTION
        && action.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

/// A GitLab merge request link, such as `https://gitlab.example.com/team/app/-/merge_requests/12`.
fn is_merge_request(link: &str) -> bool {
    let Some(rest) = link
        .strip_prefix("https://")
        .or_else(|| link.strip_prefix("http://"))
    else {
        return false;
    };
    let Some((_, number)) = rest.rsplit_once("/merge_requests/") else {
        return false;
    };
    let number = number.split(['/', '#', '?']).next().unwrap_or_default();
    !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit()) && !link.chars().any(char::is_whitespace)
}

fn is_media(body: &Map<String, Value>, attachment: &Attachment) -> bool {
    match attachment.role.as_deref() {
        Some(FILE) => {
            attachment.size <= MAX_ATTACHMENT
                && body
                    .get("name")
                    .and_then(Value::as_str)
                    .is_some_and(peer_wire::is_file_name)
        }
        Some(IMAGE) => attachment.size <= MAX_IMAGE && attachment.mime.starts_with("image/"),
        Some(STICKER) => attachment.size <= MAX_STICKER && attachment.mime.starts_with("image/"),
        _ => false,
    }
}

/// A chat message, perhaps answering an earlier one: its id and how it read.
pub fn message(text: &str, reply_to: Option<(&str, &str)>) -> Result<Draft, Error> {
    let mut body = Map::new();
    body.insert("text".into(), text.into());
    if let Some((id, preview)) = reply_to {
        let preview: String = preview.chars().take(MAX_PREVIEW).collect();
        body.insert(
            "replyTo".into(),
            serde_json::json!({ "id": id, "preview": preview }),
        );
    }
    draft(MESSAGE, body, vec![])
}

/// A file from disk, copied into the store: a picture LUMO can open goes as an `image`,
/// anything else as a `file` under its name.
pub fn media(store: &Store, path: &Path, name: &str) -> Result<Draft, Error> {
    if !peer_wire::is_file_name(name) {
        return Err(Error::Invalid(format!("文件名「{name}」不能用，改个名字再发")));
    }
    let (sha256, size) = store.import_file(path)?;
    if size == 0 {
        return Err(Error::Invalid("文件是空的".into()));
    }
    let picture = sniff_image(&store.blob_path(&sha256)).filter(|_| size <= MAX_IMAGE);
    let (role, mime) = match picture {
        Some(mime) => (IMAGE, mime),
        None => (FILE, mime_for(name)),
    };
    let attachment = Attachment {
        sha256,
        size,
        mime: mime.into(),
        role: Some(role.into()),
        ..Attachment::default()
    };
    let mut body = Map::new();
    body.insert("name".into(), name.into());
    draft(MEDIA, body, vec![attachment])
}

pub fn poke() -> Draft {
    let mut body = Map::new();
    body.insert("action".into(), POKE.into());
    body.insert("fallback".into(), POKE_FALLBACK.into());
    Draft {
        kind: INTERACTION.into(),
        body,
        ..Draft::default()
    }
}

fn draft(kind: &str, body: Map<String, Value>, attachments: Vec<Attachment>) -> Result<Draft, Error> {
    // Checked as the receiver will, so what it would refuse never leaves.
    let probe = Envelope::new(kind, "x", body.clone(), attachments.clone());
    check(&probe).map_err(|r| Error::Invalid(r.error))?;
    Ok(Draft {
        id: None,
        kind: kind.into(),
        body,
        attachments,
    })
}

/// The picture format read from a file's first bytes: the ones LUMO checks it against.
fn sniff_image(path: &Path) -> Option<&'static str> {
    let mut head = [0u8; 12];
    let read = File::open(path).ok()?.read(&mut head).ok()?;
    let head = &head[..read];
    if head.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if head.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if head.starts_with(b"GIF87a") || head.starts_with(b"GIF89a") {
        Some("image/gif")
    } else {
        None
    }
}

fn mime_for(name: &str) -> &'static str {
    let extension = Path::new(name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default();
    match extension.to_ascii_lowercase().as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "pdf" => "application/pdf",
        "txt" | "log" => "text/plain",
        "md" => "text/markdown",
        "json" => "application/json",
        "zip" => "application/zip",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use peer_wire::sha256_hex;

    fn envelope(kind: &str, body: Value, attachments: Vec<Attachment>) -> Envelope {
        let Value::Object(body) = body else {
            panic!("an object")
        };
        Envelope::new(kind, "水獭", body, attachments)
    }

    fn attachment(role: &str, mime: &str, size: u64) -> Attachment {
        Attachment {
            sha256: sha256_hex(b"x"),
            size,
            mime: mime.into(),
            role: Some(role.into()),
            ..Attachment::default()
        }
    }

    #[test]
    fn message_limits_and_reply() {
        assert!(message("hi", None).is_ok());
        assert!(message("  ", None).is_err());
        assert!(message(&"字".repeat(MAX_TEXT + 1), None).is_err());
        let id = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";
        assert!(message("好", Some((id, &"长".repeat(500)))).is_ok());
        assert!(message("好", Some(("not-a-uuid", "x"))).is_err());
        // LUMO may write a UUID in lower case.
        check(&envelope(
            MESSAGE,
            serde_json::json!({ "text": "好", "replyTo": { "id": id.to_lowercase(), "preview": "x" } }),
            vec![],
        ))
        .unwrap();
    }

    #[test]
    fn media_roles() {
        let file = attachment(FILE, "application/pdf", 10);
        check(&envelope(
            MEDIA,
            serde_json::json!({ "name": "a.pdf" }),
            vec![file.clone()],
        ))
        .unwrap();
        assert!(check(&envelope(MEDIA, serde_json::json!({}), vec![file.clone()])).is_err());
        assert!(check(&envelope(MEDIA, serde_json::json!({ "name": "CON" }), vec![file])).is_err());
        let image = attachment(IMAGE, "image/png", 10);
        check(&envelope(MEDIA, serde_json::json!({}), vec![image])).unwrap();
        let big = attachment(STICKER, "image/png", MAX_STICKER + 1);
        assert!(check(&envelope(MEDIA, serde_json::json!({}), vec![big])).is_err());
        let odd = attachment("song", "audio/mpeg", 10);
        assert!(check(&envelope(MEDIA, serde_json::json!({}), vec![odd])).is_err());
    }

    #[test]
    fn interaction_review_nudge() {
        let poke = poke();
        check(&envelope(INTERACTION, Value::Object(poke.body), vec![])).unwrap();
        assert!(check(&envelope(
            INTERACTION,
            serde_json::json!({ "action": "poke" }),
            vec![]
        ))
        .is_err());
        check(&envelope(
            REVIEW,
            serde_json::json!({ "report": "# 结论", "repository": "app" }),
            vec![],
        ))
        .unwrap();
        assert!(check(&envelope(TEST, serde_json::json!({ "report": " " }), vec![])).is_err());
        let link = "https://gitlab.example.com/team/app/-/merge_requests/12";
        check(&envelope(
            NUDGE,
            serde_json::json!({ "mergeRequest": link, "title": "修复登录" }),
            vec![],
        ))
        .unwrap();
        for bad in [
            "https://gitlab.example.com/team/app/-/issues/3",
            "ftp://x/merge_requests/1",
            "x",
        ] {
            assert!(
                check(&envelope(
                    NUDGE,
                    serde_json::json!({ "mergeRequest": bad }),
                    vec![]
                ))
                .is_err(),
                "{bad}"
            );
        }
        assert_eq!(
            check(&envelope("hello", serde_json::json!({}), vec![]))
                .unwrap_err()
                .code,
            "unsupported_kind"
        );
    }

    #[test]
    fn a_picture_goes_as_an_image_and_the_rest_as_a_file() {
        let root = std::env::temp_dir().join(format!("dazi-kinds-{}", uuid::Uuid::new_v4()));
        let store = Store::open(&root).unwrap();
        let png = root.join("x.dat");
        std::fs::write(&png, b"\x89PNG\r\n\x1a\nrest").unwrap();
        let draft = media(&store, &png, "截图.png").unwrap();
        assert_eq!(draft.attachments[0].role.as_deref(), Some(IMAGE));
        assert_eq!(draft.attachments[0].mime, "image/png");

        let text = root.join("y.png");
        std::fs::write(&text, b"not a picture").unwrap();
        let draft = media(&store, &text, "y.png").unwrap();
        assert_eq!(draft.attachments[0].role.as_deref(), Some(FILE));
        assert!(media(&store, &text, "a:b").is_err());
    }
}
