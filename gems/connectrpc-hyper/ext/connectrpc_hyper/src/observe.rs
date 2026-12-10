//! Connection observations for `connection_observer:` (instrumentation plan
//! D7). Only a driver given an observer has an `Observer`; without one every
//! hook below is an `Option` check, and no queue or lock exists.
//!
//! One transport-wide lock guards a bounded FIFO of discrete events (attempt
//! verdicts and connection closes) and the facts the snapshot derives from:
//! open attempts, ready connections and their leases, the origins' last
//! verdicts and the callers waiting for a dial. Hooks run on tokio workers
//! and Ruby threads alike and never call Ruby; Ruby's dispatcher thread
//! copies a batch under the lock (`take`) and builds Ruby values only after
//! releasing it, so a garbage collection that frees a driver (and closes its
//! observer) can never find the lock held by its own thread.
//!
//! Lock order: an origin's state lock, then this lock. Nothing is called
//! while this lock is held.
//!
//! Attempts: a dial opens one (`attempt`) and ends it once: a verdict
//! (`Attempt::fail`, or `Attempt::ready` at the counting point, when the pool
//! or a call first uses the connection) or an abandonment (`Attempt`
//! dropped). Only a verdict publishes `attempt_finished` or touches the
//! origin's last verdict.
//!
//! Connections: a counted connection admits calls (`active`) until it stops
//! (`Hooks::end`, an owned lease's end, or `closing`), then drains
//! (`draining`) until its last lease ends, and then leaves the counts,
//! publishing `connection_closed` with its first recorded reason unless
//! `close` stopped it (`silent`).
use std::collections::{HashMap, VecDeque};
use std::pin::pin;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Instant;

use tokio::sync::Notify;

use crate::conn::Origin;
use crate::failure::Failure;

/// Discrete events kept for a stalled dispatcher; a full FIFO drops the new
/// event and counts it.
pub const CAPACITY: usize = 256;

/// Why a counted connection stopped admitting: its `connection_closed`
/// outcome.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reason {
    Goaway,
    Closed,
    KeepaliveTimeout,
}

impl Reason {
    fn outcome(self) -> &'static str {
        match self {
            Reason::Goaway => "goaway",
            Reason::Closed => "closed",
            Reason::KeepaliveTimeout => "keepalive_timeout",
        }
    }

    fn code(self) -> u8 {
        match self {
            Reason::Goaway => 1,
            Reason::Closed => 2,
            Reason::KeepaliveTimeout => 3,
        }
    }

    fn from_code(code: u8) -> Option<Self> {
        match code {
            1 => Some(Reason::Goaway),
            2 => Some(Reason::Closed),
            3 => Some(Reason::KeepaliveTimeout),
            _ => None,
        }
    }
}

/// A failed dial's `attempt_finished` outcome.
pub fn outcome(failure: &Failure) -> &'static str {
    match failure.kind {
        "refused" => "refused",
        "connect_timeout" | "timeout" | "proxy_timeout" => "timeout",
        "tls" | "tls_verify" => "tls",
        "protocol" => "protocol",
        // A GOAWAY or reset with NO_ERROR is an orderly end.
        "goaway" | "reset" if failure.reset.unwrap_or(0) != 0 => "protocol",
        "goaway" | "reset" | "closed" => "closed",
        _ => "other",
    }
}

/// One discrete event: `attempt_finished` or `connection_closed`.
#[derive(Clone, Debug, PartialEq)]
pub struct Event {
    pub kind: &'static str,
    pub outcome: &'static str,
    pub duration: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Snapshot {
    pub state: &'static str,
    pub active: usize,
    pub draining: usize,
    pub pending_calls: usize,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Open,
    Closing,
    Closed,
}

#[derive(Default)]
struct OriginCounts {
    attempts: usize,
    active: usize,
    draining: usize,
    failed: bool,
}

impl OriginCounts {
    /// grpc-go's subchannel states, readiness by `active`.
    fn state(&self) -> &'static str {
        if self.active > 0 {
            "ready"
        } else if self.attempts > 0 {
            "connecting"
        } else if self.failed {
            "transient_failure"
        } else {
            "idle"
        }
    }
}

struct Record {
    origin: Origin,
    admitting: bool,
    leases: usize,
    silent: bool,
    reason: Option<Reason>,
}

