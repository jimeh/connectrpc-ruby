//! Property tests for the frame tap (docs/plans/fuzzing.md D3 item 8): the
//! `Wire` record and the retry answers equal a whole-buffer model after every
//! read and every write, under generated frame sequences, read splits and
//! socket write results. The model walks frames from RFC 9113 section 4.1's
//! layout and the record rules in this module's parent doc comment; it shares
//! no code with `Frames`.
//!
//! - `frame_tap.read` feeds server bytes through `Frames::read` and through
//!   `Tap::poll_read` over a scripted socket, split by the case's read caps
//!   (`chunks`; 0 is a `Pending` poll, the last nonzero cap repeats).
//! - `frame_tap.write` reads a server preface (`config`), takes stream
//!   indexes on real `Mark`s, then writes client bytes through `Tap` as h2's
//!   `poll_write_buf` does: vectored when the socket says so, each write
//!   re-offering the bytes not yet accepted. Each split is one write:
//!   `[offer, result, slice sizes...]`, where `offer` caps the bytes offered,
//!   `result` is -1 for `Pending`, -2 for an error or the count the socket
//!   accepts, and the slice sizes split a vectored offer (the rest is the
//!   last slice). Offers and counts clamp to the input, so a shrunk input
//!   keeps a valid script. A final server SETTINGS read checks that a
//!   disabled client reader leaves the server reader running.
use std::io::{self, IoSlice};
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll, Waker};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

use super::{Frames, Mark, Tap, Wire};
use crate::fuzz::{self, Case, Json, Property, Rng, Target, Trace, obj};
use crate::observe::Hooks;

pub const TARGET: Target = Target {
    name: "frame_tap",
    properties: &["frame_tap.read", "frame_tap.write"],
    elsewhere: &[],
};

/// The model: RFC 9113 section 4.1 frame layout (a 24-bit length, 8-bit
/// type, 8-bit flags, a reserved bit and a 31-bit stream id), the frame types
/// of section 6 and the record rules `wire.rs` documents.
mod model {
    const HEAD: usize = 9;
    const HEADERS: u8 = 0x1;
    const SETTINGS: u8 = 0x4;
    const GOAWAY: u8 = 0x7;
    const CONTINUATION: u8 = 0x9;
    const ACK: u8 = 0x1;
    /// The client connection preface (RFC 9113 3.4), which h2 writes and the
    /// tap skips without reading it.
    pub const PREFACE: usize = 24;

    struct Header {
        length: usize,
        kind: u8,
        flags: u8,
        stream: u32,
    }

    fn header(bytes: &[u8], at: usize) -> Option<Header> {
        let head = bytes.get(at..at + HEAD)?;
        Some(Header {
            length: usize::from(head[0]) << 16 | usize::from(head[1]) << 8 | usize::from(head[2]),
            kind: head[3],
            flags: head[4],
            stream: u32::from_be_bytes([head[5] & 0x7f, head[6], head[7], head[8]]),
        })
    }

