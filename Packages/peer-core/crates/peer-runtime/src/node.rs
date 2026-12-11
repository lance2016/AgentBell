//! A device on the network: who is around, sending with an outbox for whoever is offline,
//! and taking messages in. Which kinds it takes, and what becomes of them, is up to its
//! host: the app.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::File;
use std::io::{self, Read};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, Sender as Channel};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use chrono::{SecondsFormat, Utc};
use peer_transport::{connect, Discovery, Paced, Seen};
use peer_wire::{deliver, probe, serve, Card, DeviceKeys, Envelope, Refusal, WireError, VERSION};

use crate::store::{Direction, Identity, Queued, Record, State, Store};
use crate::{names, Error};

/// More connections than this at once are told to try again later.
const MAX_CONNECTIONS: usize = 8;
/// More than this are closed without a word, so floods cannot pile up threads.
const MAX_OPEN: usize = 32;
/// How often the outbox and typed-in addresses are tried again.
const RETRY_EVERY: Duration = Duration::from_secs(60);
/// How long a message waits in the outbox before it is given up on, unless the app says.
pub const OUTBOX_LIFETIME: Duration = Duration::from_secs(7 * 24 * 60 * 60);
/// Waits before each further try of a `Delivery::Retry` message.
const RETRY_DELAYS: [Duration; 2] = [Duration::from_secs(1), Duration::from_secs(3)];
/// The TXT key the avatar is advertised under.
pub const AVATAR_KEY: &str = "avatar";

mod intake;
mod outbox;
mod progress;
mod searching;
mod tally;
mod types;

use intake::{Busy, Intake};
use searching::{SEARCH_EVERY, SEARCH_GAP};
pub use types::{Delivery, Draft, Event, Host, Limits, Options, Peer, Profile, Sent};

#[derive(Clone)]
pub struct Node {
    shared: Arc<Shared>,
}

struct Shared {
    store: Store,
    keys: DeviceKeys,
    id: String,
    host: Arc<dyn Host>,
    max_attachment: u64,
    log_sent: bool,
    outbox_lifetime: Duration,
    profile: Mutex<Profile>,
    card: Mutex<Card>,
    peers: Mutex<BTreeMap<String, Peer>>,
    book: Mutex<Book>,
    network: Mutex<Network>,
    connections: AtomicUsize,
    tally: tally::Tally,
    flushing: Mutex<()>,
    /// Ids of messages being tried right now.
    sending: Mutex<HashSet<String>>,
    events: Mutex<Option<Channel<Event>>>,
    stopped: AtomicBool,
}

#[derive(Default)]
struct Network {
    discovery: Option<Discovery>,
    port: Option<u16>,
    announced: bool,
    /// When the network was last asked who is around.
    searched: Option<Instant>,
}

/// What this device remembers about others, mirrored to disk.
struct Book {
    trusted: BTreeMap<String, String>,
    contacts: BTreeMap<String, String>,
    received: HashSet<String>,
    /// The sign key each device last showed, on its card or in a message.
    last_keys: HashMap<String, String>,
}

impl Node {
    /// Opens the device kept in `store`, making one up the first time.
    pub fn open(store: Store, options: Options) -> Result<Self, Error> {
        let identity = Self::open_identity(&store, options.device_id.as_deref())?;
        let keys = DeviceKeys::from_secrets(secret(&identity.sign_secret)?, secret(&identity.box_secret)?);
        let mut received: HashSet<String> = store.seen()?.into_iter().collect();
        // Before `seen.txt`, the log was the record of what came in.
        received.extend(
            store
                .log()?
                .into_iter()
                .filter(|r| r.direction == Direction::In)
                .map(|r| r.envelope.id),
        );
        let book = Book {
            trusted: store.trusted()?,
            contacts: store.contacts()?,
            received,
            last_keys: HashMap::new(),
        };
        let profile = Profile {
            name: identity.name.clone(),
            ..Profile::default()
        };
        let card = make_card(
            &keys,
            &identity.id,
            &profile,
            &*options.host,
            options.max_attachment,
        );
        Ok(Self {
            shared: Arc::new(Shared {
                store,
                keys,
                id: identity.id,
                host: options.host,
                max_attachment: options.max_attachment,
                log_sent: options.log_sent,
                outbox_lifetime: options.outbox_lifetime,
                profile: Mutex::new(profile),
                card: Mutex::new(card),
                peers: Mutex::new(BTreeMap::new()),
                book: Mutex::new(book),
                network: Mutex::new(Network::default()),
                connections: AtomicUsize::new(0),
                tally: tally::Tally::new(options.limits),
                flushing: Mutex::new(()),
                sending: Mutex::new(HashSet::new()),
                events: Mutex::new(None),
                stopped: AtomicBool::new(false),
            }),
        })
    }

