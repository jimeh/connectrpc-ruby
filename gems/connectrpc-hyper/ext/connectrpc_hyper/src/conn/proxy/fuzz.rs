//! Property tests for the CONNECT reply reader (docs/plans/fuzzing.md D3
//! item 9): `tunnel` writes the CONNECT request and reads the proxy's reply
//! over a scripted socket that peeks and consumes, and its decision equals a
//! whole-buffer head model. The model ports `spec/support/fuzz/connect_head.rb`
//! and shares no code with `read_head` or `check_status`; core NetHTTP and the
//! Async `ProxyTunnel` run the same model over the same corpus file,
//! `spec/fixtures/fuzz/connect_head.jsonl`, under their own property names.
//!
//! A case's `config` holds the mode (`strict` rejects bytes that arrive with
//! a 200 head, `h2c` leaves them), the head cap (`max_head`), the CONNECT
//! target and credentials and a write schedule (`writes`: each entry caps one
//! write, 0 is a `Pending` poll, and writes after the list take everything).
//! Its input is the reply, and `chunks` the arrival schedule: an entry n > 0
//! delivers the next n bytes as one piece, 0 is a `Pending` peek, and once
//! the list runs out the last positive entry repeats. A peek returns the
//! front piece clipped to the window `read_head` asks for, and the bytes a
//! consume leaves stay in front, as TCP's do.
use std::cell::RefCell;
use std::collections::VecDeque;
use std::future::poll_fn;
use std::io;
use std::pin::Pin;
use std::task::{Context, Poll};
use std::time::Duration;

use tokio::io::AsyncWrite;

use super::{Limits, Peek, tunnel};
use crate::fuzz::{self, Case, Json, Property, Rng, Target, Trace, obj};

pub const TARGET: Target = Target {
    name: "connect_head",
    properties: &["connect_head.hyper"],
    elsewhere: &["connect_head.net_http", "connect_head.async"],
};

/// The window every reader peeks with, less when the room left under the
/// cap is smaller.
const WINDOW: usize = 16_384;
/// lib/connectrpc/hyper/transport.rb's MAX_TUNNEL_HEAD, which Ruby passes.
const MAX_HEAD: usize = 10 * 1024 * 1024;
/// Basic base64 of `user:pass`, as the Ruby side builds it.
const AUTHORIZATION: &str = "Basic dXNlcjpwYXNz";

/// The head language the three readers share (docs/plans/fuzzing.md D2):
/// the head ends at the first `\r?\n\r?\n`; a line ends at `\r?\n`; the
/// status line is `HTTP/1.0` or `HTTP/1.1`, a space, three digits, then
/// nothing or a space and a reason without CR or LF; a field line starts
/// with a token and a colon. hyper also drops a bare CR left at the end of
/// the head's last line (D3 item 9), which the Ruby readers reject.
mod model {
    use super::WINDOW;

    /// The first terminator, as `(start, end)`.
    pub fn terminator(bytes: &[u8]) -> Option<(usize, usize)> {
        for (at, _) in bytes.iter().enumerate().filter(|&(_, &byte)| byte == b'\n') {
            let start = if at > 0 && bytes[at - 1] == b'\r' {
                at - 1
            } else {
                at
            };
            match (bytes.get(at + 1), bytes.get(at + 2)) {
                (Some(b'\r'), Some(b'\n')) => return Some((start, at + 3)),
                (Some(b'\n'), _) => return Some((start, at + 2)),
                _ => {}
            }
        }
        None
    }

