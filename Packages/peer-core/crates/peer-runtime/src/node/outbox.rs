//! Messages waiting for a receiver who is away: what waits, and trying it again.

use std::collections::HashSet;
use std::time::Duration;

use chrono::{DateTime, Utc};

use super::{is_retryable, lock, record, Event, Node, Peer};
use crate::store::{Direction, Queued, Record, State};
use crate::Error;

impl Node {
    /// Being tried right now, so it may already have reached the receiver.
    pub fn is_sending(&self, id: &str) -> bool {
        lock(&self.shared.sending).contains(id)
    }

    /// The outbox, oldest first.
    pub fn queued(&self) -> Result<Vec<Queued>, Error> {
        Ok(self.shared.store.queued()?)
    }

    /// Stops waiting to send it.
    pub fn cancel(&self, id: &str) -> Result<(), Error> {
        Ok(self.shared.store.unqueue(id)?)
    }

    /// Tries what waits in the outbox: for one peer that just came online, or for
    /// everyone online; gives up on what waited too long. Gives what left the outbox,
    /// which `Event::Settled` also tells.
    pub fn flush_outbox(&self, only: Option<&str>) -> Vec<Record> {
        let mut done = Vec::new();
        let Ok(_flushing) = self.shared.flushing.try_lock() else {
            return done;
        };
        let queued = match self.shared.store.queued() {
            Ok(queued) => queued,
            Err(error) => {
                self.emit(Event::Problem(format!("读不了发件箱：{error}")));
                return done;
            }
        };
        let mut unreachable = HashSet::new();
        for item in queued {
            if only.is_some_and(|id| id != item.to) || unreachable.contains(&item.to) {
                continue;
            }
            let outcome = if expired(&item.queued_at, self.shared.outbox_lifetime) {
                Err(Error::Invalid("对方很久都没有上线，已不再等待".into()))
            } else {
                let Some(peer) = lock(&self.shared.peers).get(&item.to).cloned() else {
                    continue;
                };
                lock(&self.shared.sending).insert(item.envelope.id.clone());
                let outcome = self.try_deliver(&peer, &item.envelope);
                lock(&self.shared.sending).remove(&item.envelope.id);
                outcome
            };
            let (state, error) = match outcome {
                Ok(()) => (State::Delivered, None),
                // A key that changed may be someone else answering for the receiver: keep
                // the message for the real one until it expires.
                Err(error) if is_retryable(&error) || matches!(error, Error::KeyChanged(_)) => {
                    unreachable.insert(item.to.clone());
                    continue;
                }
                Err(error) => (State::Failed, Some(error.to_string())),
            };
            let peer = Peer {
                id: item.to.clone(),
                name: item.to_name.clone(),
                ..Peer::default()
            };
            let settled = self.shared.store.unqueue(&item.envelope.id).and_then(|()| {
                let record = record(Direction::Out, &peer, &item.envelope, state, error);
                if self.shared.log_sent {
                    self.shared.store.append_log(&record)?;
                }
                Ok(record)
            });
            match settled {
                Ok(record) => {
                    done.push(record.clone());
                    self.emit(Event::Settled(record));
                }
                Err(error) => self.emit(Event::Problem(format!("发件箱写不进去：{error}"))),
            }
        }
        done
    }
}

pub(super) fn expired(queued_at: &str, lifetime: Duration) -> bool {
    let lifetime = chrono::Duration::from_std(lifetime).unwrap_or(chrono::Duration::MAX);
    DateTime::parse_from_rfc3339(queued_at)
        .map(|at| Utc::now().signed_duration_since(at) >= lifetime)
        .unwrap_or(true)
}