    fn open_identity(store: &Store, device_id: Option<&str>) -> Result<Identity, Error> {
        if let Some(identity) = store.identity()? {
            return Ok(identity);
        }
        let id = match device_id {
            Some(id) if peer_wire::is_device_id(id) => id.to_owned(),
            Some(id) => return Err(Error::Invalid(format!("设备 ID「{id}」格式不对"))),
            None => uuid::Uuid::new_v4().to_string().to_uppercase(),
        };
        let keys = DeviceKeys::generate();
        let identity = Identity {
            id,
            name: names::random_name(),
            sign_secret: STANDARD.encode(keys.sign_secret()),
            box_secret: STANDARD.encode(keys.box_secret()),
        };
        store.save_identity(&identity)?;
        Ok(identity)
    }

    /// Changes the display name kept in `store`; a running node keeps the old one until
    /// it is opened again or given a new profile.
    pub fn rename(store: &Store, name: &str) -> Result<(), Error> {
        let name = name.trim();
        let count = name.chars().count();
        if count == 0 || count > 40 || name.chars().any(char::is_control) {
            return Err(Error::Invalid("名字要 1 到 40 个字".into()));
        }
        let mut identity = Self::open_identity(store, None)?;
        identity.name = name.to_owned();
        Ok(store.save_identity(&identity)?)
    }

    pub fn id(&self) -> &str {
        &self.shared.id
    }

    pub fn name(&self) -> String {
        lock(&self.shared.profile).name.clone()
    }

    pub fn profile(&self) -> Profile {
        lock(&self.shared.profile).clone()
    }

    pub fn store(&self) -> &Store {
        &self.shared.store
    }

    /// Events from now on. Only the latest receiver gets them.
    pub fn events(&self) -> Receiver<Event> {
        let (sender, receiver) = mpsc::channel();
        *lock(&self.shared.events) = Some(sender);
        receiver
    }

    /// Takes messages in, looks for others and tells them where this device is: `serve`,
    /// `discover` and `announce` together. Gives the port.
    pub fn start(&self) -> Result<u16, Error> {
        let port = self.serve()?;
        self.discover()?;
        self.announce()?;
        Ok(port)
    }

    /// Starts looking for others with mDNS and at typed-in addresses.
    pub fn discover(&self) -> Result<(), Error> {
        let discovery = Discovery::start()?;
        let seen = discovery.browse()?;
        let mut network = lock(&self.shared.network);
        network.discovery = Some(discovery);
        network.searched = Some(Instant::now());
        drop(network);
        let node = self.clone();
        thread::spawn(move || {
            for event in seen {
                node.on_seen(event);
            }
        });
        let node = self.clone();
        thread::spawn(move || {
            while !node.stopped() {
                node.probe_manual_peers();
                node.search_again(SEARCH_EVERY);
                thread::sleep(RETRY_EVERY);
            }
        });
        Ok(())
    }