    fn token(byte: u8) -> bool {
        byte.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&byte)
    }

    fn status(line: &[u8]) -> Option<&[u8]> {
        let rest = line
            .strip_prefix(b"HTTP/1.0 ")
            .or_else(|| line.strip_prefix(b"HTTP/1.1 "))?;
        let code = rest.get(..3)?;
        let reason = &rest[3..];
        let valid = code.iter().all(u8::is_ascii_digit)
            && (reason.is_empty()
                || (reason[0] == b' ' && !reason.iter().any(|&b| b == b'\r' || b == b'\n')));
        valid.then_some(code)
    }

    fn field(line: &[u8]) -> bool {
        let name = line.iter().take_while(|&&byte| token(byte)).count();
        name > 0 && line.get(name) == Some(&b':')
    }

    /// The head's status class before surplus: ok, auth, refused or failed.
    pub fn classify(head: &[u8]) -> &'static str {
        let lines: Vec<&[u8]> = head
            .split(|&byte| byte == b'\n')
            .map(|line| line.strip_suffix(b"\r").unwrap_or(line))
            .collect();
        let code = status(lines[0]);
        match code {
            Some(code) if lines[1..].iter().all(|line| field(line)) => match code {
                b"200" => "ok",
                b"407" => "auth",
                _ => "refused",
            },
            _ => "failed",
        }
    }

    /// The reads `read_head` makes: each returns the front arrival piece
    /// clipped to the window (16 KiB or the room left under the cap). Returns
    /// each read's end offset.
    pub fn reads(pieces: &[usize], max_head: usize) -> Vec<usize> {
        let mut ends = Vec::new();
        let mut offset = 0;
        for &piece in pieces {
            let mut left = piece;
            while left > 0 {
                let room = max_head.saturating_sub(offset);
                if room == 0 {
                    return ends;
                }
                let size = left.min(WINDOW).min(room);
                offset += size;
                left -= size;
                ends.push(offset);
            }
        }
        ends
    }

    /// The result and the bytes consumed. The read that returns the
    /// terminator's last byte decides: the status class, then in strict mode
    /// a 200 fails when that read returned bytes past the end. Exactly the
    /// head and its terminator are consumed. Without a terminator in the
    /// first `max_head` bytes the reply fails after everything read.
    pub fn outcome(
        input: &[u8],
        pieces: &[usize],
        max_head: usize,
        strict: bool,
    ) -> (&'static str, usize) {
        let ending = terminator(&input[..input.len().min(max_head)]);
        let mut consumed = 0;
        for end in reads(pieces, max_head) {
            consumed = end;
            if let Some((start, stop)) = ending.filter(|&(_, stop)| end >= stop) {
                let result = match classify(&input[..start]) {
                    "ok" if strict && end > stop => "failed",
                    result => result,
                };
                return (result, stop);
            }
        }
        ("failed", consumed)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Event {
    Wait,
    Piece(usize),
}

/// The arrival schedule as events, as `Fuzz::ConnectHead::Arrival` builds it.
fn events(size: usize, chunks: &[Json]) -> Vec<Event> {
    let entries: Vec<usize> = chunks
        .iter()
        .map(|entry| {
            entry
                .as_i64()
                .and_then(|n| usize::try_from(n).ok())
                .unwrap_or(0)
        })
        .collect();
    let mut left = size;
    let mut events = Vec::new();
    for &entry in &entries {
        if entry == 0 {
            events.push(Event::Wait);
        } else if left > 0 {
            let piece = entry.min(left);
            events.push(Event::Piece(piece));
            left -= piece;
        }
    }
    let repeat = entries
        .iter()
        .rev()
        .copied()
        .find(|&n| n > 0)
        .unwrap_or(left);
    while left > 0 {
        let piece = repeat.min(left);
        events.push(Event::Piece(piece));
        left -= piece;
    }
    events
}

fn pieces(size: usize, chunks: &[Json]) -> Vec<usize> {
    events(size, chunks)
        .into_iter()
        .filter_map(|event| match event {
            Event::Piece(size) => Some(size),
            Event::Wait => None,
        })
        .collect()
}

struct Setup {
    strict: bool,
    max_head: usize,
    host: String,
    port: u16,
    auth: bool,
    writes: Vec<usize>,
}

impl Setup {
    fn read(case: &Case) -> Option<Self> {
        let config = &case.config;
        let int = |key: &str| config.get(key).and_then(Json::as_i64);
        Some(Self {
            strict: config.get("mode")?.as_str()? == "strict",
            max_head: usize::try_from(int("max_head")?).ok()?,
            host: config.get("host")?.as_str()?.to_owned(),
            port: u16::try_from(int("port")?).ok()?,
            auth: config.get("auth").and_then(Json::as_bool).unwrap_or(false),
            writes: config
                .get("writes")
                .and_then(Json::as_arr)
                .unwrap_or(&[])
                .iter()
                .filter_map(|entry| entry.as_i64().and_then(|n| usize::try_from(n).ok()))
                .collect(),
        })
    }

    fn authority(&self) -> String {
        if self.host.contains(':') {
            format!("[{}]:{}", self.host, self.port)
        } else {
            format!("{}:{}", self.host, self.port)
        }
    }

    /// The CONNECT request `tunnel` must write.
    fn request(&self) -> Vec<u8> {
        let authority = self.authority();
        let mut request = format!("CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n");
        if self.auth {
            request.push_str(&format!("Proxy-Authorization: {AUTHORIZATION}\r\n"));
        }
        request.push_str("\r\n");
        request.into_bytes()
    }
}

fn step(result: &str, consumed: usize, request: bool, progress: Option<String>) -> Trace {
    vec![obj([
        ("result", result.into()),
        ("consumed", consumed.into()),
        ("request", request.into()),
        ("progress", progress.into()),
    ])]
}

fn connect_model(case: &Case) -> Option<Trace> {
    let setup = Setup::read(case)?;
    let pieces = pieces(case.input.len(), &case.chunks);
    let (result, consumed) = model::outcome(&case.input, &pieces, setup.max_head, setup.strict);
    Some(step(result, consumed, true, None))
}

// ---------------------------------------------------------------------------
// The scripted proxy socket.

/// Counts for the D4 progress budget: peeks and consumes beyond the bytes
/// plus slack, a second end of input, a peek above 16 KiB or a zero-length
/// peek or write record a violation and fail the call with an I/O error.
struct Script {
    input: Vec<u8>,
    events: VecDeque<Event>,
    front: Option<usize>,
    consumed: usize,
    peeks: usize,
    consumes: usize,
    eofs: usize,
    violation: Option<String>,
}

impl Script {
    const SLACK: usize = 4;

    fn violate(&mut self, message: String) -> io::Error {
        self.violation.get_or_insert(message);
        io::Error::other("progress budget")
    }

    /// Takes the next event once the front piece is gone: Ok(None) is end
    /// of input, Err(()) a scheduled wait.
    fn front(&mut self) -> Result<Option<usize>, ()> {
        if self.front.is_none() {
            match self.events.pop_front() {
                Some(Event::Wait) => return Err(()),
                Some(Event::Piece(size)) => self.front = Some(size),
                None => {}
            }
        }
        Ok(self.front)
    }

    fn poll_peek(&mut self, cx: &mut Context<'_>, buffer: &mut [u8]) -> Poll<io::Result<usize>> {
        if buffer.len() > WINDOW || buffer.is_empty() {
            return Poll::Ready(Err(
                self.violate(format!("a peek asked for {} bytes", buffer.len()))
            ));
        }
        match self.front() {
            Err(()) => {
                cx.waker().wake_by_ref();
                Poll::Pending
            }
            Ok(None) => {
                self.eofs += 1;
                if self.eofs > 1 {
                    return Poll::Ready(Err(
                        self.violate(format!("{} end-of-input peeks", self.eofs))
                    ));
                }
                Poll::Ready(Ok(0))
            }
            Ok(Some(front)) => {
                self.peeks += 1;
                if self.peeks > self.input.len() + Self::SLACK {
                    let message = format!("{} peeks for {} bytes", self.peeks, self.input.len());
                    return Poll::Ready(Err(self.violate(message)));
                }
                let size = front.min(buffer.len());
                buffer[..size].copy_from_slice(&self.input[self.consumed..self.consumed + size]);
                Poll::Ready(Ok(size))
            }
        }
    }

    /// TCP's read_exact over bytes already peeked: it takes from the front
    /// piece only, since a consume must never wait for bytes the peek did not
    /// see.
    fn consume(&mut self, buffer: &mut [u8]) -> io::Result<()> {
        self.consumes += 1;
        if self.consumes > self.input.len() + Self::SLACK {
            let message = format!("{} consumes for {} bytes", self.consumes, self.input.len());
            return Err(self.violate(message));
        }
        let front = self.front.unwrap_or(0);
        if buffer.len() > front {
            return Err(self.violate(format!(
                "a consume of {} bytes beyond the {front} peeked",
                buffer.len()
            )));
        }
        buffer.copy_from_slice(&self.input[self.consumed..self.consumed + buffer.len()]);
        self.consumed += buffer.len();
        self.front = Some(front - buffer.len()).filter(|&left| left > 0);
        Ok(())
    }
}

struct Scripted {
    script: RefCell<Script>,
    writes: VecDeque<usize>,
    written: Vec<u8>,
}

impl Peek for Scripted {
    async fn peek(&self, buffer: &mut [u8]) -> io::Result<usize> {
        poll_fn(|cx| self.script.borrow_mut().poll_peek(cx, buffer)).await
    }

    async fn consume(&mut self, buffer: &mut [u8]) -> io::Result<()> {
        self.script.borrow_mut().consume(buffer)
    }
}

impl AsyncWrite for Scripted {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        let this = self.get_mut();
        match this.writes.pop_front() {
            Some(0) => {
                cx.waker().wake_by_ref();
                Poll::Pending
            }
            cap => {
                let size = buf.len().min(cap.unwrap_or(usize::MAX));
                if size == 0 {
                    let error = this.script.borrow_mut().violate("an empty write".into());
                    return Poll::Ready(Err(error));
                }
                this.written.extend_from_slice(&buf[..size]);
                Poll::Ready(Ok(size))
            }
        }
    }

    fn poll_flush(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }

    fn poll_shutdown(self: Pin<&mut Self>, _cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Ok(()))
    }
}