struct State {
    phase: Phase,
    events: VecDeque<Event>,
    dropped: u64,
    origins: HashMap<Origin, OriginCounts>,
    records: HashMap<u64, Record>,
    next: u64,
    pending_calls: usize,
    /// Moves with every change a dispatcher may publish.
    version: u64,
}

impl State {
    fn counts(&mut self, origin: &Origin) -> &mut OriginCounts {
        self.origins.entry(origin.clone()).or_default()
    }

    fn push(&mut self, event: Event) {
        if self.events.len() >= CAPACITY {
            self.dropped += 1;
        } else {
            self.events.push_back(event);
        }
    }

    /// Stops admission on a counted connection, keeping its first reason,
    /// and lets it leave once no lease remains.
    fn stop(&mut self, id: u64, reason: Reason) -> bool {
        let Some(record) = self.records.get_mut(&id) else {
            return false;
        };
        record.reason.get_or_insert(reason);
        if record.admitting {
            record.admitting = false;
            let origin = record.origin.clone();
            let counts = self.counts(&origin);
            counts.active -= 1;
            counts.draining += 1;
        }
        self.leave_if_idle(id);
        true
    }

    fn leave_if_idle(&mut self, id: u64) {
        let idle = self
            .records
            .get(&id)
            .is_some_and(|record| !record.admitting && record.leases == 0);
        if !idle {
            return;
        }
        let record = self.records.remove(&id).expect("checked above");
        self.counts(&record.origin).draining -= 1;
        if !record.silent {
            self.push(Event {
                kind: "connection_closed",
                outcome: record.reason.unwrap_or(Reason::Closed).outcome(),
                duration: None,
            });
        }
    }

    fn snapshot(&self) -> Snapshot {
        let (active, draining) = self
            .origins
            .values()
            .fold((0, 0), |(active, draining), counts| {
                (active + counts.active, draining + counts.draining)
            });
        let state = match self.phase {
            Phase::Closed => "closed",
            Phase::Closing => "closing",
            // grpc-go's aggregation order, but idle with no origins: a new
            // transport has not failed.
            Phase::Open => ["ready", "connecting", "idle", "transient_failure"]
                .into_iter()
                .find(|state| self.origins.values().any(|counts| counts.state() == *state))
                .unwrap_or("idle"),
        };
        Snapshot {
            state,
            active,
            draining,
            pending_calls: self.pending_calls,
        }
    }
}

/// A batch for Ruby's dispatcher: the discrete events in order, then the
/// snapshot they were taken with.
pub struct Batch {
    pub events: Vec<Event>,
    pub snapshot: Snapshot,
    pub last: bool,
    pub version: u64,
}

pub struct Observer {
    state: Mutex<State>,
    changed: Notify,
}

