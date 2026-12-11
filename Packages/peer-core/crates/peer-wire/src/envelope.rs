use chrono::{DateTime, SecondsFormat, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};

const MAX_NAME: usize = 100;
const MAX_AVATAR: usize = 32;
const MAX_ROLE: usize = 40;
const MAX_KIND: usize = 32;
const MAX_ATTACHMENTS: usize = 16;
const MAX_FILE_NAME: usize = 200;
const MAX_MIME: usize = 100;

/// One message: who sent it, when, its kind and the kind's own fields.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Envelope {
    pub id: String,
    pub kind: String,
    pub sent_at: String,
    pub sender: String,
    /// The sender's avatar, one emoji.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avatar: Option<String>,
    pub body: Map<String, Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attachments: Vec<Attachment>,
}

impl Envelope {
    /// A new message with a fresh id, sent now.
    pub fn new(kind: &str, sender: &str, body: Map<String, Value>, attachments: Vec<Attachment>) -> Self {
        Self {
            id: uuid::Uuid::new_v4().to_string().to_uppercase(),
            kind: kind.to_owned(),
            sent_at: Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
            sender: sender.to_owned(),
            avatar: None,
            body,
            attachments,
        }
    }

    /// The fields every kind shares. A kind's own fields are checked by whoever takes it.
    pub fn validate(&self) -> Result<(), Refusal> {
        let valid = is_device_id(&self.id)
            && is_kind(&self.kind)
            && DateTime::parse_from_rfc3339(&self.sent_at).is_ok()
            && is_display_name(&self.sender)
            && self.avatar.as_deref().is_none_or(is_avatar)
            && self.attachments.len() <= MAX_ATTACHMENTS
            && self.attachments.iter().all(Attachment::is_valid)
            && !has_duplicates(&self.attachments);
        if valid {
            Ok(())
        } else {
            Err(Refusal::invalid("消息格式不对"))
        }
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        serde_json::to_vec(self).expect("an envelope always serializes")
    }

    /// The body's string field, when it has one.
    pub fn text(&self, field: &str) -> Option<&str> {
        self.body.get(field)?.as_str()
    }
}

/// A file that travels with a message, named by its content.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Attachment {
    pub sha256: String,
    pub size: u64,
    pub mime: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// What the kind makes of it, such as `image` or `file`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub role: Option<String>,
    /// Pixels, for an image, so a placeholder of the right shape shows before it arrives.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<u32>,
}

impl Attachment {
    fn is_valid(&self) -> bool {
        is_sha256(&self.sha256)
            && self.size > 0
            && !self.mime.is_empty()
            && self.mime.len() <= MAX_MIME
            && self.name.as_deref().is_none_or(is_file_name)
            && self
                .role
                .as_deref()
                .is_none_or(|r| r.len() <= MAX_ROLE && is_kind(r))
            && self.width.is_none_or(|w| w > 0)
            && self.height.is_none_or(|h| h > 0)
    }
}

/// A receiver's no: a code for programs and a reason for people.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Refusal {
    pub code: String,
    #[serde(default)]
    pub error: String,
}

impl Refusal {
    pub fn new(code: &str, error: &str) -> Self {
        Self {
            code: code.to_owned(),
            error: error.to_owned(),
        }
    }

    pub fn invalid(error: &str) -> Self {
        Self::new("invalid", error)
    }

    pub fn unverified(error: &str) -> Self {
        Self::new("unverified", error)
    }
}

/// What a receiver answers to a message.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Reply {
    Kept,
    Need(Vec<String>),
    Refused(Refusal),
}

impl Reply {
    pub fn to_bytes(&self) -> Vec<u8> {
        let value = match self {
            Self::Kept => serde_json::json!({}),
            Self::Need(digests) => serde_json::json!({ "need": digests }),
            Self::Refused(refusal) => serde_json::to_value(refusal).expect("a refusal serializes"),
        };
        serde_json::to_vec(&value).expect("a reply serializes")
    }

    /// Reads a reply; an object with neither `code` nor `need` is a plain yes.
    pub fn parse(bytes: &[u8]) -> Option<Self> {
        let object: Map<String, Value> = serde_json::from_slice(bytes).ok()?;
        if object.contains_key("code") {
            return serde_json::from_value(Value::Object(object))
                .ok()
                .map(Self::Refused);
        }
        if let Some(need) = object.get("need") {
            let digests: Vec<String> = serde_json::from_value(need.clone()).ok()?;
            return digests
                .iter()
                .all(|d| is_sha256(d))
                .then_some(Self::Need(digests));
        }
        Some(Self::Kept)
    }
}

/// An upper-case UUID, as device and message ids are written.
pub fn is_device_id(text: &str) -> bool {
    uuid::Uuid::parse_str(text).is_ok_and(|id| id.to_string().to_uppercase() == text)
}

pub(crate) fn is_display_name(text: &str) -> bool {
    let count = text.chars().count();
    count > 0 && count <= MAX_NAME && !text.chars().any(char::is_control)
}

/// One emoji, perhaps several code points long, such as a flag or a family.
pub(crate) fn is_avatar(text: &str) -> bool {
    let count = text.chars().count();
    count > 0 && count <= MAX_AVATAR && !text.chars().any(|c| c.is_control() || c.is_whitespace())
}