/// Runs `tunnel` to its decision on a current-thread runtime with time, as
/// the CONNECT exchange's cap needs one.
fn connect_run(case: &Case, _expected: &Trace) -> Trace {
    let setup = Setup::read(case).expect("the model decided this case");
    let mut socket = Scripted {
        script: RefCell::new(Script {
            input: case.input.clone(),
            events: events(case.input.len(), &case.chunks).into(),
            front: None,
            consumed: 0,
            peeks: 0,
            consumes: 0,
            eofs: 0,
            violation: None,
        }),
        writes: setup.writes.iter().copied().collect(),
        written: Vec::new(),
    };
    let authorization = setup
        .auth
        .then(|| http::HeaderValue::from_static(AUTHORIZATION));
    let limits = Limits {
        timeout: Duration::from_secs(60),
        max_head: setup.max_head,
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .expect("a current-thread runtime");
    let decision = runtime.block_on(tunnel(
        &mut socket,
        &setup.authority(),
        authorization.as_ref(),
        limits,
        setup.strict,
    ));
    // A failure counts only with its kind's fixed detail: Ruby keeps the
    // detail as the message of the error's native cause, so proxy bytes must
    // never reach it.
    let result = match decision {
        Ok(()) => "ok".to_owned(),
        Err(failure) => match (failure.kind, failure.detail.as_str()) {
            ("proxy_failed", "proxy tunnel failed") => "failed".to_owned(),
            ("proxy_auth", "proxy authentication failed") => "auth".to_owned(),
            ("proxy_refused", "proxy tunnel refused") => "refused".to_owned(),
            ("proxy_timeout", "proxy tunnel timed out") => "timeout".to_owned(),
            (kind, detail) => format!("unknown:{kind}:{}", detail.escape_debug()),
        },
    };
    let script = socket.script.into_inner();
    step(
        &result,
        script.consumed,
        socket.written == setup.request(),
        script.violation,
    )
}

fn connect_outcome(trace: &Trace) -> Json {
    let step = trace.first().cloned().unwrap_or(Json::Null);
    obj([
        ("result", step.get("result").cloned().unwrap_or(Json::Null)),
        (
            "consumed",
            step.get("consumed").cloned().unwrap_or(Json::Null),
        ),
    ])
}

fn connect_class(outcome: &Json) -> String {
    outcome
        .get("result")
        .and_then(Json::as_str)
        .unwrap_or("other")
        .to_owned()
}

fn connect_targeted(outcome: &Json) -> bool {
    outcome.get("result").and_then(Json::as_str) == Some("ok")
}

// ---------------------------------------------------------------------------
// Generators, after `Fuzz::ConnectHead::Generate`.

const SUCCESS: &[&[u8]] = &[
    b"HTTP/1.1 200",
    b"HTTP/1.1 200 OK",
    b"HTTP/1.0 200 Connection established",
    b"HTTP/1.1 200 ",
    b"HTTP/1.1 200 \t\x01\x7f\xff reason",
];
const OTHER: &[&[u8]] = &[
    b"HTTP/1.1 407 Proxy Authentication Required",
    b"HTTP/1.1 403 Forbidden",
    b"HTTP/1.1 502",
    b"HTTP/1.1 100 Continue",
    b"HTTP/1.0 204",
    b"HTTP/1.1 000",
    b"HTTP/1.1 999 x",
    b"HTTP/1.0 407",
];
const INVALID: &[&[u8]] = &[
    b"HTTP/1.2 200 OK",
    b"HTTP/2 200",
    b"http/1.1 200",
    b"HTTP/1.1  200",
    b"HTTP/1.1 20",
    b"HTTP/1.1 2000",
    b"HTTP/1.1 200x",
    b"HTTP/1.1\t200",
    b"",
    b" HTTP/1.1 200",
    b"HTTP/1.1 2O0",
    b"HTTP/1.1 200 a\rb",
    b"HTTP/1.1",
    b"HTTP/1.1 ",
];
const FIELDS: &[&[u8]] = &[
    b"Proxy-Agent: p",
    b"X-a:b",
    b"Content-Length: 0",
    b"!#$%&'*+-.^_`|~0123456789Az: v",
    b"X: \x00\xff\x7f",
    b"Via:",
    b"X:  a \r b",
];
const BAD_FIELDS: &[&[u8]] = &[
    b"no colon",
    b": empty name",
    b"X y: v",
    b" folded",
    b"\tfolded",
    b"X(y): v",
    b"\xC3\xA9: v",
    b"\r",
];
const SETTINGS: &[u8] = b"\x00\x00\x06\x04\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x64";

fn ending(rng: &mut Rng) -> &'static [u8] {
    rng.weighted(&[(&b"\r\n"[..], 6), (&b"\n"[..], 4), (&b"\r\r\n"[..], 1)])
}

