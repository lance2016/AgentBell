//! Everything a device keeps on disk, under one folder:
//!
//! ```text
//! identity.json   device id, display name, both secret keys (owner-only on Unix)
//! trust.json      the sign key each device was first seen with
//! contacts.json   names of devices seen before, to queue for them while offline
//! peers.json      addresses typed in by hand, for devices mDNS cannot see
//! log.jsonl       every message in and out, one record per line
//! seen.txt        ids of messages kept, so one sent again is not taken twice
//! blobs/ab/<sha256>  attachment content; an app may keep blobs in a folder of its own
//! outbox/<id>     messages waiting for their receiver to come online
//! received/       files received, under their own names
//! .incoming/      attachments while they arrive
//! ```

use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};

use peer_wire::Envelope;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

const DATA_DIR_VARIABLE: &str = "DAZI_DATA_DIR";

/// Who this device is. The secret keys are Base64.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Identity {
    pub id: String,
    pub name: String,
    pub sign_secret: String,
    pub box_secret: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    In,
    Out,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    /// Received and kept.
    Kept,
    /// Sent and kept by the receiver.
    Delivered,
    /// Waiting in the outbox.
    Queued,
    /// Refused, or given up on.
    Failed,
}

/// One line of the message log.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Record {
    pub at: String,
    pub direction: Direction,
    pub peer: String,
    pub peer_name: String,
    pub state: State,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<PathBuf>,
    pub envelope: Envelope,
}

/// A message in the outbox.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Queued {
    pub to: String,
    pub to_name: String,
    pub queued_at: String,
    pub envelope: Envelope,
}

#[derive(Clone, Debug)]
pub struct Store {
    root: PathBuf,
    blobs: PathBuf,
}

impl Store {
    pub fn open(root: impl Into<PathBuf>) -> io::Result<Self> {
        let root = root.into();
        let blobs = root.join("blobs");
        Self::with_blobs(root, blobs)
    }

    /// Keeps attachments in `blobs` instead of under `root`, laid out the same way: an app
    /// that already keeps attachments by digest shares its folder.
    pub fn with_blobs(root: impl Into<PathBuf>, blobs: impl Into<PathBuf>) -> io::Result<Self> {
        let (root, blobs) = (root.into(), blobs.into());
        for folder in ["outbox", "received", ".incoming"] {
            fs::create_dir_all(root.join(folder))?;
        }
        fs::create_dir_all(&blobs)?;
        Ok(Self { root, blobs })
    }

    /// `DAZI_DATA_DIR` when set, so several copies can run on one machine; otherwise the
    /// system's per-user data folder.
    pub fn default_root() -> PathBuf {
        match std::env::var_os(DATA_DIR_VARIABLE) {
            Some(path) => PathBuf::from(path),
            None => dirs::data_dir()
                .unwrap_or_else(|| PathBuf::from("."))
                .join("dazi"),
        }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn identity(&self) -> io::Result<Option<Identity>> {
        let path = self.root.join("identity.json");
        if !path.exists() {
            return Ok(None);
        }
        self.read_json("identity.json").map(Some)
    }

    pub fn save_identity(&self, identity: &Identity) -> io::Result<()> {
        self.write_json("identity.json", identity, true)
    }

    pub fn trusted(&self) -> io::Result<BTreeMap<String, String>> {
        self.read_json("trust.json")
    }

    pub fn save_trusted(&self, keys: &BTreeMap<String, String>) -> io::Result<()> {
        self.write_json("trust.json", keys, false)
    }

    pub fn contacts(&self) -> io::Result<BTreeMap<String, String>> {
        self.read_json("contacts.json")
    }

    pub fn save_contacts(&self, contacts: &BTreeMap<String, String>) -> io::Result<()> {
        self.write_json("contacts.json", contacts, false)
    }

    pub fn manual_peers(&self) -> io::Result<Vec<String>> {
        self.read_json("peers.json")
    }

    pub fn save_manual_peers(&self, addresses: &[String]) -> io::Result<()> {
        self.write_json("peers.json", &addresses, false)
    }

    pub fn append_log(&self, record: &Record) -> io::Result<()> {
        let mut line = serde_json::to_vec(record).map_err(io::Error::other)?;
        line.push(b'\n');
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.root.join("log.jsonl"))?;
        file.write_all(&line)
    }

    /// Every record, oldest first. A line that does not parse is skipped.
    pub fn log(&self) -> io::Result<Vec<Record>> {
        let file = match File::open(self.root.join("log.jsonl")) {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(error),
        };
        let mut records = Vec::new();
        for line in BufReader::new(file).lines() {
            if let Ok(record) = serde_json::from_str(&line?) {
                records.push(record);
            }
        }
        Ok(records)
    }

