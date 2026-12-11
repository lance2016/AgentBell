//! The receiving side: what a node checks before and after a message's attachments
//! come, and the answer it gives when it is too busy to look.

use std::io::Read;
use std::net::IpAddr;

use peer_wire::{Attachment, Envelope, Inbound, Refusal, Sender};

use super::{lock, megabytes, Event, Node};

/// The receiving side of one connection.
pub(super) struct Intake<'a> {
    pub(super) node: &'a Node,
    /// The address the connection came from, when known: the day's limits count it too.
    pub(super) source: Option<IpAddr>,
}

impl Intake<'_> {
    /// Whom today's limits count this message against.
    fn senders(&self, sender: &Sender) -> Vec<String> {
        let mut senders = vec![sender.id.clone()];
        senders.extend(self.source.map(|ip| format!("host {ip}")));
        senders
    }
}

fn bytes(envelope: &Envelope) -> u64 {
    envelope.attachments.iter().map(|a| a.size).sum()
}

impl Inbound for Intake<'_> {
    fn check(&mut self, sender: &Sender, envelope: &Envelope) -> Result<Vec<String>, Refusal> {
        let shared = &self.node.shared;
        let mut book = lock(&shared.book);
        book.last_keys.insert(sender.id.clone(), sender.sign_key.clone());
        if book
            .trusted
            .get(&sender.id)
            .is_some_and(|key| key != &sender.sign_key)
        {
            return Err(Refusal::unverified("这台设备的密钥变了"));
        }
        if book.received.contains(&envelope.id) {
            return Ok(Vec::new());
        }
        drop(book);
        if let Some(large) = envelope
            .attachments
            .iter()
            .find(|a| a.size > shared.max_attachment)
        {
            return Err(Refusal::new(
                "too_large",
                &format!(
                    "附件有 {}，最多收 {}",
                    megabytes(large.size),
                    megabytes(shared.max_attachment)
                ),
            ));
        }
        shared.host.check(sender, envelope)?;
        if !shared.tally.allows(&self.senders(sender), bytes(envelope)) {
            return Err(Refusal::new("limited", "今天发得太多了，对方暂时不收"));
        }
        // Every attachment, even one already kept: answering "I have it" would tell any
        // sender which files this device holds.
        Ok(envelope.attachments.iter().map(|a| a.sha256.clone()).collect())
    }

    fn receive(&mut self, attachment: &Attachment, content: &mut dyn Read) -> Result<(), Refusal> {
        self.node
            .shared
            .store
            .import_reader(&attachment.sha256, content)
            .map_err(|_| Refusal::new("not_saved", "附件存不进去"))
    }

    fn keep(&mut self, sender: &Sender, envelope: &Envelope) -> Result<(), Refusal> {
        let shared = &self.node.shared;
        let mut book = lock(&shared.book);
        // Checked again: another message may have pinned this id's key while the
        // attachments of this one were arriving.
        match book.trusted.get(&sender.id) {
            Some(key) if key != &sender.sign_key => return Err(Refusal::unverified("这台设备的密钥变了")),
            Some(_) => {}
            None => {
                book.trusted.insert(sender.id.clone(), sender.sign_key.clone());
                shared
                    .store
                    .save_trusted(&book.trusted)
                    .map_err(|_| not_saved())?;
            }
        }
        if !book.received.insert(envelope.id.clone()) {
            return Ok(());
        }
        drop(book);
        // Counted once every attachment is here, kept or turned down by the host: a try
        // that broke off on the way does not use up the day.
        shared.tally.record(&self.senders(sender), bytes(envelope));
        let kept = shared
            .host
            .keep(sender, envelope)
            .and_then(|()| shared.store.add_seen(&envelope.id).map_err(|_| not_saved()));
        if let Err(refusal) = kept {
            lock(&shared.book).received.remove(&envelope.id);
            return Err(refusal);
        }
        self.node.remember(&sender.id, &envelope.sender);
        // It reached this device, so it is around, though mDNS has not shown it.
        if !lock(&shared.peers).contains_key(&sender.id) {
            self.node.search_again(super::SEARCH_GAP);
        }
        self.node.emit(Event::Received {
            from: sender.id.clone(),
            envelope: envelope.clone(),
        });
        Ok(())
    }
}

fn not_saved() -> Refusal {
    Refusal::new("not_saved", "消息存不进去")
}

/// Answers every message with "busy" when too many connections are open.
pub(super) struct Busy;

impl Inbound for Busy {
    fn check(&mut self, _: &Sender, _: &Envelope) -> Result<Vec<String>, Refusal> {
        Err(Refusal::new("busy", "对方正忙，稍后再试"))
    }

    fn receive(&mut self, _: &Attachment, _: &mut dyn Read) -> Result<(), Refusal> {
        unreachable!("check always refuses")
    }

    fn keep(&mut self, _: &Sender, _: &Envelope) -> Result<(), Refusal> {
        unreachable!("check always refuses")
    }
}