/// A status line and fields, each with its own line ending, then the blank
/// line; sometimes padded to end near the 16 KiB window, mutated or cut.
fn head(rng: &mut Rng) -> Vec<u8> {
    let table = rng.weighted(&[(SUCCESS, 11), (OTHER, 5), (INVALID, 4)]);
    let mut head = rng.pick(table).to_vec();
    head.extend_from_slice(ending(rng));
    for _ in 0..rng.range(0, 3) {
        let table = if rng.chance(0.92) { FIELDS } else { BAD_FIELDS };
        head.extend_from_slice(rng.pick(table));
        head.extend_from_slice(ending(rng));
    }
    if rng.chance(0.12) {
        let size = (WINDOW + rng.range(0, 8)).saturating_sub(head.len() + 15);
        head.extend_from_slice(b"X-Pad: ");
        head.extend(std::iter::repeat_n(b'p', size));
        head.extend_from_slice(b"\r\n");
    }
    head.extend_from_slice(rng.pick(&[&b"\r\n"[..], &b"\n"[..]]));
    if rng.chance(0.1) {
        head = fuzz::mutate(rng, &head);
    }
    if rng.chance(0.06) {
        let size = rng.below(head.len());
        head.truncate(size);
    }
    head
}

fn surplus(rng: &mut Rng) -> Vec<u8> {
    match rng.weighted(&[(0, 8), (1, 2), (2, 2), (3, 1), (4, 1)]) {
        0 => Vec::new(),
        1 => SETTINGS.to_vec(),
        2 => {
            let size = rng.range(1, 40);
            rng.bytes(size)
        }
        3 => b"HTTP/1.1 200 OK\r\n\r\n".to_vec(),
        _ => {
            let size = rng.range(1, WINDOW + 64);
            rng.bytes(size)
        }
    }
}