    /// Where a blob is kept: under the first two characters of its digest. A blob from
    /// before that layout is still found where it was.
    pub fn blob_path(&self, sha256: &str) -> PathBuf {
        let path = self.blobs.join(sha256.get(..2).unwrap_or("__")).join(sha256);
        let flat = self.blobs.join(sha256);
        if !path.is_file() && flat.is_file() {
            return flat;
        }
        path
    }

    /// Ids of the messages kept so far.
    pub fn seen(&self) -> io::Result<Vec<String>> {
        match fs::read_to_string(self.root.join("seen.txt")) {
            Ok(text) => Ok(text.lines().map(str::to_owned).collect()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
            Err(error) => Err(error),
        }
    }

    pub fn add_seen(&self, id: &str) -> io::Result<()> {
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.root.join("seen.txt"))?;
        file.write_all(format!("{id}\n").as_bytes())
    }

    pub fn has_blob(&self, sha256: &str) -> bool {
        self.blob_path(sha256).is_file()
    }

    /// Copies a file into the blob store; gives its digest and size.
    pub fn import_file(&self, path: &Path) -> io::Result<(String, u64)> {
        let mut source = File::open(path)?;
        let scratch = self.scratch();
        let copied = (|| {
            let mut target = File::create(&scratch)?;
            let mut hasher = Sha256::new();
            let mut buffer = vec![0u8; 64 * 1024];
            let mut size = 0u64;
            loop {
                let read = source.read(&mut buffer)?;
                if read == 0 {
                    break;
                }
                hasher.update(&buffer[..read]);
                target.write_all(&buffer[..read])?;
                size += read as u64;
            }
            target.sync_all()?;
            Ok((hex(&hasher.finalize()), size))
        })();
        self.adopt(scratch, copied)
    }

    /// Writes an attachment as it arrives; the reader fails when the bytes do not match,
    /// and then nothing is kept.
    pub fn import_reader(&self, sha256: &str, content: &mut dyn Read) -> io::Result<()> {
        let scratch = self.scratch();
        let copied = (|| {
            let mut target = File::create(&scratch)?;
            io::copy(content, &mut target)?;
            target.sync_all()?;
            Ok((sha256.to_owned(), 0))
        })();
        self.adopt(scratch, copied).map(|_| ())
    }

    fn adopt(&self, scratch: PathBuf, copied: io::Result<(String, u64)>) -> io::Result<(String, u64)> {
        match copied {
            Ok((sha256, size)) => {
                let target = self.blobs.join(&sha256[..2]).join(&sha256);
                fs::create_dir_all(target.parent().expect("a folder"))?;
                fs::rename(&scratch, target)?;
                Ok((sha256, size))
            }
            Err(error) => {
                let _ = fs::remove_file(&scratch);
                Err(error)
            }
        }
    }

    fn scratch(&self) -> PathBuf {
        self.root.join(".incoming").join(uuid::Uuid::new_v4().to_string())
    }

    /// Copies a received blob into `received/` under its name, adding " (2)" and so on
    /// when that name is taken.
    pub fn save_received(&self, sha256: &str, name: &str) -> io::Result<PathBuf> {
        let folder = self.root.join("received");
        let (stem, extension) = match name.rsplit_once('.') {
            Some((stem, extension)) if !stem.is_empty() => (stem, format!(".{extension}")),
            _ => (name, String::new()),
        };
        let mut source = File::open(self.blob_path(sha256))?;
        let mut count = 1;
        loop {
            let file_name = if count == 1 {
                name.to_owned()
            } else {
                format!("{stem} ({count}){extension}")
            };
            let target = folder.join(file_name);
            // Only a plain name in `received/`: the protocol already refuses anything else,
            // and this keeps it so if that check ever changes.
            if target.parent() != Some(folder.as_path()) {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "file name leaves the folder",
                ));
            }
            // create_new, so two files with one name arriving at once never overwrite.
            match OpenOptions::new().write(true).create_new(true).open(&target) {
                Ok(mut file) => {
                    io::copy(&mut source, &mut file)?;
                    return Ok(target);
                }
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => count += 1,
                Err(error) => return Err(error),
            }
        }
    }

    pub fn queue(&self, item: &Queued) -> io::Result<()> {
        self.write_json(&format!("outbox/{}.json", item.envelope.id), item, false)
    }

    /// The outbox, oldest first.
    pub fn queued(&self) -> io::Result<Vec<Queued>> {
        let mut items: Vec<Queued> = Vec::new();
        for entry in fs::read_dir(self.root.join("outbox"))? {
            let path = entry?.path();
            if path.extension().is_some_and(|e| e == "json") {
                if let Ok(item) = serde_json::from_slice(&fs::read(&path)?) {
                    items.push(item);
                }
            }
        }
        items.sort_by(|a, b| a.queued_at.cmp(&b.queued_at));
        Ok(items)
    }

    pub fn unqueue(&self, message_id: &str) -> io::Result<()> {
        match fs::remove_file(self.root.join("outbox").join(format!("{message_id}.json"))) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
            _ => Ok(()),
        }
    }

    fn read_json<T: DeserializeOwned + Default>(&self, name: &str) -> io::Result<T> {
        match fs::read(self.root.join(name)) {
            Ok(bytes) => serde_json::from_slice(&bytes).map_err(io::Error::other),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(T::default()),
            Err(error) => Err(error),
        }
    }

    /// Writes to a scratch file, then renames it over the old one.
    fn write_json<T: Serialize + ?Sized>(&self, name: &str, value: &T, secret: bool) -> io::Result<()> {
        let path = self.root.join(name);
        let scratch = path.with_extension("tmp");
        let bytes = serde_json::to_vec_pretty(value).map_err(io::Error::other)?;
        fs::write(&scratch, bytes)?;
        if secret {
            owner_only(&scratch)?;
        }
        fs::rename(&scratch, &path)
    }
}

