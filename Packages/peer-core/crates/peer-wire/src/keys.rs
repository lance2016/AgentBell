use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use ed25519_dalek::ed25519::signature::Signer;
use ed25519_dalek::{Signature, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};
use x25519_dalek::{PublicKey, StaticSecret};

use crate::envelope::{is_avatar, is_device_id, is_display_name, is_kind};
use crate::{WireError, VERSION};

const BOX_KEY_CONTEXT: &str = "dazi/1 box-key\n";
/// More kinds than this on a card is not a real app.
const MAX_KINDS: usize = 64;

/// A device's two key pairs: Ed25519 to sign what it sends, X25519 to receive sealed
/// messages. Both stay on the device.
pub struct DeviceKeys {
    sign: SigningKey,
    boxed: StaticSecret,
}

impl DeviceKeys {
    pub fn generate() -> Self {
        Self::from_secrets(random32(), random32())
    }

    pub fn from_secrets(sign: [u8; 32], boxed: [u8; 32]) -> Self {
        Self {
            sign: SigningKey::from_bytes(&sign),
            boxed: StaticSecret::from(boxed),
        }
    }

    pub fn sign_secret(&self) -> [u8; 32] {
        self.sign.to_bytes()
    }

    pub fn box_secret(&self) -> [u8; 32] {
        self.boxed.to_bytes()
    }

    /// Base64 of the Ed25519 public key.
    pub fn sign_public(&self) -> String {
        STANDARD.encode(self.sign.verifying_key().to_bytes())
    }

    /// Base64 of the X25519 public key.
    pub fn box_public(&self) -> String {
        STANDARD.encode(PublicKey::from(&self.boxed).to_bytes())
    }

    /// The card this device answers a probe with. What it takes is filled in by its app.
    pub fn card(&self, id: &str, name: &str) -> Card {
        let box_key = self.box_public();
        let box_sig = STANDARD.encode(self.sign(&box_statement(id, &box_key)).to_bytes());
        Card {
            v: VERSION,
            id: id.to_owned(),
            name: name.to_owned(),
            sign_key: self.sign_public(),
            box_key,
            box_sig,
            avatar: None,
            kinds: Vec::new(),
            max_attachment: 0,
        }
    }

    pub(crate) fn sign(&self, message: &[u8]) -> Signature {
        self.sign.sign(message)
    }

    pub(crate) fn box_secret_key(&self) -> &StaticSecret {
        &self.boxed
    }
}

/// Who a device says it is, and the keys to reach it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Card {
    pub v: u32,
    pub id: String,
    pub name: String,
    pub sign_key: String,
    pub box_key: String,
    pub box_sig: String,
    /// One emoji.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avatar: Option<String>,
    /// The kinds the device takes, so a sender finds out before it sends. Not signed: it
    /// only saves a sender a refused try.
    #[serde(default)]
    pub kinds: Vec<String>,
    /// The largest attachment the device takes, in bytes; 0 takes none.
    #[serde(default)]
    pub max_attachment: u64,
}

impl Card {
    /// Checks the fields and that the sign key vouches for the box key. Says nothing about
    /// whether the sign key is the one this device was first seen with: that is the
    /// caller's trust store.
    pub fn verify(&self) -> Result<(), WireError> {
        if self.v != VERSION {
            return Err(WireError::Malformed("card version"));
        }
        if !is_device_id(&self.id) || !is_display_name(&self.name) {
            return Err(WireError::Malformed("card id or name"));
        }
        if !self.avatar.as_deref().is_none_or(is_avatar)
            || self.kinds.len() > MAX_KINDS
            || !self.kinds.iter().all(|k| is_kind(k))
        {
            return Err(WireError::Malformed("card avatar or kinds"));
        }
        let sign_key = verifying_key(&self.sign_key).ok_or(WireError::Malformed("card sign key"))?;
        decode32(&self.box_key).ok_or(WireError::Malformed("card box key"))?;
        let signature = decode_signature(&self.box_sig).ok_or(WireError::Malformed("card signature"))?;
        sign_key
            .verify_strict(&box_statement(&self.id, &self.box_key), &signature)
            .map_err(|_| WireError::Malformed("card signature does not match"))
    }

    pub(crate) fn box_public(&self) -> Option<PublicKey> {
        decode32(&self.box_key).map(PublicKey::from)
    }
}

fn box_statement(id: &str, box_key: &str) -> Vec<u8> {
    format!("{BOX_KEY_CONTEXT}{id}\n{box_key}").into_bytes()
}

pub(crate) fn random32() -> [u8; 32] {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("the system has a random source");
    bytes
}

pub(crate) fn encode(bytes: &[u8]) -> String {
    STANDARD.encode(bytes)
}

pub(crate) fn decode32(text: &str) -> Option<[u8; 32]> {
    STANDARD.decode(text).ok()?.try_into().ok()
}

pub(crate) fn verifying_key(text: &str) -> Option<VerifyingKey> {
    VerifyingKey::from_bytes(&decode32(text)?).ok()
}

fn decode_signature(text: &str) -> Option<Signature> {
    let bytes: [u8; 64] = STANDARD.decode(text).ok()?.try_into().ok()?;
    Some(Signature::from_bytes(&bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";

    #[test]
    fn card_verifies_and_survives_json() {
        let keys = DeviceKeys::generate();
        let card = keys.card(ID, "认真的水獭");
        let json = serde_json::to_string(&card).unwrap();
        assert!(json.contains("\"signKey\""));
        let back: Card = serde_json::from_str(&json).unwrap();
        back.verify().unwrap();
    }

    #[test]
    fn card_carries_what_the_device_takes() {
        let keys = DeviceKeys::generate();
        let mut card = keys.card(ID, "认真的水獭");
        card.avatar = Some("🦦".into());
        card.kinds = vec!["message".into(), "media".into()];
        card.max_attachment = 20 << 20;
        let json = serde_json::to_string(&card).unwrap();
        assert!(json.contains("\"maxAttachment\""));
        let back: Card = serde_json::from_str(&json).unwrap();
        back.verify().unwrap();
        assert_eq!(back, card);

        card.kinds = vec!["Message".into()];
        assert!(card.verify().is_err());
    }

    #[test]
    fn swapped_box_key_fails() {
        let keys = DeviceKeys::generate();
        let mut card = keys.card(ID, "认真的水獭");
        card.box_key = DeviceKeys::generate().box_public();
        assert!(card.verify().is_err());
    }

    #[test]
    fn card_for_another_id_fails() {
        let keys = DeviceKeys::generate();
        let mut card = keys.card(ID, "认真的水獭");
        card.id = "11111111-2222-3333-4444-555555555555".into();
        assert!(card.verify().is_err());
    }

    #[test]
    fn secrets_round_trip() {
        let keys = DeviceKeys::generate();
        let again = DeviceKeys::from_secrets(keys.sign_secret(), keys.box_secret());
        assert_eq!(keys.sign_public(), again.sign_public());
        assert_eq!(keys.box_public(), again.box_public());
    }
}