/// Mostly the real cap; otherwise one at or near the head's end.
fn max_head(rng: &mut Rng, size: usize) -> usize {
    if rng.chance(0.75) {
        return MAX_HEAD;
    }
    let size = size.max(1);
    let near = rng.range(1, size);
    rng.pick(&[
        1,
        2,
        4,
        16,
        near,
        size - 1,
        size,
        size + 1,
        WINDOW,
        WINDOW + 1,
    ])
    .max(1)
}

/// Whole, one byte at a time, split 0 to 4 bytes before the head's end,
/// small or large pieces, with waits between some of them.
fn arrival(rng: &mut Rng, input: &[u8]) -> Vec<Json> {
    let stop = model::terminator(input).map(|(_, stop)| stop);
    let ones = if input.len() <= 2048 { 2 } else { 0 };
    let around = if stop.is_some() { 4 } else { 0 };
    let list: Vec<usize> = match rng.weighted(&[(0, 2), (1, ones), (2, around), (3, 3), (4, 2)]) {
        0 => Vec::new(),
        1 => vec![1],
        2 => {
            let first = stop.unwrap_or(1).saturating_sub(rng.range(0, 4)).max(1);
            let rest = if rng.chance(0.5) {
                rng.range(1, 4)
            } else {
                WINDOW + 64
            };
            vec![first, rest]
        }
        3 => (0..rng.range(1, 24)).map(|_| rng.range(1, 9)).collect(),
        _ => (0..rng.range(1, 4))
            .map(|_| {
                let any = rng.range(1, 40_000);
                rng.pick(&[WINDOW - 1, WINDOW, WINDOW + 1, any])
            })
            .collect(),
    };
    let mut out = Vec::new();
    for entry in list {
        if rng.chance(0.1) {
            out.push(Json::from(0usize));
        }
        out.push(entry.into());
    }
    out
}