    fn word(bytes: &[u8]) -> u32 {
        u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]])
    }

    /// What the server bytes received so far say.
    #[derive(Default)]
    pub struct Server {
        pub goaway: Option<u32>,
        pub code: Option<u32>,
        pub started: bool,
        pub refused: bool,
        pub disabled: bool,
    }

    /// Walks the server's frames from the start. A GOAWAY that is not on
    /// stream 0 or is shorter than its 8-byte last stream id and error code
    /// (RFC 9113 6.8) breaks the reader at its header; a GOAWAY's last id
    /// and code count once its whole payload has arrived, and one that raises
    /// the last id breaks the reader there. A non-ACK SETTINGS (the server's
    /// preface, 3.4) counts once its whole payload has arrived. The first
    /// GOAWAY latches its code and whether it came before that SETTINGS. A
    /// broken reader disables the record, counts as started (it can no longer
    /// vouch for a missing preface) and reads nothing more.
    pub fn server(bytes: &[u8]) -> Server {
        let mut facts = Server::default();
        let mut at = 0;
        while let Some(head) = header(bytes, at) {
            if head.kind == GOAWAY && (head.stream != 0 || head.length < 8) {
                facts.disabled = true;
                facts.started = true;
                break;
            }
            let end = at + HEAD + head.length;
            if end > bytes.len() {
                break;
            }
            let payload = &bytes[at + HEAD..end];
            if head.kind == SETTINGS && head.flags & ACK == 0 {
                facts.started = true;
            }
            if head.kind == GOAWAY {
                let last = word(payload) & 0x7fff_ffff;
                if facts.goaway.is_some_and(|current| last > current) {
                    facts.disabled = true;
                    facts.started = true;
                    break;
                }
                if facts.goaway.is_none() {
                    facts.code = Some(word(&payload[4..]));
                    facts.refused = !facts.started;
                }
                facts.goaway = Some(last);
            }
            at = end;
        }
        facts
    }

    /// What the client bytes written so far say.
    #[derive(Default)]
    pub struct Client {
        pub offered: u32,
        pub acked: bool,
        pub disabled: bool,
    }

    /// Walks the client's frames after the preface. `accepted` bytes reached
    /// the socket; `offered` is the furthest end any write offered. A
    /// HEADERS frame (not CONTINUATION) or a SETTINGS ACK counts once its
    /// 9-byte header lies within the offered bytes. h2 sends no frame type
    /// above CONTINUATION, so such a header stops the walk, and disables the
    /// record once it lies within the accepted bytes.
    pub fn client(bytes: &[u8], accepted: usize, offered: usize) -> Client {
        let mut facts = Client::default();
        let offered_bytes = &bytes[..offered.min(bytes.len())];
        let mut at = PREFACE;
        while let Some(head) = header(offered_bytes, at) {
            if head.kind > CONTINUATION {
                facts.disabled = at + HEAD <= accepted;
                break;
            }
            if head.kind == HEADERS {
                facts.offered = facts.offered.max(head.stream);
            }
            if head.kind == SETTINGS && head.flags & ACK != 0 {
                facts.acked = true;
            }
            at += HEAD + head.length;
        }
        facts
    }

    /// The record and the retry answers for marks taken in order: index i is
    /// stream 2i + 1, unprocessed when the record is trusted and a GOAWAY's
    /// last id is below it (RFC 9113 6.8), and unsent when also no HEADERS
    /// frame for it or a later stream was offered.
    pub fn record(server: &Server, client: &Client, marks: usize) -> super::Json {
        let disabled = server.disabled || client.disabled;
        let unprocessed: Vec<bool> = (0..marks)
            .map(|index| !disabled && server.goaway.is_some_and(|last| stream(index) > last))
            .collect();
        let unsent: Vec<bool> = (0..marks)
            .map(|index| unprocessed[index] && client.offered < stream(index))
            .collect();
        super::record_json(super::Facts {
            goaway: server.goaway,
            code: server.code,
            started: server.started,
            refused: server.refused,
            disabled,
            offered: client.offered,
            acked: client.acked,
            unprocessed,
            unsent,
        })
    }

    fn stream(index: usize) -> u32 {
        u32::try_from(2 * index + 1).unwrap_or(u32::MAX)
    }
}

struct Facts {
    goaway: Option<u32>,
    code: Option<u32>,
    started: bool,
    refused: bool,
    disabled: bool,
    offered: u32,
    acked: bool,
    unprocessed: Vec<bool>,
    unsent: Vec<bool>,
}

fn record_json(facts: Facts) -> Json {
    obj([
        ("goaway", facts.goaway.into()),
        ("code", facts.code.into()),
        ("started", facts.started.into()),
        ("refused", facts.refused.into()),
        ("disabled", facts.disabled.into()),
        ("offered", facts.offered.into()),
        ("acked", facts.acked.into()),
        ("unprocessed", facts.unprocessed.into()),
        ("unsent", facts.unsent.into()),
    ])
}

/// What the production record and marks say.
fn observe(wire: &Wire, marks: &[Arc<Mark>]) -> Json {
    use std::sync::atomic::Ordering;
    record_json(Facts {
        goaway: wire
            .going_away()
            .then(|| wire.goaway.load(Ordering::SeqCst)),
        code: wire.goaway_code(),
        started: wire.started.load(Ordering::SeqCst),
        refused: wire.refused.load(Ordering::SeqCst),
        disabled: wire.disabled.load(Ordering::SeqCst),
        offered: wire.offered.load(Ordering::SeqCst),
        acked: wire.acked(),
        unprocessed: marks.iter().map(|mark| mark.unprocessed()).collect(),
        unsent: marks.iter().map(|mark| mark.unsent()).collect(),
    })
}

fn wire_with_marks(count: usize) -> (Arc<Wire>, Vec<Arc<Mark>>) {
    let wire = Wire::new(Arc::default(), Hooks::new());
    let marks = (0..count)
        .map(|_| {
            let mark = Mark::new(wire.clone());
            mark.take_index();
            mark
        })
        .collect();
    (wire, marks)
}

fn config_usize(case: &Case, key: &str, default: usize, max: usize) -> usize {
    case.config
        .get(key)
        .and_then(Json::as_i64)
        .and_then(|value| usize::try_from(value).ok())
        .unwrap_or(default)
        .min(max)
}

fn context() -> Context<'static> {
    Context::from_waker(Waker::noop())
}