pub(crate) fn is_kind(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= MAX_KIND
        && text
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

fn is_sha256(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// A name every system can save as one file in one folder: Windows is the strictest, so
/// its rules apply everywhere. A sender on macOS must not be able to send a name that
/// escapes the folder, or opens a device, on a receiver running Windows.
pub fn is_file_name(text: &str) -> bool {
    const FORBIDDEN: &[char] = &['/', '\\', ':', '*', '?', '"', '<', '>', '|'];
    !text.is_empty()
        && text.chars().count() <= MAX_FILE_NAME
        && !text.starts_with('.')
        && !text.ends_with(['.', ' '])
        && !text
            .chars()
            .any(|c| FORBIDDEN.contains(&c) || c.is_control() || is_bidi_control(c))
        && !is_reserved_device_name(text)
}

/// Characters that reorder how text is shown, such as U+202E, which can make
/// `report\u{202E}fdp.exe` look like a PDF.
fn is_bidi_control(c: char) -> bool {
    matches!(c, '\u{200E}' | '\u{200F}' | '\u{061C}' | '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}')
}

/// CON, NUL, COM1 and the like, with or without an extension.
fn is_reserved_device_name(text: &str) -> bool {
    let stem = text
        .split('.')
        .next()
        .unwrap_or_default()
        .trim_end()
        .to_ascii_uppercase();
    matches!(
        stem.as_str(),
        "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
    ) || ((stem.starts_with("COM") || stem.starts_with("LPT"))
        && stem.len() == 4
        && stem.as_bytes()[3].is_ascii_digit()
        && stem.as_bytes()[3] != b'0')
}

fn has_duplicates(attachments: &[Attachment]) -> bool {
    attachments
        .iter()
        .enumerate()
        .any(|(i, a)| attachments[..i].iter().any(|b| b.sha256 == a.sha256))
}

/// Lower-case hex SHA-256 of some bytes.
pub fn sha256_hex(bytes: &[u8]) -> String {
    hex(&Sha256::digest(bytes))
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text_envelope() -> Envelope {
        let mut body = Map::new();
        body.insert("text".into(), "你好".into());
        Envelope::new("text", "认真的水獭", body, vec![])
    }

    fn attachment(name: Option<&str>) -> Attachment {
        Attachment {
            sha256: sha256_hex(b"x"),
            size: 1,
            mime: "text/plain".into(),
            name: name.map(Into::into),
            ..Default::default()
        }
    }

    #[test]
    fn new_envelope_is_valid_and_round_trips() {
        let envelope = text_envelope();
        envelope.validate().unwrap();
        assert!(envelope.sent_at.ends_with('Z'));
        let back: Envelope = serde_json::from_slice(&envelope.to_bytes()).unwrap();
        assert_eq!(back, envelope);
        assert!(!String::from_utf8(envelope.to_bytes())
            .unwrap()
            .contains("attachments"));
    }

    #[test]
    fn rejects_bad_fields() {
        let mut envelope = text_envelope();
        envelope.kind = "Text".into();
        assert!(envelope.validate().is_err());

        let mut envelope = text_envelope();
        envelope.id = envelope.id.to_lowercase();
        assert!(envelope.validate().is_err());

        let mut envelope = text_envelope();
        envelope.sender = String::new();
        assert!(envelope.validate().is_err());

        let mut envelope = text_envelope();
        envelope.attachments = vec![attachment(None), attachment(None)];
        assert!(envelope.validate().is_err(), "duplicate attachments");
    }

    #[test]
    fn avatar_and_attachment_role() {
        let mut envelope = text_envelope();
        envelope.avatar = Some("🦦".into());
        envelope.attachments = vec![Attachment {
            role: Some("image".into()),
            width: Some(640),
            height: Some(480),
            ..attachment(None)
        }];
        envelope.validate().unwrap();
        let back: Envelope = serde_json::from_slice(&envelope.to_bytes()).unwrap();
        assert_eq!(back, envelope);

        envelope.avatar = Some("a b".into());
        assert!(envelope.validate().is_err());
        envelope.avatar = None;
        envelope.attachments[0].role = Some("Image".into());
        assert!(envelope.validate().is_err());
        envelope.attachments[0].role = None;
        envelope.attachments[0].width = Some(0);
        assert!(envelope.validate().is_err());
    }

    #[test]
    fn file_names() {
        assert!(is_file_name("报告.md"));
        assert!(is_file_name("COM10.txt") && is_file_name("console.log") && is_file_name("a b.txt"));
        for bad in [
            "",
            ".env",
            "a/b",
            "a\\b",
            "a\nb",
            "C:evil.dll",
            "a.pdf:stream",
            "CON",
            "nul.txt",
            "com1.log",
            "lpt9",
            "trailing.",
            "trailing ",
            "x?.txt",
            "report\u{202E}fdp.exe",
        ] {
            assert!(!is_file_name(bad), "{bad:?}");
        }
        let mut envelope = text_envelope();
        envelope.attachments = vec![attachment(Some("../x"))];
        assert!(envelope.validate().is_err());
    }

    #[test]
    fn replies_round_trip() {
        for reply in [
            Reply::Kept,
            Reply::Need(vec![sha256_hex(b"a")]),
            Reply::Refused(Refusal::new("busy", "对方正忙")),
        ] {
            assert_eq!(Reply::parse(&reply.to_bytes()), Some(reply));
        }
        assert_eq!(Reply::parse(br#"{"later":1}"#), Some(Reply::Kept));
        assert_eq!(Reply::parse(br#"{"need":["nope"]}"#), None);
        assert_eq!(Reply::parse(b"[]"), None);
    }

    #[test]
    fn device_ids_are_upper_case_uuids() {
        assert!(is_device_id("0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90"));
        assert!(!is_device_id("0f8d6a52-3c1b-4e57-9a2d-6b0e2f1c7a90"));
        assert!(!is_device_id("0F8D6A523C1B4E579A2D6B0E2F1C7A90"));
    }
}