fn writes(rng: &mut Rng) -> Vec<Json> {
    if rng.chance(0.6) {
        return Vec::new();
    }
    (0..rng.range(1, 6))
        .map(|_| {
            let small = rng.range(1, 20);
            let large = rng.range(1, 200);
            Json::from(rng.pick(&[0, 1, small, large]))
        })
        .collect()
}

fn generate_connect(rng: &mut Rng) -> Option<Case> {
    let mut input = head(rng);
    input.extend(surplus(rng));
    let size = model::terminator(&input).map_or(input.len(), |(_, stop)| stop);
    let config = obj([
        ("mode", rng.pick(&["strict", "strict", "h2c"]).into()),
        (
            "host",
            rng.pick(&["proxy.test", "127.0.0.1", "::1", "origin.example"])
                .into(),
        ),
        ("port", rng.pick(&[443usize, 8443, 50_051]).into()),
        ("auth", rng.chance(0.3).into()),
        ("writes", Json::Arr(writes(rng))),
        ("max_head", max_head(rng, size).into()),
    ]);
    let chunks = arrival(rng, &input);
    Some(Case {
        config,
        input,
        chunks,
    })
}

static CONNECT: Property = Property {
    name: "connect_head.hyper",
    target: "connect_head",
    file: file!(),
    cases: 1500,
    generate: generate_connect,
    model: connect_model,
    run: connect_run,
    outcome: connect_outcome,
    class: connect_class,
    coverage: Some((0.15, connect_targeted)),
    split_head: 0,
    subject: "tunnel",
    sources: &["src/conn.rs"],
    predicates: &[],
};

#[test]
fn fuzz_connect_head_hyper() {
    fuzz::run(&CONNECT);
}