    /// Takes messages in: listens on a free port and retries the outbox every minute.
    /// Gives the port.
    pub fn serve(&self) -> Result<u16, Error> {
        let listener = TcpListener::bind(("0.0.0.0", 0))?;
        let port = listener.local_addr()?.port();
        lock(&self.shared.network).port = Some(port);
        let node = self.clone();
        thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                if node.stopped() {
                    break;
                }
                let open = node.shared.connections.fetch_add(1, Ordering::SeqCst);
                if open >= MAX_OPEN {
                    node.shared.connections.fetch_sub(1, Ordering::SeqCst);
                    continue;
                }
                let node = node.clone();
                thread::spawn(move || node.handle(stream, open >= MAX_CONNECTIONS));
            }
        });
        let node = self.clone();
        thread::spawn(move || loop {
            thread::sleep(RETRY_EVERY);
            if node.stopped() {
                break;
            }
            node.flush_outbox(None);
        });
        Ok(port)
    }

    /// Tells others on the network where this device takes messages. Needs `discover`
    /// and `serve` first.
    pub fn announce(&self) -> Result<(), Error> {
        let mut network = lock(&self.shared.network);
        network.announced = true;
        self.advertise(&network)
    }

    fn advertise(&self, network: &Network) -> Result<(), Error> {
        let (Some(discovery), Some(port), true) = (&network.discovery, network.port, network.announced)
        else {
            return Ok(());
        };
        let profile = self.profile();
        let mut extras = profile.extras.clone();
        if let Some(avatar) = &profile.avatar {
            extras.insert(AVATAR_KEY.into(), avatar.clone());
        }
        Ok(discovery.advertise(&self.shared.id, &profile.name, VERSION, port, &extras)?)
    }

    /// Shows the device under a new name, avatar or entries: on its card, in what it sends
    /// from now on, and on the network.
    pub fn set_profile(&self, profile: Profile) -> Result<(), Error> {
        if !valid_name(&profile.name) || !profile.avatar.as_deref().is_none_or(valid_avatar) {
            return Err(Error::Invalid("名字要 1 到 100 个字，头像要是一个表情".into()));
        }
        let card = make_card(
            &self.shared.keys,
            &self.shared.id,
            &profile,
            &*self.shared.host,
            self.shared.max_attachment,
        );
        if *lock(&self.shared.profile) == profile {
            return Ok(());
        }
        *lock(&self.shared.profile) = profile;
        *lock(&self.shared.card) = card;
        self.advertise(&lock(&self.shared.network))
    }

    /// Makes the card again from the profile and the kinds the host takes now.
    pub fn refresh_card(&self) {
        let card = make_card(
            &self.shared.keys,
            &self.shared.id,
            &self.profile(),
            &*self.shared.host,
            self.shared.max_attachment,
        );
        *lock(&self.shared.card) = card;
    }

    /// Stops taking messages and looking for others. The node is done after this.
    pub fn stop(&self) {
        self.shared.stopped.store(true, Ordering::SeqCst);
        let network = std::mem::take(&mut *lock(&self.shared.network));
        if let Some(discovery) = network.discovery {
            discovery.stop();
        }
        // The accept loop waits for a connection: one wakes it to see it should stop.
        if let Some(port) = network.port {
            let _ = TcpStream::connect_timeout(
                &SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port),
                Duration::from_secs(1),
            );
        }
        lock(&self.shared.peers).clear();
        // Whoever reads events sees them end.
        *lock(&self.shared.events) = None;
    }

    fn stopped(&self) -> bool {
        self.shared.stopped.load(Ordering::SeqCst)
    }

    /// Who is around now, by name.
    pub fn peers(&self) -> Vec<Peer> {
        let mut peers: Vec<Peer> = lock(&self.shared.peers).values().cloned().collect();
        peers.sort_by(|a, b| a.name.cmp(&b.name).then(a.id.cmp(&b.id)));
        peers
    }

    /// A peer by exact name or by the start of its id: online first, then anyone seen
    /// before, who is then offline.
    pub fn find(&self, query: &str) -> Result<Peer, Error> {
        let online = self.peers();
        let offline: Vec<Peer> = lock(&self.shared.book)
            .contacts
            .iter()
            .filter(|(id, _)| !online.iter().any(|p| &p.id == *id))
            .map(|(id, name)| Peer {
                id: id.clone(),
                name: name.clone(),
                ..Peer::default()
            })
            .collect();
        let query_upper = query.to_uppercase();
        for group in [online, offline] {
            let matches: Vec<Peer> = group
                .into_iter()
                .filter(|p| p.name == query || p.id.starts_with(&query_upper))
                .collect();
            match matches.len() {
                0 => continue,
                1 => return Ok(matches.into_iter().next().expect("one match")),
                _ => {
                    return Err(Error::Ambiguous(
                        matches.into_iter().map(|p| describe(&p)).collect(),
                    ))
                }
            }
        }
        Err(Error::NotFound(query.to_owned()))
    }

    /// The device with this id: this device itself over loopback, someone online, or
    /// someone offline, perhaps never seen.
    pub fn peer(&self, id: &str) -> Peer {
        if id == self.shared.id {
            let port = lock(&self.shared.network).port;
            return Peer {
                id: id.to_owned(),
                name: self.name(),
                addresses: port
                    .map(|port| vec![SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port)])
                    .unwrap_or_default(),
                ..Peer::default()
            };
        }
        if let Some(peer) = lock(&self.shared.peers).get(id) {
            return peer.clone();
        }
        Peer {
            id: id.to_owned(),
            name: lock(&self.shared.book)
                .contacts
                .get(id)
                .cloned()
                .unwrap_or_default(),
            ..Peer::default()
        }
    }

    /// Signs a draft with this device's name and avatar, and checks it as a receiver would.
    pub fn envelope(&self, draft: Draft) -> Result<Envelope, Error> {
        let profile = self.profile();
        let mut envelope = Envelope::new(&draft.kind, &profile.name, draft.body, draft.attachments);
        if let Some(id) = draft.id {
            envelope.id = id;
        }
        envelope.avatar = profile.avatar;
        envelope
            .validate()
            .map_err(|refusal| Error::Invalid(refusal.error))?;
        if let Some(missing) = envelope
            .attachments
            .iter()
            .find(|a| !self.shared.store.has_blob(&a.sha256))
        {
            return Err(Error::Invalid(format!("附件 {} 不在附件目录里", missing.sha256)));
        }
        Ok(envelope)
    }

    /// Sends a draft to the device with id `to`, as `delivery` says. Every outcome is
    /// logged when the node logs what it sends.
    pub fn send(&self, to: &str, draft: Draft, delivery: Delivery) -> Result<Sent, Error> {
        self.send_at(to, &[], draft, delivery)
    }

    /// Like `send`, trying `hint` when the device is not online as far as this node
    /// knows: an address the app learned some other way.
    pub fn send_at(
        &self,
        to: &str,
        hint: &[SocketAddr],
        draft: Draft,
        delivery: Delivery,
    ) -> Result<Sent, Error> {
        let envelope = self.envelope(draft)?;
        self.send_envelope(&self.peer_at(to, hint), &envelope, delivery)
    }

    fn peer_at(&self, id: &str, hint: &[SocketAddr]) -> Peer {
        let mut peer = self.peer(id);
        if peer.addresses.is_empty() {
            peer.addresses = hint.to_vec();
        }
        peer
    }

    pub(crate) fn send_envelope(
        &self,
        to: &Peer,
        envelope: &Envelope,
        delivery: Delivery,
    ) -> Result<Sent, Error> {
        if to.addresses.is_empty() {
            self.search_again(SEARCH_GAP);
        }
        lock(&self.shared.sending).insert(envelope.id.clone());
        let mut outcome = self.try_deliver(to, envelope);
        if delivery == Delivery::Retry && !to.addresses.is_empty() {
            for delay in RETRY_DELAYS {
                if !matches!(&outcome, Err(error) if is_retryable(error)) {
                    break;
                }
                thread::sleep(delay);
                outcome = self.try_deliver(to, envelope);
            }
        }
        lock(&self.shared.sending).remove(&envelope.id);
        match outcome {
            Ok(()) => {
                self.log_out(to, envelope, State::Delivered, None)?;
                Ok(Sent::Delivered)
            }
            Err(error) if delivery == Delivery::Queue && is_retryable(&error) => {
                let reason = error.to_string();
                self.shared.store.queue(&Queued {
                    to: to.id.clone(),
                    to_name: to.name.clone(),
                    queued_at: now(),
                    envelope: envelope.clone(),
                })?;
                self.log_out(to, envelope, State::Queued, Some(reason.clone()))?;
                Ok(Sent::Queued(reason))
            }
            Err(error) => {
                self.log_out(to, envelope, State::Failed, Some(error.to_string()))?;
                Err(error)
            }
        }
    }

    /// Asks for the peer's card, checks it against the key first seen for that id and
    /// that the peer takes the message, then sends on a second connection.
    pub(crate) fn try_deliver(&self, to: &Peer, envelope: &Envelope) -> Result<(), Error> {
        if to.addresses.is_empty() {
            return Err(Error::Unreachable(io::Error::new(
                io::ErrorKind::NotConnected,
                "对方不在线",
            )));
        }
        let card = probe(&mut connect(&to.addresses).map_err(Error::Unreachable)?)?;
        if card.id != to.id {
            return Err(Error::Invalid(format!("{} 的地址现在是另一台设备", to.name)));
        }
        self.trust(&card)?;
        if !card.kinds.contains(&envelope.kind) {
            return Err(Error::Outdated(card.name.clone()));
        }
        if let Some(large) = envelope.attachments.iter().find(|a| a.size > card.max_attachment) {
            return Err(Error::Wire(WireError::Refused(Refusal::new(
                "too_large",
                &format!(
                    "附件有 {}，对方最多收 {}",
                    megabytes(large.size),
                    megabytes(card.max_attachment)
                ),
            ))));
        }
        let store = &self.shared.store;
        let progress = Arc::new(progress::Tracker::new(self.clone(), envelope));
        let mut stream = connect(&to.addresses).map_err(Error::Unreachable)?;
        deliver(
            &mut stream,
            &self.shared.keys,
            &self.shared.id,
            &card,
            envelope,
            |a| {
                let file = File::open(store.blob_path(&a.sha256))?;
                Ok(Box::new(progress::Counted::new(file, progress.clone())) as Box<dyn Read>)
            },
        )?;
        Ok(())
    }

    /// Remembers a device's sign key the first time; afterwards only that key is taken.
    fn trust(&self, card: &Card) -> Result<(), Error> {
        let mut book = lock(&self.shared.book);
        book.last_keys.insert(card.id.clone(), card.sign_key.clone());
        match book.trusted.get(&card.id) {
            Some(key) if key != &card.sign_key => return Err(Error::KeyChanged(card.name.clone())),
            Some(_) => {}
            None => {
                book.trusted.insert(card.id.clone(), card.sign_key.clone());
                self.shared.store.save_trusted(&book.trusted)?;
            }
        }
        Ok(())
    }

    /// The device last showed another key than the one first kept for it: it was set up
    /// again, or someone else is using its id.
    pub fn key_changed(&self, id: &str) -> bool {
        let book = lock(&self.shared.book);
        matches!((book.trusted.get(id), book.last_keys.get(id)), (Some(kept), Some(last)) if kept != last)
    }

    /// Forgets the key kept for a device, so the next one it shows is kept instead.
    pub fn trust_again(&self, id: &str) -> Result<(), Error> {
        let mut book = lock(&self.shared.book);
        book.trusted.remove(id);
        book.last_keys.remove(id);
        Ok(self.shared.store.save_trusted(&book.trusted)?)
    }

    /// What the device with this id takes, as its card says now.
    pub fn capabilities(&self, id: &str, hint: &[SocketAddr]) -> Result<Card, Error> {
        let peer = self.peer_at(id, hint);
        if peer.addresses.is_empty() {
            return Err(Error::Unreachable(io::Error::new(
                io::ErrorKind::NotConnected,
                "对方不在线",
            )));
        }
        let card = probe(&mut connect(&peer.addresses).map_err(Error::Unreachable)?)?;
        if card.id != id {
            return Err(Error::Invalid(format!("{} 的地址现在是另一台设备", peer.name)));
        }
        Ok(card)
    }

    /// Adds an address typed in by hand, once it answers with a card. The device is
    /// online from then on, like one mDNS found.
    pub fn add_manual_peer(&self, address: &str) -> Result<Peer, Error> {
        let peer = self.probe_address(address)?;
        let mut addresses = self.shared.store.manual_peers()?;
        if !addresses.iter().any(|a| a == address) {
            addresses.push(address.to_owned());
            self.shared.store.save_manual_peers(&addresses)?;
        }
        self.seen_by_hand(peer.clone());
        Ok(peer)
    }

    fn probe_manual_peers(&self) {
        for address in self.shared.store.manual_peers().unwrap_or_default() {
            if let Ok(peer) = self.probe_address(&address) {
                self.seen_by_hand(peer);
            }
        }
    }

    fn seen_by_hand(&self, peer: Peer) {
        self.on_seen(Seen::Found(peer_transport::Sighting {
            id: peer.id,
            name: peer.name,
            addresses: peer.addresses,
            properties: peer
                .avatar
                .map(|a| (AVATAR_KEY.to_owned(), a))
                .into_iter()
                .collect(),
        }));
    }

    fn probe_address(&self, address: &str) -> Result<Peer, Error> {
        let addresses: Vec<SocketAddr> = address.to_socket_addrs()?.collect();
        let card = probe(&mut connect(&addresses)?)?;
        Ok(Peer {
            id: card.id,
            name: card.name,
            avatar: card.avatar,
            addresses,
            ..Peer::default()
        })
    }

    pub(crate) fn on_seen(&self, seen: Seen) {
        if self.stopped() {
            return;
        }
        match seen {
            Seen::Found(sighting) if sighting.id != self.shared.id && !sighting.addresses.is_empty() => {
                let mut properties = sighting.properties;
                let peer = Peer {
                    id: sighting.id,
                    name: sighting.name,
                    avatar: properties.remove(AVATAR_KEY),
                    properties,
                    addresses: sighting.addresses,
                };
                let known = lock(&self.shared.peers).insert(peer.id.clone(), peer.clone());
                self.remember(&peer.id, &peer.name);
                match known {
                    Some(known) if known == peer => return,
                    Some(known) => {
                        self.emit(Event::PeerChanged(peer.clone()));
                        if known.addresses == peer.addresses {
                            return;
                        }
                    }
                    None => self.emit(Event::PeerFound(peer.clone())),
                }
                let node = self.clone();
                thread::spawn(move || node.flush_outbox(Some(&peer.id)));
            }
            Seen::Lost(id) => {
                if let Some(peer) = lock(&self.shared.peers).remove(&id) {
                    self.emit(Event::PeerLost(peer));
                }
            }
            Seen::Found(_) => {}
        }
    }

    /// Keeps the name of everyone seen, so they can be sent to while offline.
    fn remember(&self, id: &str, name: &str) {
        let mut book = lock(&self.shared.book);
        if book.contacts.get(id).map(String::as_str) != Some(name) {
            book.contacts.insert(id.to_owned(), name.to_owned());
            if let Err(error) = self.shared.store.save_contacts(&book.contacts) {
                drop(book);
                self.emit(Event::Problem(format!("联系人存不进去：{error}")));
            }
        }
    }

    /// Serves one accepted connection; `busy` when too many are open already. The count
    /// was taken by the accept loop and is given back here.
    fn handle(&self, stream: TcpStream, busy: bool) {
        let card = lock(&self.shared.card).clone();
        let source = stream.peer_addr().ok().map(|a| a.ip());
        let served = Paced::new(stream).map_err(WireError::Io).and_then(|mut stream| {
            let keys = &self.shared.keys;
            if busy {
                serve(&mut stream, keys, &card, &mut Busy)
            } else {
                serve(&mut stream, keys, &card, &mut Intake { node: self, source })
            }
        });
        self.shared.connections.fetch_sub(1, Ordering::SeqCst);
        if let Err(error) = served {
            self.emit(Event::Problem(format!("一次接收没完成：{error}")));
        }
    }

    fn log_out(&self, to: &Peer, envelope: &Envelope, state: State, error: Option<String>) -> io::Result<()> {
        if !self.shared.log_sent {
            return Ok(());
        }
        self.shared
            .store
            .append_log(&record(Direction::Out, to, envelope, state, error))
    }

    fn emit(&self, event: Event) {
        if let Some(sender) = lock(&self.shared.events).as_ref() {
            let _ = sender.send(event);
        }
    }

    /// The log with one line per message, in the order messages first appeared, each
    /// showing its latest state.
    pub fn history(&self) -> Result<Vec<Record>, Error> {
        let mut order: Vec<String> = Vec::new();
        let mut latest: BTreeMap<String, Record> = BTreeMap::new();
        for record in self.shared.store.log()? {
            let key = format!("{:?}{}", record.direction, record.envelope.id);
            if !latest.contains_key(&key) {
                order.push(key.clone());
            }
            latest.insert(key, record);
        }
        Ok(order.into_iter().filter_map(|key| latest.remove(&key)).collect())
    }
}