/// On Unix, readable by the owner only. On Windows the per-user data folder already is.
#[cfg(unix)]
fn owner_only(path: &Path) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))
}

#[cfg(not(unix))]
fn owner_only(_: &Path) -> io::Result<()> {
    Ok(())
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use peer_wire::sha256_hex;

    pub(crate) fn temp_store() -> Store {
        let root = std::env::temp_dir().join(format!("dazi-test-{}", uuid::Uuid::new_v4()));
        Store::open(root).unwrap()
    }

    #[test]
    fn missing_files_read_as_empty() {
        let store = temp_store();
        assert!(store.identity().unwrap().is_none());
        assert!(store.trusted().unwrap().is_empty());
        assert!(store.log().unwrap().is_empty());
        assert!(store.queued().unwrap().is_empty());
    }

    #[test]
    fn import_file_names_blob_by_digest() {
        let store = temp_store();
        let source = store.root().join("a.txt");
        fs::write(&source, b"hello").unwrap();
        let (sha, size) = store.import_file(&source).unwrap();
        assert_eq!((sha.as_str(), size), (sha256_hex(b"hello").as_str(), 5));
        assert!(store.has_blob(&sha));
    }

    #[test]
    fn failed_import_leaves_nothing() {
        struct Broken;
        impl Read for Broken {
            fn read(&mut self, _: &mut [u8]) -> io::Result<usize> {
                Err(io::Error::other("boom"))
            }
        }
        let store = temp_store();
        let sha = sha256_hex(b"x");
        assert!(store.import_reader(&sha, &mut Broken).is_err());
        assert!(!store.has_blob(&sha));
        assert_eq!(fs::read_dir(store.root().join("blobs")).unwrap().count(), 0);
        assert_eq!(fs::read_dir(store.root().join(".incoming")).unwrap().count(), 0);
    }

    #[test]
    fn blobs_in_a_folder_of_their_own() {
        let root = std::env::temp_dir().join(format!("dazi-test-{}", uuid::Uuid::new_v4()));
        let store = Store::with_blobs(root.join("core"), root.join("Attachments")).unwrap();
        let source = root.join("a.txt");
        fs::write(&source, b"hello").unwrap();
        let (sha, _) = store.import_file(&source).unwrap();
        assert_eq!(
            store.blob_path(&sha),
            root.join("Attachments").join(&sha[..2]).join(&sha)
        );
        assert!(store.has_blob(&sha));
    }

    #[test]
    fn blob_from_the_flat_layout_is_still_found() {
        let store = temp_store();
        let sha = sha256_hex(b"old");
        fs::write(store.root().join("blobs").join(&sha), b"old").unwrap();
        assert!(store.has_blob(&sha));
    }

    #[test]
    fn seen_ids_are_kept() {
        let store = temp_store();
        store.add_seen("A").unwrap();
        store.add_seen("B").unwrap();
        assert_eq!(store.seen().unwrap(), ["A", "B"]);
    }

    #[test]
    fn received_names_do_not_collide() {
        let store = temp_store();
        let source = store.root().join("x");
        fs::write(&source, b"data").unwrap();
        let (sha, _) = store.import_file(&source).unwrap();
        let first = store.save_received(&sha, "报告.md").unwrap();
        let second = store.save_received(&sha, "报告.md").unwrap();
        assert_eq!(first.file_name().unwrap(), "报告.md");
        assert_eq!(second.file_name().unwrap(), "报告 (2).md");
    }

    #[cfg(unix)]
    #[test]
    fn identity_is_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let store = temp_store();
        store.save_identity(&Identity::default()).unwrap();
        let mode = fs::metadata(store.root().join("identity.json"))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600);
    }
}
