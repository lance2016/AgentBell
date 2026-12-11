//! Finding devices on the local network with mDNS, and connecting to them. Works the same
//! on macOS, Linux and Windows: `mdns-sd` speaks multicast DNS itself and needs no system
//! service such as Bonjour or Avahi.

use std::collections::BTreeMap;
use std::io::{self, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpStream};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::Mutex;
use std::thread;
use std::time::{Duration, Instant};

use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};

/// The DNS-SD service type, `docs/protocol.md` section 2.
pub const SERVICE_TYPE: &str = "_dazi._tcp.local.";
const ID_KEY: &str = "id";
const NAME_KEY: &str = "name";
const VERSION_KEY: &str = "pv";
/// TXT keys this crate writes itself; an app's own go beside them.
pub const OWN_KEYS: [&str; 3] = [ID_KEY, NAME_KEY, VERSION_KEY];

/// How long a connection waits to open.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
/// How long the other side gets to move one window of bytes, or to start answering.
pub const IO_TIMEOUT: Duration = Duration::from_secs(10);
/// One attachment frame with its length and seal: 256 KiB plus a little.
const WINDOW_BYTES: usize = 256 * 1024 + 64;

/// A device seen on the network.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sighting {
    pub id: String,
    pub name: String,
    pub addresses: Vec<SocketAddr>,
    /// The app's own TXT entries, such as an avatar.
    pub properties: BTreeMap<String, String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Seen {
    Found(Sighting),
    /// The device id that went away.
    Lost(String),
}

/// One mDNS responder: advertises this device and browses for others.
pub struct Discovery {
    daemon: ServiceDaemon,
    /// Where sightings go, once `browse` was called.
    seen: Mutex<Option<Sender<Seen>>>,
}

impl Discovery {
    pub fn start() -> io::Result<Self> {
        Ok(Self {
            daemon: ServiceDaemon::new().map_err(other)?,
            seen: Mutex::new(None),
        })
    }

    /// Announces this device under its id, on every interface it has, now and as
    /// addresses change. Called again, it announces the new entries in place. `extras`
    /// are the app's own TXT entries; each key and value together stay under 255 bytes.
    pub fn advertise(
        &self,
        id: &str,
        name: &str,
        version: u32,
        port: u16,
        extras: &BTreeMap<String, String>,
    ) -> io::Result<()> {
        let host = format!("dazi-{}.local.", id.to_lowercase());
        let version = version.to_string();
        let mut properties: Vec<(&str, &str)> = extras
            .iter()
            .filter(|(key, _)| !OWN_KEYS.contains(&key.as_str()))
            .map(|(key, value)| (key.as_str(), value.as_str()))
            .collect();
        properties.extend([(ID_KEY, id), (NAME_KEY, name), (VERSION_KEY, version.as_str())]);
        let info = ServiceInfo::new(SERVICE_TYPE, id, &host, "", port, &properties[..])
            .map_err(other)?
            .enable_addr_auto();
        self.daemon.register(info).map_err(other)
    }

    /// Devices as they come and go, this one included: the caller filters itself out.
    pub fn browse(&self) -> io::Result<Receiver<Seen>> {
        let (sender, receiver) = mpsc::channel();
        self.forward(sender.clone())?;
        *self.seen.lock().unwrap_or_else(|p| p.into_inner()) = Some(sender);
        Ok(receiver)
    }

    /// Asks the network who is around right away, reporting through the receiver
    /// `browse` gave. A browse asks less and less often, up to once an hour, and a device
    /// tells the network it is there only as it starts: one whose announcement was lost
    /// would stay unseen that long. Does nothing before `browse`.
    pub fn search_again(&self) -> io::Result<()> {
        let sender = self.seen.lock().unwrap_or_else(|p| p.into_inner()).clone();
        match sender {
            // Browsing again replaces the daemon's listener, so the old forwarding thread
            // sees its channel close and ends.
            Some(sender) => self.forward(sender),
            None => Ok(()),
        }
    }

    fn forward(&self, sender: Sender<Seen>) -> io::Result<()> {
        let events = self.daemon.browse(SERVICE_TYPE).map_err(other)?;
        thread::spawn(move || {
            while let Ok(event) = events.recv() {
                let seen = match event {
                    ServiceEvent::ServiceResolved(service) => sighting(&service),
                    ServiceEvent::ServiceRemoved(_, fullname) => instance(&fullname).map(Seen::Lost),
                    _ => None,
                };
                if let Some(seen) = seen {
                    if sender.send(seen).is_err() {
                        break;
                    }
                }
            }
        });
        Ok(())
    }

    pub fn stop(self) {
        let _ = self.daemon.shutdown();
    }
}

fn sighting(service: &mdns_sd::ResolvedService) -> Option<Seen> {
    let id = service.get_property_val_str(ID_KEY)?.to_owned();
    if instance(&service.fullname).as_deref() != Some(id.as_str()) {
        return None;
    }
    let name = service
        .get_property_val_str(NAME_KEY)
        .unwrap_or_default()
        .to_owned();
    let mut addresses: Vec<SocketAddr> = service
        .get_addresses_v4()
        .into_iter()
        .map(|ip| SocketAddr::new(IpAddr::V4(ip), service.get_port()))
        .collect();
    // Loopback last: from another machine it reaches that machine, not this device.
    addresses.sort_by_key(|a| (a.ip().is_loopback(), *a));
    let properties = service
        .get_properties()
        .iter()
        .filter(|p| !OWN_KEYS.contains(&p.key()))
        .map(|p| (p.key().to_owned(), p.val_str().to_owned()))
        .collect();
    Some(Seen::Found(Sighting {
        id,
        name,
        addresses,
        properties,
    }))
}