fn make_card(keys: &DeviceKeys, id: &str, profile: &Profile, host: &dyn Host, max_attachment: u64) -> Card {
    let mut card = keys.card(id, &profile.name);
    card.avatar = profile.avatar.clone();
    card.kinds = host.kinds();
    card.max_attachment = max_attachment;
    card
}

pub(crate) fn record(
    direction: Direction,
    peer: &Peer,
    envelope: &Envelope,
    state: State,
    error: Option<String>,
) -> Record {
    Record {
        at: now(),
        direction,
        peer: peer.id.clone(),
        peer_name: peer.name.clone(),
        state,
        error,
        file: None,
        envelope: envelope.clone(),
    }
}

/// Worth keeping in the outbox and trying again: the receiver was not reached, said it
/// was busy, or a refusal came in plain text, which anyone could have sent.
pub fn is_retryable(error: &Error) -> bool {
    match error {
        Error::Unreachable(_) => true,
        Error::Wire(WireError::Unconfirmed(_)) => true,
        Error::Wire(WireError::Refused(refusal)) => refusal.code == "busy",
        _ => false,
    }
}

fn valid_name(name: &str) -> bool {
    let count = name.chars().count();
    count > 0 && count <= 100 && !name.chars().any(char::is_control)
}

fn valid_avatar(avatar: &str) -> bool {
    let count = avatar.chars().count();
    count > 0 && count <= 32 && !avatar.chars().any(|c| c.is_control() || c.is_whitespace())
}

fn megabytes(bytes: u64) -> String {
    format!("{:.1} MB", bytes as f64 / (1 << 20) as f64)
}

fn secret(text: &str) -> Result<[u8; 32], Error> {
    STANDARD
        .decode(text)
        .ok()
        .and_then(|bytes| bytes.try_into().ok())
        .ok_or_else(|| Error::Invalid("identity.json 里的密钥坏了".into()))
}

pub(crate) fn now() -> String {
    Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true)
}

fn describe(peer: &Peer) -> String {
    format!("{} ({})", peer.name, &peer.id[..8])
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[cfg(test)]
mod tests;