/// Ends a run early at the first step that differs from the model's.
fn diverged(trace: &Trace, expected: &Trace) -> bool {
    expected.get(trace.len() - 1) != trace.last()
}

// ---------------------------------------------------------------------------
// The scripted socket: each poll takes the one action the driver set, so a
// second inner poll in one tap poll fails, and records what it was given.

#[derive(Clone)]
enum ReadAction {
    Pending,
    Data(Vec<u8>),
    Eof,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Scripted {
    Pending,
    Err,
    Accept(usize),
}

impl Scripted {
    fn decode(value: Option<&Json>, offered: usize) -> Self {
        match value.and_then(Json::as_i64) {
            Some(-1) => Scripted::Pending,
            Some(count) if count >= 0 => {
                Scripted::Accept(usize::try_from(count).unwrap_or(usize::MAX).min(offered))
            }
            Some(_) => Scripted::Err,
            None => Scripted::Accept(offered),
        }
    }

    fn json(self) -> Json {
        match self {
            Scripted::Pending => "pending".into(),
            Scripted::Err => "err".into(),
            Scripted::Accept(count) => count.into(),
        }
    }
}

struct Io {
    vectored: bool,
    read: Option<ReadAction>,
    write: Option<Scripted>,
    calls: usize,
    method: &'static str,
    seen: Vec<u8>,
}

impl Io {
    fn new(vectored: bool) -> Self {
        Self {
            vectored,
            read: None,
            write: None,
            calls: 0,
            method: "none",
            seen: Vec::new(),
        }
    }