/// The instance name, which is the device id, from a full service name.
fn instance(fullname: &str) -> Option<String> {
    let name = fullname.strip_suffix(SERVICE_TYPE)?.strip_suffix('.')?;
    Some(name.to_owned())
}

/// Connects to the first address that answers.
pub fn connect(addresses: &[SocketAddr]) -> io::Result<Paced> {
    let mut last = io::Error::new(io::ErrorKind::NotFound, "no address to connect to");
    for address in addresses {
        match TcpStream::connect_timeout(address, CONNECT_TIMEOUT) {
            Ok(stream) => return Paced::new(stream),
            Err(error) => last = error,
        }
    }
    Err(last)
}

/// A connection that keeps the other side moving: each time it starts reading after
/// writing (or the other way round), and then after every window of bytes, the next
/// window must arrive within `IO_TIMEOUT`. A plain socket timeout counts per call, so a
/// peer sending one byte every few seconds could hold a connection forever.
pub struct Paced {
    stream: TcpStream,
    window: Instant,
    moved: usize,
    reading: bool,
}

impl Paced {
    pub fn new(stream: TcpStream) -> io::Result<Self> {
        stream.set_nodelay(true)?;
        Ok(Self {
            stream,
            window: Instant::now(),
            moved: 0,
            reading: false,
        })
    }

    /// Time left in the current window, opening a new one when the direction changed or
    /// the window is full.
    fn time_left(&mut self, reading: bool) -> io::Result<Duration> {
        if reading != self.reading || self.moved >= WINDOW_BYTES {
            self.reading = reading;
            self.window = Instant::now();
            self.moved = 0;
        }
        IO_TIMEOUT
            .checked_sub(self.window.elapsed())
            .filter(|left| !left.is_zero())
            .ok_or_else(|| io::Error::new(io::ErrorKind::TimedOut, "the other side is too slow"))
    }
}

impl Read for Paced {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let left = self.time_left(true)?;
        self.stream.set_read_timeout(Some(left))?;
        let read = self.stream.read(buffer)?;
        self.moved += read;
        Ok(read)
    }
}

impl Write for Paced {
    fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
        let left = self.time_left(false)?;
        self.stream.set_write_timeout(Some(left))?;
        let written = self.stream.write(buffer)?;
        self.moved += written;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.stream.flush()
    }
}

fn other(error: mdns_sd::Error) -> io::Error {
    io::Error::other(error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn instance_is_the_id() {
        let id = "0F8D6A52-3C1B-4E57-9A2D-6B0E2F1C7A90";
        assert_eq!(instance(&format!("{id}.{SERVICE_TYPE}")).as_deref(), Some(id));
        assert_eq!(instance("x._other._tcp.local."), None);
    }

    #[test]
    fn slow_peer_times_out_even_while_sending() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let dripping = thread::spawn(move || {
            let mut stream = TcpStream::connect(address).unwrap();
            // One byte at a time, never pausing longer than a socket timeout would allow.
            for _ in 0..40 {
                if stream.write_all(b"x").is_err() {
                    break;
                }
                thread::sleep(Duration::from_millis(400));
            }
        });
        let (stream, _) = listener.accept().unwrap();
        let mut paced = Paced::new(stream).unwrap();
        paced.window -= IO_TIMEOUT - Duration::from_secs(2);
        paced.reading = true;
        let started = Instant::now();
        let mut buffer = [0u8; 64];
        let outcome = loop {
            match paced.read(&mut buffer) {
                Ok(0) => break Ok(()),
                Ok(_) => continue,
                Err(error) => break Err(error),
            }
        };
        // A socket timeout is WouldBlock on Unix and TimedOut on Windows.
        let kind = outcome.unwrap_err().kind();
        assert!(
            matches!(kind, io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock),
            "{kind:?}"
        );
        assert!(started.elapsed() < Duration::from_secs(4));
        drop(paced);
        dripping.join().unwrap();
    }

    #[test]
    fn connect_without_addresses_fails() {
        assert!(connect(&[]).is_err());
    }

    /// The next sighting of `id` within `wait`, skipping others.
    fn next_sighting(seen: &Receiver<Seen>, id: &str, wait: Duration) -> Option<Sighting> {
        let deadline = Instant::now() + wait;
        while let Some(left) = deadline.checked_duration_since(Instant::now()) {
            match seen.recv_timeout(left) {
                Ok(Seen::Found(sighting)) if sighting.id == id => return Some(sighting),
                Ok(_) => continue,
                Err(_) => return None,
            }
        }
        None
    }

    #[test]
    fn searching_again_reports_through_the_same_receiver() {
        let id = uuid_like();
        let other = Discovery::start().unwrap();
        other.advertise(&id, "searched", 1, 9, &BTreeMap::new()).unwrap();
        let looking = Discovery::start().unwrap();
        let seen = looking.browse().unwrap();
        assert!(
            next_sighting(&seen, &id, Duration::from_secs(10)).is_some(),
            "found at first"
        );
        // Each interface reports it once: wait until the browse has nothing new to say.
        while next_sighting(&seen, &id, Duration::from_secs(2)).is_some() {}

        looking.search_again().unwrap();
        assert!(
            next_sighting(&seen, &id, Duration::from_secs(3)).is_some(),
            "found again after searching again"
        );
        other.stop();
        looking.stop();
    }

    #[test]
    fn searching_again_before_browsing_does_nothing() {
        let discovery = Discovery::start().unwrap();
        discovery.search_again().unwrap();
        discovery.stop();
    }

    /// A fresh device id, so parallel test runs do not see each other.
    fn uuid_like() -> String {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        format!(
            "{:08X}-0000-4000-8000-{:012X}",
            std::process::id(),
            nanos & 0xFFFF_FFFF_FFFF
        )
    }
}