impl Observer {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(State {
                phase: Phase::Open,
                events: VecDeque::new(),
                dropped: 0,
                origins: HashMap::new(),
                records: HashMap::new(),
                next: 0,
                pending_calls: 0,
                version: 0,
            }),
            changed: Notify::new(),
        })
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Applies `change` unless the observer is closed; a change that reports
    /// true moves the version and wakes the dispatcher after the lock is
    /// released.
    fn update<T>(&self, change: impl FnOnce(&mut State) -> (bool, T)) -> Option<T> {
        let (changed, value) = {
            let mut state = self.lock();
            if state.phase == Phase::Closed {
                return None;
            }
            let (changed, value) = change(&mut state);
            if changed {
                state.version += 1;
            }
            (changed, value)
        };
        if changed {
            self.changed.notify_waiters();
        }
        Some(value)
    }

    /// Opens a dial's attempt for `origin`.
    pub fn attempt(self: &Arc<Self>, origin: &Origin) -> Attempt {
        self.update(|state| {
            state.counts(origin).attempts += 1;
            (true, ())
        });
        Attempt {
            observer: self.clone(),
            origin: Box::new(origin.clone()),
            started: Instant::now(),
            settled: false,
        }
    }

    /// Counts a caller waiting for a dial until the guard drops.
    pub fn pending(self: &Arc<Self>) -> Pending {
        self.update(|state| {
            state.pending_calls += 1;
            (true, ())
        });
        Pending {
            observer: self.clone(),
        }
    }

    fn stop(&self, id: u64, reason: Reason) {
        self.update(|state| (state.stop(id, reason), ()));
    }

    fn lease(&self, id: u64) {
        self.update(|state| {
            if let Some(record) = state.records.get_mut(&id) {
                record.leases += 1;
            }
            (false, ())
        });
    }

    fn release(&self, id: u64, owned: bool) {
        self.update(|state| {
            let Some(record) = state.records.get_mut(&id) else {
                return (false, ());
            };
            record.leases -= 1;
            if owned {
                // A connection nothing else holds ends with its call.
                state.stop(id, Reason::Closed);
            } else {
                state.leave_if_idle(id);
            }
            (true, ())
        });
    }

    /// `close` began: the state is `closing` and every connection still
    /// admitting stops silently, staying counted while leased.
    pub fn closing(&self) {
        self.update(|state| {
            state.phase = Phase::Closing;
            let admitting: Vec<u64> = state
                .records
                .iter()
                .filter(|(_, record)| record.admitting)
                .map(|(id, _)| *id)
                .collect();
            for id in admitting {
                if let Some(record) = state.records.get_mut(&id) {
                    record.silent = true;
                }
                state.stop(id, Reason::Closed);
            }
            (true, ())
        });
    }

    /// The final state: `closed` with zero counts. Every open attempt and
    /// counted connection is settled, the queue is closed and every later
    /// update is ignored.
    pub fn close(&self) {
        self.update(|state| {
            state.phase = Phase::Closed;
            state.origins.clear();
            state.records.clear();
            state.pending_calls = 0;
            (true, ())
        });
    }

    /// Events dropped because the FIFO was full.
    pub fn dropped(&self) -> u64 {
        self.lock().dropped
    }

    /// Drains the FIFO and copies the snapshot.
    pub fn take(&self) -> Batch {
        let mut state = self.lock();
        Batch {
            events: state.events.drain(..).collect(),
            snapshot: state.snapshot(),
            last: state.phase == Phase::Closed,
            version: state.version,
        }
    }

    /// For specs: [snapshot, open attempts, dropped].
    pub fn inspect(&self) -> (Snapshot, usize, u64) {
        let state = self.lock();
        let attempts = state.origins.values().map(|counts| counts.attempts).sum();
        (state.snapshot(), attempts, state.dropped)
    }

    /// Resolves once the version moved past `seen` or the observer closed.
    pub async fn changed(&self, seen: u64) {
        loop {
            let notified = self.changed.notified();
            let mut notified = pin!(notified);
            notified.as_mut().enable();
            {
                let state = self.lock();
                if state.version != seen || state.phase == Phase::Closed {
                    return;
                }
            }
            notified.await;
        }
    }
}

/// One dial's attempt; dropped without a verdict, it is abandoned.
pub struct Attempt {
    observer: Arc<Observer>,
    /// Boxed: an attempt travels inside results and connections.
    origin: Box<Origin>,
    started: Instant,
    settled: bool,
}

impl Attempt {
    fn duration(&self) -> f64 {
        self.started.elapsed().as_secs_f64()
    }

    /// A failed verdict: publishes `attempt_finished` and makes it the
    /// origin's last verdict.
    pub fn fail(mut self, failure: &Failure) {
        self.settled = true;
        let event = Event {
            kind: "attempt_finished",
            outcome: outcome(failure),
            duration: Some(self.duration()),
        };
        self.observer.update(|state| {
            let counts = state.counts(&self.origin);
            counts.attempts -= 1;
            counts.failed = true;
            state.push(event);
            (true, ())
        });
    }

    /// The `ready` verdict, at the point the connection is first used: it
    /// enters the counts as admitting, attached to `hooks`.
    pub fn ready(mut self, hooks: &Hooks) {
        self.settled = true;
        let event = Event {
            kind: "attempt_finished",
            outcome: "ready",
            duration: Some(self.duration()),
        };
        let id = self.observer.update(|state| {
            let counts = state.counts(&self.origin);
            counts.attempts -= 1;
            counts.failed = false;
            counts.active += 1;
            let id = state.next;
            state.next += 1;
            let silent = state.phase == Phase::Closing;
            state.records.insert(
                id,
                Record {
                    origin: (*self.origin).clone(),
                    admitting: true,
                    leases: 0,
                    silent,
                    reason: None,
                },
            );
            state.push(event);
            (true, id)
        });
        if let Some(id) = id {
            hooks.attach(Counted {
                observer: self.observer.clone(),
                id,
            });
        }
    }
}