    fn written(&mut self) -> Poll<io::Result<usize>> {
        match self.write.take() {
            Some(Scripted::Pending) => Poll::Pending,
            Some(Scripted::Err) => Poll::Ready(Err(io::Error::other("scripted write error"))),
            Some(Scripted::Accept(count)) => Poll::Ready(Ok(count.min(self.seen.len()))),
            None => Poll::Ready(Err(io::Error::other("a write beyond the script"))),
        }
    }
}

impl AsyncRead for Io {
    fn poll_read(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        this.calls += 1;
        match this.read.take() {
            Some(ReadAction::Pending) => Poll::Pending,
            Some(ReadAction::Data(bytes)) => {
                let count = bytes.len().min(buf.remaining());
                buf.put_slice(&bytes[..count]);
                this.seen = bytes[..count].to_vec();
                Poll::Ready(Ok(()))
            }
            Some(ReadAction::Eof) => Poll::Ready(Ok(())),
            None => Poll::Ready(Err(io::Error::other("a read beyond the script"))),
        }
    }
}

impl AsyncWrite for Io {
    fn poll_write(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        this.calls += 1;
        this.method = "write";
        this.seen = buf.to_vec();
        this.written()
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        _cx: &mut Context<'_>,
        bufs: &[IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        this.calls += 1;
        this.method = "vectored";
        this.seen = bufs.iter().flat_map(|buf| buf.iter().copied()).collect();
        this.written()
    }

    fn is_write_vectored(&self) -> bool {
        self.vectored
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

/// Polls the tap's read once with `action` scripted, into a buffer already
/// holding `prefill` bytes. Returns the step's fields: the poll result, the
/// bytes delivered past the prefill, whether the prefill and the delivered
/// bytes are exactly what the socket gave, and the inner polls.
fn tap_read(tap: &mut Tap<Io>, action: ReadAction, prefill: usize) -> Vec<(&'static str, Json)> {
    let junk: Vec<u8> = (0..prefill).map(|at| 0xa5 ^ at as u8).collect();
    let size = match &action {
        ReadAction::Data(bytes) => bytes.len(),
        _ => 0,
    };
    tap.inner.read = Some(action);
    tap.inner.calls = 0;
    tap.inner.seen.clear();
    let mut storage = vec![0; prefill + size + 8];
    let mut buf = ReadBuf::new(&mut storage);
    buf.put_slice(&junk);
    let poll = match Pin::new(&mut *tap).poll_read(&mut context(), &mut buf) {
        Poll::Pending => "pending",
        Poll::Ready(Ok(())) => "ready",
        Poll::Ready(Err(_)) => "err",
    };
    let filled = buf.filled();
    let intact =
        filled.starts_with(&junk) && filled[prefill.min(filled.len())..] == tap.inner.seen[..];
    vec![
        ("poll", poll.into()),
        ("delivered", filled.len().saturating_sub(prefill).into()),
        ("intact", intact.into()),
        ("calls", tap.inner.calls.into()),
    ]
}

fn step(fields: Vec<(&'static str, Json)>) -> Json {
    Json::Obj(
        fields
            .into_iter()
            .map(|(key, value)| (key.to_owned(), value))
            .collect(),
    )
}

// ---------------------------------------------------------------------------
// Frame builders and generators.

const DATA: u8 = 0x0;
const HEADERS: u8 = 0x1;
const RST_STREAM: u8 = 0x3;
const SETTINGS: u8 = 0x4;
const PING: u8 = 0x6;
const GOAWAY: u8 = 0x7;
const WINDOW_UPDATE: u8 = 0x8;
const CONTINUATION: u8 = 0x9;
const ACK: u8 = 0x1;
const END_HEADERS: u8 = 0x4;
const RESERVED: u32 = 0x8000_0000;
const CLIENT_PREFACE: &[u8; 24] = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";

fn frame(kind: u8, flags: u8, stream: u32, payload: &[u8]) -> Vec<u8> {
    let length = (payload.len() as u32).to_be_bytes();
    let mut bytes = vec![length[1], length[2], length[3], kind, flags];
    bytes.extend_from_slice(&stream.to_be_bytes());
    bytes.extend_from_slice(payload);
    bytes
}

fn goaway_payload(last: u32, code: u32) -> Vec<u8> {
    let mut payload = last.to_be_bytes().to_vec();
    payload.extend_from_slice(&code.to_be_bytes());
    payload
}

/// Truncation and the shared mutations, sometimes.
fn damage(rng: &mut Rng, mut bytes: Vec<u8>) -> Vec<u8> {
    if rng.chance(0.15) && !bytes.is_empty() {
        let at = rng.below(bytes.len());
        bytes.truncate(at);
    }
    if rng.chance(0.25) {
        for _ in 0..rng.range(1, 2) {
            bytes = fuzz::mutate(rng, &bytes);
        }
    }
    bytes
}

fn server_frame(rng: &mut Rng, last: &mut u32) -> Vec<u8> {
    match rng.weighted(&[(0, 4), (1, 2), (2, 7), (3, 4)]) {
        0 => {
            let length = rng.pick(&[0, 6, 6, 12, 18, 1, 5, 7]);
            let flags = (rng.below(256) as u8) & !ACK;
            let stream = if rng.chance(0.1) {
                rng.range(1, 9) as u32
            } else {
                0
            };
            frame(SETTINGS, flags, stream, &rng.bytes(length))
        }
        1 => {
            let length = rng.pick(&[0, 0, 0, 6]);
            frame(
                SETTINGS,
                ACK | (rng.below(256) as u8 & !ACK),
                0,
                &rng.bytes(length),
            )
        }
        2 => {
            let stream = match rng.below(16) {
                0 => rng.range(1, 9) as u32,
                1 => RESERVED,
                2 => RESERVED | rng.range(1, 5) as u32,
                _ => 0,
            };
            *last = match rng.below(8) {
                0..=2 => last.saturating_sub(rng.range(1, 4) as u32),
                3 => *last,
                4 => last.saturating_add(rng.range(1, 4) as u32),
                5 | 6 => rng.below(12) as u32,
                _ => (rng.next_u64() as u32) & 0x7fff_ffff,
            };
            let id = *last | if rng.chance(0.2) { RESERVED } else { 0 };
            let code = if rng.chance(0.5) {
                rng.pick(&[0, 1, 2, 11, u32::MAX])
            } else {
                rng.next_u64() as u32
            };
            let mut payload = goaway_payload(id, code);
            match rng.weighted(&[(0, 2), (1, 6), (2, 2)]) {
                0 => payload.truncate(rng.range(0, 7)),
                1 => {}
                _ => {
                    let extra = rng.range(1, 24);
                    payload.extend(rng.bytes(extra));
                }
            }
            frame(GOAWAY, rng.below(256) as u8, stream, &payload)
        }
        _ => {
            let kind = rng.pick(&[
                DATA,
                HEADERS,
                0x2,
                RST_STREAM,
                0x5,
                PING,
                WINDOW_UPDATE,
                CONTINUATION,
                0xa,
                0xff,
            ]);
            let kind = if kind == 0xff {
                rng.range(0xa, 0xff) as u8
            } else {
                kind
            };
            let length = rng.range(0, 24);
            let stream = rng.range(0, 9) as u32 | if rng.chance(0.1) { RESERVED } else { 0 };
            frame(kind, rng.below(256) as u8, stream, &rng.bytes(length))
        }
    }
}

/// Read caps biased to 1-byte reads and sizes that end around frame
/// headers; 0 is a `Pending` poll.
fn read_caps(rng: &mut Rng) -> Vec<Json> {
    let caps: Vec<usize> = match rng.weighted(&[(0, 2), (1, 3), (2, 3), (3, 3), (4, 2)]) {
        0 => Vec::new(),
        1 => vec![1],
        2 => (0..rng.range(1, 24))
            .map(|_| rng.pick(&[1, 2, 3, 4, 5, 8, 9, 10, 17, 18]))
            .collect(),
        3 => (0..rng.range(1, 32)).map(|_| rng.range(1, 7)).collect(),
        _ => (0..rng.range(1, 12))
            .map(|_| match rng.below(3) {
                0 => 1,
                1 => rng.range(1, 30),
                _ => rng.range(1, 400),
            })
            .collect(),
    };
    let mut out = Vec::new();
    for cap in caps {
        if rng.chance(0.1) {
            out.push(0usize.into());
        }
        out.push(cap.into());
    }
    out
}

fn generate_read(rng: &mut Rng) -> Option<Case> {
    let mut last = rng.below(8) as u32;
    let mut bytes = Vec::new();
    // The server's preface usually comes first (RFC 9113 3.4).
    if rng.chance(0.5) {
        bytes.extend(frame(SETTINGS, 0, 0, &[0, 3, 0, 0, 0, 100]));
    }
    for _ in 0..rng.range(0, 6) {
        bytes.extend(server_frame(rng, &mut last));
    }
    let input = damage(rng, bytes);
    let config = obj([
        ("marks", rng.range(0, 5).into()),
        ("prefill", rng.pick(&[0usize, 0, 0, 1, 5, 16]).into()),
    ]);
    Some(Case {
        config,
        input,
        chunks: read_caps(rng),
    })
}

fn client_stream(rng: &mut Rng) -> Vec<u8> {
    let mut bytes = if rng.chance(0.7) {
        CLIENT_PREFACE.to_vec()
    } else {
        rng.bytes(24)
    };
    let mut next = 1;
    for _ in 0..rng.range(0, 8) {
        let stream = rng.range(0, 9) as u32;
        match rng.weighted(&[(0, 2), (1, 3), (2, 6), (3, 2), (4, 3), (5, 1)]) {
            0 => {
                let length = 6 * rng.range(0, 2);
                bytes.extend(frame(SETTINGS, 0, 0, &rng.bytes(length)));
            }
            1 => bytes.extend(frame(SETTINGS, ACK, 0, &[])),
            2 => {
                let id = if rng.chance(0.8) {
                    next += 2;
                    next - 2
                } else {
                    stream
                };
                let id = id | if rng.chance(0.1) { RESERVED } else { 0 };
                let length = rng.range(0, 30);
                let whole = rng.chance(0.7);
                let flags = if whole { END_HEADERS } else { 0 };
                bytes.extend(frame(HEADERS, flags, id, &rng.bytes(length)));
                if !whole {
                    for left in (0..rng.range(1, 2)).rev() {
                        let length = rng.range(0, 12);
                        let flags = if left == 0 { END_HEADERS } else { 0 };
                        bytes.extend(frame(CONTINUATION, flags, id, &rng.bytes(length)));
                    }
                }
            }
            3 => {
                let length = rng.range(0, 30);
                bytes.extend(frame(DATA, rng.below(2) as u8, stream, &rng.bytes(length)));
            }
            4 => {
                let (kind, length, stream) = rng.pick(&[
                    (PING, 8, 0),
                    (RST_STREAM, 4, stream),
                    (WINDOW_UPDATE, 4, stream),
                    (GOAWAY, 8, 0),
                ]);
                bytes.extend(frame(kind, 0, stream, &rng.bytes(length)));
            }
            _ => {
                let kind = rng.range(0xa, 0xff) as u8;
                let length = rng.range(0, 12);
                bytes.extend(frame(
                    kind,
                    rng.below(256) as u8,
                    stream,
                    &rng.bytes(length),
                ));
            }
        }
    }
    damage(rng, bytes)
}

/// One write per step: offers that take everything, a little, or end
/// around frame headers; results that are pending, an error, nothing,
/// everything, a slice boundary or one byte either side of it.
fn write_script(rng: &mut Rng, size: usize, vectored: bool) -> Vec<Json> {
    (0..rng.range(1, 10))
        .map(|_| {
            let offer = match rng.below(4) {
                0 => 1 << 16,
                1 => rng.range(0, 24),
                2 => rng.pick(&[1, 8, 9, 10, 17, 18, 23, 24, 25, 33, 34]),
                _ => rng.range(0, size.max(1)),
            };
            let slices: Vec<usize> = if vectored {
                (0..rng.range(0, 4))
                    .map(|_| match rng.below(8) {
                        0 => 0,
                        1 | 2 => 1,
                        3..=5 => rng.range(1, 9),
                        _ => rng.range(1, 30),
                    })
                    .collect()
            } else {
                Vec::new()
            };
            let boundaries: Vec<usize> = slices
                .iter()
                .scan(0, |sum, size| {
                    *sum += size;
                    Some(*sum)
                })
                .collect();
            let result: i64 = match rng.weighted(&[(0, 2), (1, 2), (2, 1), (3, 3), (4, 3), (5, 2)])
            {
                0 => -1,
                1 => -2,
                2 => 0,
                3 => 1 << 16,
                4 if !boundaries.is_empty() => {
                    let at = rng.pick(&boundaries) as i64;
                    (at + rng.pick(&[-1, 0, 0, 1])).max(0)
                }
                _ => rng.range(0, offer.min(64)) as i64,
            };
            let mut item = vec![Json::from(offer), Json::from(result)];
            item.extend(slices.into_iter().map(Json::from));
            Json::Arr(item)
        })
        .collect()
}

fn generate_write(rng: &mut Rng) -> Option<Case> {
    let vectored = rng.chance(0.5);
    let marks = if rng.chance(0.1) { 0 } else { rng.range(1, 5) };
    let goaway = if rng.chance(0.85) {
        Json::from(rng.pick(&[0u32, 0, 1, 1, 2, 3, 4, 5, 7, 9]))
    } else {
        Json::Null
    };
    let input = client_stream(rng);
    let chunks = write_script(rng, input.len(), vectored);
    let config = obj([
        ("vectored", vectored.into()),
        ("marks", marks.into()),
        ("goaway", goaway),
        ("code", rng.pick(&[0u32, 2, 11]).into()),
        ("settings_first", rng.chance(0.5).into()),
    ]);
    Some(Case {
        config,
        input,
        chunks,
    })
}

// ---------------------------------------------------------------------------
// frame_tap.read

/// The reads a case's caps make: each cap bounds one read, 0 is a `Pending`
/// poll, the last nonzero cap repeats (all at once when there is none),
/// and an end of input follows the last byte.
fn read_plan(case: &Case) -> Vec<ReadAction> {
    let caps: Vec<usize> = case
        .chunks
        .iter()
        .map(|cap| {
            cap.as_i64()
                .and_then(|cap| usize::try_from(cap).ok())
                .unwrap_or(1)
        })
        .collect();
    let repeat = caps
        .iter()
        .rev()
        .find(|cap| **cap > 0)
        .copied()
        .unwrap_or(usize::MAX);
    let mut plan = Vec::new();
    let mut at = 0;
    let mut index = 0;
    while at < case.input.len() {
        let cap = caps.get(index).copied().unwrap_or(repeat);
        index += 1;
        if cap == 0 {
            plan.push(ReadAction::Pending);
            continue;
        }
        let end = at + cap.min(case.input.len() - at);
        plan.push(ReadAction::Data(case.input[at..end].to_vec()));
        at = end;
    }
    plan.push(ReadAction::Eof);
    plan
}

fn read_model(case: &Case) -> Option<Trace> {
    let marks = config_usize(case, "marks", 0, 16);
    let mut at = 0;
    let trace = read_plan(case)
        .into_iter()
        .map(|action| {
            let (op, delivered) = match &action {
                ReadAction::Pending => ("pending", 0),
                ReadAction::Data(bytes) => ("read", bytes.len()),
                ReadAction::Eof => ("eof", 0),
            };
            at += delivered;
            let record = model::record(
                &model::server(&case.input[..at]),
                &model::Client::default(),
                marks,
            );
            step(vec![
                ("op", op.into()),
                (
                    "poll",
                    (if op == "pending" { "pending" } else { "ready" }).into(),
                ),
                ("delivered", delivered.into()),
                ("intact", true.into()),
                ("calls", 1usize.into()),
                ("frames", record.clone()),
                ("tap", record),
            ])
        })
        .collect();
    Some(trace)
}

fn read_run(case: &Case, expected: &Trace) -> Trace {
    let marks = config_usize(case, "marks", 0, 16);
    let prefill = config_usize(case, "prefill", 0, 64);
    let (direct, direct_marks) = wire_with_marks(marks);
    let (tapped, tapped_marks) = wire_with_marks(marks);
    let mut frames = Frames::new(0);
    let mut tap = Tap::new(Io::new(false), tapped.clone());
    let mut trace = Vec::new();
    for action in read_plan(case) {
        let op = match &action {
            ReadAction::Pending => "pending",
            ReadAction::Data(bytes) => {
                frames.read(&direct, bytes);
                "read"
            }
            ReadAction::Eof => {
                frames.read(&direct, &[]);
                "eof"
            }
        };
        let mut fields = vec![("op", op.into())];
        fields.extend(tap_read(&mut tap, action, prefill));
        fields.push(("frames", observe(&direct, &direct_marks)));
        fields.push(("tap", observe(&tapped, &tapped_marks)));
        trace.push(step(fields));
        if diverged(&trace, expected) {
            break;
        }
    }
    trace
}

fn last_field(trace: &Trace, field: &str) -> Json {
    trace
        .last()
        .and_then(|step| step.get(field))
        .cloned()
        .unwrap_or(Json::Null)
}

fn read_outcome(trace: &Trace) -> Json {
    last_field(trace, "tap")
}

fn flag(record: &Json, field: &str) -> bool {
    record.get(field).and_then(Json::as_bool).unwrap_or(false)
}

fn any(record: &Json, field: &str) -> bool {
    record
        .get(field)
        .and_then(Json::as_arr)
        .is_some_and(|items| items.iter().any(|item| item.as_bool() == Some(true)))
}

fn read_class(record: &Json) -> String {
    let goaway = record
        .get("goaway")
        .is_some_and(|value| *value != Json::Null);
    let class = if flag(record, "disabled") {
        "disabled"
    } else if goaway && flag(record, "refused") {
        "refused"
    } else if goaway {
        "goaway"
    } else if flag(record, "started") {
        "started"
    } else {
        "none"
    };
    class.to_owned()
}

/// GOAWAYs and broken readers are what the read side decides retries by.
fn read_targeted(record: &Json) -> bool {
    flag(record, "disabled")
        || record
            .get("goaway")
            .is_some_and(|value| *value != Json::Null)
}

static READ: Property = Property {
    name: "frame_tap.read",
    target: "frame_tap",
    file: file!(),
    cases: 1000,
    generate: generate_read,
    model: read_model,
    run: read_run,
    outcome: read_outcome,
    class: read_class,
    coverage: Some((0.35, read_targeted)),
    split_head: 0,
    subject: "tap",
    sources: &["src/wire.rs"],
    predicates: &[],
};

#[test]
fn fuzz_frame_tap_read() {
    fuzz::run(&READ);
}

// ---------------------------------------------------------------------------
// frame_tap.write

struct WriteSetup {
    vectored: bool,
    marks: usize,
    server: Vec<u8>,
}

impl WriteSetup {
    fn of(case: &Case) -> Self {
        let config = &case.config;
        let mut server = Vec::new();
        if config.get("settings_first").and_then(Json::as_bool) == Some(true) {
            server.extend(frame(SETTINGS, 0, 0, &[0, 3, 0, 0, 0, 100]));
        }
        if let Some(last) = config.get("goaway").and_then(Json::as_i64) {
            let code = config.get("code").and_then(Json::as_i64).unwrap_or(0);
            let payload = goaway_payload(last as u32 & 0x7fff_ffff, code as u32);
            server.extend(frame(GOAWAY, 0, 0, &payload));
        }
        Self {
            vectored: config.get("vectored").and_then(Json::as_bool) == Some(true),
            marks: config_usize(case, "marks", 0, 16),
            server,
        }
    }
}

/// The server SETTINGS read after the writes.
fn closing_settings() -> Vec<u8> {
    frame(SETTINGS, 0, 0, &[0, 4, 0, 1, 0, 0])
}

/// One write: where its offer starts, its size, the slice sizes a vectored
/// write splits it into and the socket's scripted result.
struct WriteStep {
    start: usize,
    offered: usize,
    slices: Vec<usize>,
    result: Scripted,
}

fn write_plan(case: &Case) -> Vec<WriteStep> {
    let mut accepted = 0;
    case.chunks
        .iter()
        .map(|split| {
            let items = split.as_arr().unwrap_or(&[]);
            let number = |at: usize| {
                items
                    .get(at)
                    .and_then(Json::as_i64)
                    .and_then(|value| usize::try_from(value).ok())
            };
            let offered = number(0)
                .unwrap_or(usize::MAX)
                .min(case.input.len() - accepted);
            let result = Scripted::decode(items.get(1), offered);
            let mut left = offered;
            let mut slices = Vec::new();
            for at in 2..items.len() {
                let size = number(at).unwrap_or(0).min(left);
                slices.push(size);
                left -= size;
            }
            if left > 0 || slices.is_empty() {
                slices.push(left);
            }
            let step = WriteStep {
                start: accepted,
                offered,
                slices,
                result,
            };
            if let Scripted::Accept(count) = result {
                accepted += count;
            }
            step
        })
        .collect()
}

fn write_model(case: &Case) -> Option<Trace> {
    let setup = WriteSetup::of(case);
    let server = model::server(&setup.server);
    let mut trace = vec![step(vec![
        ("op", "server".into()),
        ("poll", "ready".into()),
        ("delivered", setup.server.len().into()),
        ("intact", true.into()),
        ("calls", 1usize.into()),
        (
            "record",
            model::record(&server, &model::client(&case.input, 0, 0), setup.marks),
        ),
    ])];
    let (mut accepted, mut offered) = (0, 0);
    for write in write_plan(case) {
        offered = offered.max(write.start + write.offered);
        if let Scripted::Accept(count) = write.result {
            accepted = write.start + count;
        }
        let client = model::client(&case.input, accepted, offered);
        trace.push(step(vec![
            ("op", "write".into()),
            (
                "method",
                (if setup.vectored { "vectored" } else { "write" }).into(),
            ),
            ("returned", write.result.json()),
            ("seen", true.into()),
            ("calls", 1usize.into()),
            ("record", model::record(&server, &client, setup.marks)),
        ]));
    }
    let settings = closing_settings();
    let mut both = setup.server.clone();
    both.extend_from_slice(&settings);
    trace.push(step(vec![
        ("op", "server".into()),
        ("poll", "ready".into()),
        ("delivered", settings.len().into()),
        ("intact", true.into()),
        ("calls", 1usize.into()),
        (
            "record",
            model::record(
                &model::server(&both),
                &model::client(&case.input, accepted, offered),
                setup.marks,
            ),
        ),
    ]));
    Some(trace)
}

fn write_run(case: &Case, expected: &Trace) -> Trace {
    let setup = WriteSetup::of(case);
    let (wire, marks) = wire_with_marks(setup.marks);
    let mut tap = Tap::new(Io::new(setup.vectored), wire.clone());
    let mut fields = vec![("op", "server".into())];
    fields.extend(tap_read(
        &mut tap,
        ReadAction::Data(setup.server.clone()),
        0,
    ));
    fields.push(("record", observe(&wire, &marks)));
    let mut trace = vec![step(fields)];
    if diverged(&trace, expected) {
        return trace;
    }
    for write in write_plan(case) {
        let offer = &case.input[write.start..write.start + write.offered];
        tap.inner.write = Some(write.result);
        tap.inner.calls = 0;
        tap.inner.method = "none";
        tap.inner.seen.clear();
        // As tokio-util's poll_write_buf: vectored when the socket says so.
        let poll = if AsyncWrite::is_write_vectored(&tap) {
            let mut slices = Vec::new();
            let mut at = 0;
            for size in &write.slices {
                slices.push(IoSlice::new(&offer[at..at + size]));
                at += size;
            }
            Pin::new(&mut tap).poll_write_vectored(&mut context(), &slices)
        } else {
            Pin::new(&mut tap).poll_write(&mut context(), offer)
        };
        let returned = match poll {
            Poll::Pending => Scripted::Pending,
            Poll::Ready(Err(_)) => Scripted::Err,
            Poll::Ready(Ok(count)) => Scripted::Accept(count),
        };
        trace.push(step(vec![
            ("op", "write".into()),
            ("method", tap.inner.method.into()),
            ("returned", returned.json()),
            ("seen", (tap.inner.seen == offer).into()),
            ("calls", tap.inner.calls.into()),
            ("record", observe(&wire, &marks)),
        ]));
        if diverged(&trace, expected) {
            return trace;
        }
    }
    let mut fields = vec![("op", "server".into())];
    fields.extend(tap_read(&mut tap, ReadAction::Data(closing_settings()), 0));
    fields.push(("record", observe(&wire, &marks)));
    trace.push(step(fields));
    trace
}

fn write_outcome(trace: &Trace) -> Json {
    last_field(trace, "record")
}

fn write_class(record: &Json) -> String {
    let class = if flag(record, "disabled") {
        "disabled"
    } else if any(record, "unsent") {
        "unsent"
    } else if any(record, "unprocessed") {
        "unprocessed-sent"
    } else if record
        .get("goaway")
        .is_some_and(|value| *value != Json::Null)
    {
        "processed"
    } else {
        "no-goaway"
    };
    class.to_owned()
}

/// A mark above the GOAWAY's cutoff is where offered HEADERS decide a retry.
fn write_targeted(record: &Json) -> bool {
    any(record, "unprocessed")
}

static WRITE: Property = Property {
    name: "frame_tap.write",
    target: "frame_tap",
    file: file!(),
    cases: 1000,
    generate: generate_write,
    model: write_model,
    run: write_run,
    outcome: write_outcome,
    class: write_class,
    coverage: Some((0.25, write_targeted)),
    split_head: 2,
    subject: "tap",
    sources: &["src/wire.rs"],
    predicates: &[],
};

#[test]
fn fuzz_frame_tap_write() {
    fuzz::run(&WRITE);
}