impl Drop for Attempt {
    fn drop(&mut self) {
        if !self.settled {
            self.observer.update(|state| {
                state.counts(&self.origin).attempts -= 1;
                (true, ())
            });
        }
    }
}

/// A caller counted in `pending_calls`.
pub struct Pending {
    observer: Arc<Observer>,
}

impl Drop for Pending {
    fn drop(&mut self) {
        self.observer.update(|state| {
            state.pending_calls = state.pending_calls.saturating_sub(1);
            (true, ())
        });
    }
}

struct Counted {
    observer: Arc<Observer>,
    id: u64,
}

/// One connection's link to its record, shared by its wire tap (HTTP/2),
/// its dispatcher and the pool. It also keeps the dispatcher's failure, for
/// a dial that ends before the server's preface. A connection that ends or
/// stops admitting sets `ended` before it looks for a record; the counting
/// point attaches the record before it looks at `ended` (both SeqCst), so an
/// end that races the attach is never lost.
#[derive(Default)]
pub struct Hooks {
    record: OnceLock<Counted>,
    ended: AtomicU8,
    timed_out: AtomicBool,
    failure: OnceLock<Failure>,
}

impl Hooks {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// The connection stopped admitting: a GOAWAY, its dispatcher's end, or
    /// the pool retiring it. The first reason sticks.
    pub fn end(&self, reason: Reason) {
        let _ = self
            .ended
            .compare_exchange(0, reason.code(), Ordering::SeqCst, Ordering::SeqCst);
        if let Some(counted) = self.record.get() {
            counted.observer.stop(counted.id, reason);
        }
    }

    fn attach(&self, counted: Counted) {
        let counted = match self.record.set(counted) {
            Ok(()) => self.record.get().expect("just set"),
            Err(_) => return,
        };
        if let Some(reason) = Reason::from_code(self.ended.load(Ordering::SeqCst)) {
            counted.observer.stop(counted.id, reason);
        }
    }

    /// A call's hold on the counted connection. `owned`: nothing else holds
    /// the connection, so it ends with this lease.
    pub fn lease(&self, owned: bool) -> Option<LeaseGuard> {
        let counted = self.record.get()?;
        counted.observer.lease(counted.id);
        Some(LeaseGuard {
            observer: counted.observer.clone(),
            id: counted.id,
            owned,
        })
    }

    /// Records the dispatcher's failure, once.
    pub fn failed(&self, failure: Failure, timed_out: bool) {
        self.timed_out.store(timed_out, Ordering::SeqCst);
        let _ = self.failure.set(failure);
    }

    pub fn failure(&self) -> Option<&Failure> {
        self.failure.get()
    }

    /// The dispatcher's failure was hyper's keepalive timeout.
    pub fn timed_out(&self) -> bool {
        self.timed_out.load(Ordering::SeqCst)
    }

    /// The dispatcher's end, by its failure: hyper's keepalive timeout, or
    /// any other end.
    pub fn end_reason(&self) -> Reason {
        if self.timed_out() {
            Reason::KeepaliveTimeout
        } else {
            Reason::Closed
        }
    }
}

/// Ends an HTTP/1.1 connection's record when the connection itself goes:
/// one HTTP/1.1 connection serves one call at a time, so it stays admitting
/// (`active`) while leased or parked.
pub struct Tenure(pub Arc<Hooks>);

impl Drop for Tenure {
    fn drop(&mut self) {
        self.0.end(Reason::Closed);
    }
}

pub struct LeaseGuard {
    observer: Arc<Observer>,
    id: u64,
    owned: bool,
}

impl Drop for LeaseGuard {
    fn drop(&mut self) {
        self.observer.release(self.id, self.owned);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn origin(host: &str) -> Origin {
        Origin {
            https: false,
            host: host.to_owned(),
            port: 80,
            proxy: None,
        }
    }

    fn snapshot(observer: &Observer) -> Snapshot {
        observer.inspect().0
    }

    #[test]
    fn an_empty_transport_is_idle_and_states_aggregate_in_grpc_order() {
        let observer = Observer::new();
        assert_eq!(snapshot(&observer).state, "idle");
        let failed = observer.attempt(&origin("a"));
        failed.fail(&Failure::new("refused", "refused"));
        assert_eq!(snapshot(&observer).state, "transient_failure");
        let pending = observer.attempt(&origin("b"));
        assert_eq!(snapshot(&observer).state, "connecting");
        let hooks = Hooks::new();
        pending.ready(&hooks);
        let snapshot = snapshot(&observer);
        assert_eq!((snapshot.state, snapshot.active), ("ready", 1));
        hooks.end(Reason::Goaway);
        // b's connection left, so b is idle, which outranks a's failure.
        assert_eq!(observer.inspect().0.state, "idle");
    }

    #[test]
    fn an_abandoned_attempt_publishes_nothing_and_keeps_the_last_verdict() {
        let observer = Observer::new();
        observer
            .attempt(&origin("a"))
            .fail(&Failure::new("connect_timeout", "timed out"));
        let first = observer.take();
        drop(observer.attempt(&origin("a")));
        let batch = observer.take();
        assert_eq!(first.events.len(), 1);
        assert!(batch.events.is_empty());
        assert_eq!(batch.snapshot.state, "transient_failure");
    }

    #[test]
    fn a_connection_drains_until_its_last_lease_and_keeps_its_first_reason() {
        let observer = Observer::new();
        let hooks = Hooks::new();
        observer.attempt(&origin("a")).ready(&hooks);
        let lease = hooks.lease(false).expect("counted");
        hooks.end(Reason::Goaway);
        hooks.end(Reason::Closed);
        let held = observer.take();
        assert_eq!((held.snapshot.active, held.snapshot.draining), (0, 1));
        drop(lease);
        let batch = observer.take();
        assert_eq!(batch.snapshot.draining, 0);
        assert_eq!(
            batch.events.last().map(|event| event.outcome),
            Some("goaway")
        );
    }

    #[test]
    fn an_end_before_the_attach_is_applied_at_the_attach() {
        let observer = Observer::new();
        let hooks = Hooks::new();
        hooks.end(Reason::KeepaliveTimeout);
        observer.attempt(&origin("a")).ready(&hooks);
        let batch = observer.take();
        assert_eq!(batch.snapshot.active, 0);
        let outcomes: Vec<_> = batch.events.iter().map(|event| event.outcome).collect();
        assert_eq!(outcomes, ["ready", "keepalive_timeout"]);
    }

    #[test]
    fn close_silences_admitting_connections_and_ends_with_zero_counts() {
        let observer = Observer::new();
        let hooks = Hooks::new();
        observer.attempt(&origin("a")).ready(&hooks);
        let lease = hooks.lease(false).expect("counted");
        let pending = observer.pending();
        observer.closing();
        let closing = observer.take();
        assert_eq!(
            closing.snapshot,
            Snapshot {
                state: "closing",
                active: 0,
                draining: 1,
                pending_calls: 1
            }
        );
        drop(lease);
        drop(pending);
        observer.close();
        let closed = observer.take();
        assert!(closed.events.is_empty(), "no connection_closed for close");
        assert!(closed.last);
        assert_eq!(closed.snapshot.state, "closed");
        assert_eq!(closed.snapshot.pending_calls, 0);
    }

    #[test]
    fn a_full_fifo_drops_new_events_and_counts_them() {
        let observer = Observer::new();
        for _ in 0..CAPACITY + 3 {
            observer
                .attempt(&origin("a"))
                .fail(&Failure::new("refused", "refused"));
        }
        assert_eq!(observer.dropped(), 3);
        assert_eq!(observer.take().events.len(), CAPACITY);
    }

    #[test]
    fn failures_map_to_attempt_outcomes() {
        let goaway = |code| Failure {
            reset: Some(code),
            ..Failure::new("goaway", "goaway")
        };
        assert_eq!(outcome(&goaway(0)), "closed");
        assert_eq!(outcome(&goaway(1)), "protocol");
        assert_eq!(outcome(&Failure::new("tls_verify", "")), "tls");
        assert_eq!(outcome(&Failure::new("dns", "")), "other");
    }
}
