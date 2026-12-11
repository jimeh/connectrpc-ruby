//! Seeded property tests for the extension's peer-byte readers; see
//! docs/plans/fuzzing.md (D4, D6 and D7) and docs/development.md. It mirrors
//! `spec/support/fuzz.rb`: each property compares the code under test with an
//! independent model over corpus and generated cases. A case is a JSON
//! configuration, input bytes and a split list. The runner executes each case
//! on a spawned thread under a per-case deadline, shrinks a failing case with
//! ddmin, writes corpus-format failure files and prints replay commands.
//!
//! A case that misses its deadline ends the process (D4): libtest catches a
//! panicking test and runs the next one beside the stuck thread, so the
//! harness writes the failure file, the finish record and a line on stderr,
//! then exits instead of panicking.
use std::cell::{Cell, RefCell};
use std::collections::BTreeMap;
use std::fmt::{self, Write as _};
use std::fs::{self, OpenOptions};
use std::io::{self, Write as _};
use std::panic::{self, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Once, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

pub const DEFAULT_SEED: u64 = 20_261_210;
pub const CASE_DEADLINE: Duration = Duration::from_secs(5);
pub const SHRINK_CAP: Duration = Duration::from_secs(30);
/// The task the printed replay commands run.
const REPLAY_TASK: &str = "hyper:fuzz";

/// Every target's declared properties, so corpus and replay rows and
/// `CONNECTRPC_FUZZ_ONLY` names that match none fail instead of being skipped.
const TARGETS: &[&Target] = &[
    &crate::wire::fuzz::TARGET,
    &crate::conn::proxy::fuzz::TARGET,
];

pub struct Target {
    pub name: &'static str,
    pub properties: &'static [&'static str],
    /// Properties that other packages' specs declare over this target's
    /// corpus file, such as connect_head.jsonl, which core NetHTTP and the
    /// Async reader also read: their rows are known here without running here.
    pub elsewhere: &'static [&'static str],
}

/// The steps a case observed or the model expects, one JSON object each.
pub type Trace = Vec<Json>;
/// A named input class a `pending` corpus marker may cover (D4).
pub type Predicate = (&'static str, fn(&Case) -> bool);
/// A coverage floor and the test for the outcome class it targets.
pub type Coverage = (f64, fn(&Json) -> bool);

/// `generate` returns a case or None (discarded); `model` the expected trace
/// or None (undecidable, discarded); `run` the observed trace, and may stop
/// after the first step that differs from the expected one. `outcome`
/// projects a trace onto the value corpus rows pin, and `class` names that
/// outcome's class for the histogram. `coverage` is the share of generated
/// cases whose expected outcome must reach the class the property targets.
/// A panic located in one of `sources` is the subject's crash; any other is
/// the harness's.
pub struct Property {
    pub name: &'static str,
    pub target: &'static str,
    pub file: &'static str,
    pub cases: u64,
    pub generate: fn(&mut Rng) -> Option<Case>,
    pub model: fn(&Case) -> Option<Trace>,
    pub run: fn(&Case, &Trace) -> Trace,
    pub outcome: fn(&Trace) -> Json,
    pub class: fn(&Json) -> String,
    pub coverage: Option<Coverage>,
    /// Leading items an array split keeps while ddmin reduces the rest.
    pub split_head: usize,
    pub subject: &'static str,
    pub sources: &'static [&'static str],
    pub predicates: &'static [Predicate],
}

// ---------------------------------------------------------------------------
// JSON: the corpus format (D7) without a JSON crate.

/// `Int` is i128 so that every u64 seed and case index round-trips.
#[derive(Clone, Debug)]
pub enum Json {
    Null,
    Bool(bool),
    Int(i128),
    Float(f64),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

/// Objects compare by key, whatever their order, as Ruby's hashes do.
impl PartialEq for Json {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Json::Null, Json::Null) => true,
            (Json::Bool(a), Json::Bool(b)) => a == b,
            (Json::Int(a), Json::Int(b)) => a == b,
            (Json::Float(a), Json::Float(b)) => a == b,
            (Json::Str(a), Json::Str(b)) => a == b,
            (Json::Arr(a), Json::Arr(b)) => a == b,
            (Json::Obj(a), Json::Obj(_)) => {
                let Json::Obj(b) = other else { return false };
                a.len() == b.len() && a.iter().all(|(key, value)| other.get(key) == Some(value))
            }
            _ => false,
        }
    }
}

pub fn obj<const N: usize>(fields: [(&str, Json); N]) -> Json {
    Json::Obj(
        fields
            .into_iter()
            .map(|(key, value)| (key.to_owned(), value))
            .collect(),
    )
}

impl From<bool> for Json {
    fn from(value: bool) -> Self {
        Json::Bool(value)
    }
}

impl From<u32> for Json {
    fn from(value: u32) -> Self {
        Json::Int(i128::from(value))
    }
}

impl From<u64> for Json {
    fn from(value: u64) -> Self {
        Json::Int(i128::from(value))
    }
}

impl From<usize> for Json {
    fn from(value: usize) -> Self {
        Json::Int(i128::try_from(value).unwrap_or(i128::MAX))
    }
}

impl From<i64> for Json {
    fn from(value: i64) -> Self {
        Json::Int(i128::from(value))
    }
}

impl From<&str> for Json {
    fn from(value: &str) -> Self {
        Json::Str(value.to_owned())
    }
}

impl From<String> for Json {
    fn from(value: String) -> Self {
        Json::Str(value)
    }
}

impl<T: Into<Json>> From<Option<T>> for Json {
    fn from(value: Option<T>) -> Self {
        value.map_or(Json::Null, Into::into)
    }
}

impl<T: Into<Json>> From<Vec<T>> for Json {
    fn from(value: Vec<T>) -> Self {
        Json::Arr(value.into_iter().map(Into::into).collect())
    }
}

impl Json {
    pub fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(fields) => fields
                .iter()
                .find(|(name, _)| name == key)
                .map(|(_, value)| value),
            _ => None,
        }
    }

    pub fn as_i64(&self) -> Option<i64> {
        match self {
            Json::Int(value) => i64::try_from(*value).ok(),
            _ => None,
        }
    }

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            Json::Bool(value) => Some(*value),
            _ => None,
        }
    }

    pub fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(value) => Some(value),
            _ => None,
        }
    }

    pub fn as_arr(&self) -> Option<&[Json]> {
        match self {
            Json::Arr(items) => Some(items),
            _ => None,
        }
    }

    pub fn parse(text: &str) -> Result<Json, String> {
        let mut parser = Parser {
            bytes: text.as_bytes(),
            at: 0,
        };
        let value = parser.value(0)?;
        parser.space();
        if parser.at != parser.bytes.len() {
            return Err(parser.error("trailing characters"));
        }
        Ok(value)
    }
}

/// Compact output, as Ruby's `JSON.generate` writes it.
impl fmt::Display for Json {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Json::Null => out.write_str("null"),
            Json::Bool(value) => write!(out, "{value}"),
            Json::Int(value) => write!(out, "{value}"),
            Json::Float(value) => write!(out, "{value:?}"),
            Json::Str(value) => write_string(out, value),
            Json::Arr(items) => {
                out.write_char('[')?;
                for (index, item) in items.iter().enumerate() {
                    if index > 0 {
                        out.write_char(',')?;
                    }
                    write!(out, "{item}")?;
                }
                out.write_char(']')
            }
            Json::Obj(fields) => {
                out.write_char('{')?;
                for (index, (key, value)) in fields.iter().enumerate() {
                    if index > 0 {
                        out.write_char(',')?;
                    }
                    write_string(out, key)?;
                    write!(out, ":{value}")?;
                }
                out.write_char('}')
            }
        }
    }
}

fn write_string(out: &mut fmt::Formatter<'_>, text: &str) -> fmt::Result {
    out.write_char('"')?;
    for character in text.chars() {
        match character {
            '"' => out.write_str("\\\"")?,
            '\\' => out.write_str("\\\\")?,
            '\n' => out.write_str("\\n")?,
            '\r' => out.write_str("\\r")?,
            '\t' => out.write_str("\\t")?,
            control if u32::from(control) < 0x20 => write!(out, "\\u{:04x}", u32::from(control))?,
            other => out.write_char(other)?,
        }
    }
    out.write_char('"')
}

struct Parser<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl Parser<'_> {
    fn error(&self, what: &str) -> String {
        format!("{what} at byte {}", self.at)
    }

    fn space(&mut self) {
        while matches!(self.bytes.get(self.at), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.at += 1;
        }
    }

    fn eat(&mut self, byte: u8) -> bool {
        let found = self.bytes.get(self.at) == Some(&byte);
        if found {
            self.at += 1;
        }
        found
    }

    fn value(&mut self, depth: usize) -> Result<Json, String> {
        if depth > 64 {
            return Err(self.error("nesting deeper than 64"));
        }
        self.space();
        match self.bytes.get(self.at) {
            Some(b'{') => {
                self.at += 1;
                let mut fields = Vec::new();
                self.space();
                if self.eat(b'}') {
                    return Ok(Json::Obj(fields));
                }
                loop {
                    self.space();
                    let key = self.string()?;
                    self.space();
                    if !self.eat(b':') {
                        return Err(self.error("expected ':'"));
                    }
                    fields.push((key, self.value(depth + 1)?));
                    self.space();
                    if self.eat(b',') {
                        continue;
                    }
                    if self.eat(b'}') {
                        return Ok(Json::Obj(fields));
                    }
                    return Err(self.error("expected ',' or '}'"));
                }
            }
            Some(b'[') => {
                self.at += 1;
                let mut items = Vec::new();
                self.space();
                if self.eat(b']') {
                    return Ok(Json::Arr(items));
                }
                loop {
                    items.push(self.value(depth + 1)?);
                    self.space();
                    if self.eat(b',') {
                        continue;
                    }
                    if self.eat(b']') {
                        return Ok(Json::Arr(items));
                    }
                    return Err(self.error("expected ',' or ']'"));
                }
            }
            Some(b'"') => self.string().map(Json::Str),
            Some(b't') => self.literal("true", Json::Bool(true)),
            Some(b'f') => self.literal("false", Json::Bool(false)),
            Some(b'n') => self.literal("null", Json::Null),
            Some(b'-' | b'0'..=b'9') => self.number(),
            _ => Err(self.error("expected a value")),
        }
    }

    fn literal(&mut self, word: &str, value: Json) -> Result<Json, String> {
        if !self.bytes[self.at..].starts_with(word.as_bytes()) {
            return Err(self.error("invalid literal"));
        }
        self.at += word.len();
        Ok(value)
    }

    fn number(&mut self) -> Result<Json, String> {
        let start = self.at;
        while matches!(
            self.bytes.get(self.at),
            Some(b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9')
        ) {
            self.at += 1;
        }
        let text = std::str::from_utf8(&self.bytes[start..self.at]).unwrap_or("");
        if let Ok(value) = text.parse::<i128>() {
            return Ok(Json::Int(value));
        }
        text.parse::<f64>()
            .ok()
            .filter(|value| value.is_finite())
            .map(Json::Float)
            .ok_or_else(|| self.error("invalid number"))
    }

    fn string(&mut self) -> Result<String, String> {
        if !self.eat(b'"') {
            return Err(self.error("expected a string"));
        }
        let mut out = Vec::new();
        loop {
            let Some(&byte) = self.bytes.get(self.at) else {
                return Err(self.error("unterminated string"));
            };
            self.at += 1;
            match byte {
                b'"' => break,
                b'\\' => {
                    let Some(&escape) = self.bytes.get(self.at) else {
                        return Err(self.error("unterminated escape"));
                    };
                    self.at += 1;
                    let simple = match escape {
                        b'"' => b'"',
                        b'\\' => b'\\',
                        b'/' => b'/',
                        b'b' => 0x08,
                        b'f' => 0x0c,
                        b'n' => b'\n',
                        b'r' => b'\r',
                        b't' => b'\t',
                        b'u' => {
                            let character = self.unicode()?;
                            let mut buffer = [0; 4];
                            out.extend_from_slice(character.encode_utf8(&mut buffer).as_bytes());
                            continue;
                        }
                        _ => return Err(self.error("invalid escape")),
                    };
                    out.push(simple);
                }
                0..=0x1f => return Err(self.error("control character in a string")),
                _ => out.push(byte),
            }
        }
        String::from_utf8(out).map_err(|_| self.error("invalid UTF-8 in a string"))
    }

    fn unicode(&mut self) -> Result<char, String> {
        let mut code = self.hex4()?;
        if (0xd800..0xdc00).contains(&code) {
            if !self.bytes[self.at..].starts_with(b"\\u") {
                return Err(self.error("unpaired surrogate"));
            }
            self.at += 2;
            let low = self.hex4()?;
            if !(0xdc00..0xe000).contains(&low) {
                return Err(self.error("unpaired surrogate"));
            }
            code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        }
        char::from_u32(code).ok_or_else(|| self.error("invalid \\u escape"))
    }

    fn hex4(&mut self) -> Result<u32, String> {
        let digits = self
            .bytes
            .get(self.at..self.at + 4)
            .filter(|digits| digits.iter().all(u8::is_ascii_hexdigit))
            .ok_or_else(|| self.error("invalid \\u escape"))?;
        let code = u32::from_str_radix(std::str::from_utf8(digits).unwrap_or(""), 16)
            .map_err(|_| self.error("invalid \\u escape"))?;
        self.at += 4;
        Ok(code)
    }
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut text, byte| {
        let _ = write!(text, "{byte:02x}");
        text
    })
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    if text.len() % 2 != 0 {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|at| u8::from_str_radix(text.get(at..at + 2)?, 16).ok())
        .collect()
}

fn hex_preview(bytes: &[u8]) -> String {
    let text = hex(bytes);
    if text.len() > 160 {
        format!("{}... ({} bytes)", &text[..160], bytes.len())
    } else {
        text
    }
}

// ---------------------------------------------------------------------------
// Seeds and generators.

/// FNV-1a over the text, then SplitMix64's finalizer.
pub fn mix(text: &str) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    hash = (hash ^ (hash >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    hash = (hash ^ (hash >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    hash ^ (hash >> 31)
}

/// Derived from the run seed and the property name alone, so adding a
/// property leaves every other property's cases unchanged.
fn property_seed(seed: u64, name: &str) -> u64 {
    mix(&format!("{seed}/{name}"))
}

fn case_seed(seed: u64, name: &str, index: u64) -> u64 {
    mix(&format!("{}/{index}", property_seed(seed, name)))
}

/// xorshift64*.
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Self(if seed == 0 {
            0x9e37_79b9_7f4a_7c15
        } else {
            seed
        })
    }

    pub fn next_u64(&mut self) -> u64 {
        let mut state = self.0;
        state ^= state >> 12;
        state ^= state << 25;
        state ^= state >> 27;
        self.0 = state;
        state.wrapping_mul(0x2545_f491_4f6c_dd1d)
    }

    pub fn below(&mut self, bound: usize) -> usize {
        if bound == 0 {
            return 0;
        }
        (self.next_u64() % bound as u64) as usize
    }

    /// A value in low..=high.
    pub fn range(&mut self, low: usize, high: usize) -> usize {
        low + self.below(high - low + 1)
    }

    pub fn chance(&mut self, probability: f64) -> bool {
        ((self.next_u64() >> 11) as f64) / ((1u64 << 53) as f64) < probability
    }

    pub fn pick<T: Copy>(&mut self, items: &[T]) -> T {
        items[self.below(items.len())]
    }

    pub fn weighted<T: Copy>(&mut self, table: &[(T, usize)]) -> T {
        let mut point = self.below(table.iter().map(|(_, weight)| weight).sum());
        for &(value, weight) in table {
            if point < weight {
                return value;
            }
            point -= weight;
        }
        table[table.len() - 1].0
    }

    pub fn bytes(&mut self, size: usize) -> Vec<u8> {
        (0..size).map(|_| self.next_u64() as u8).collect()
    }
}

/// One random structural mutation: flip, truncate, insert, duplicate or
/// splice, as `Fuzz::Gen.mutate` does.
pub fn mutate(rng: &mut Rng, bytes: &[u8]) -> Vec<u8> {
    if bytes.is_empty() {
        let size = rng.range(1, 6);
        return rng.bytes(size);
    }
    let at = rng.below(bytes.len());
    let mut out = bytes[..at].to_vec();
    match rng.below(5) {
        0 => {
            out.push(bytes[at] ^ (1 << rng.below(8)));
            out.extend_from_slice(&bytes[at + 1..]);
        }
        1 => {}
        2 => {
            let size = rng.range(1, 4);
            out.extend(rng.bytes(size));
            out.extend_from_slice(&bytes[at..]);
        }
        3 => {
            let end = (at + rng.range(1, 8)).min(bytes.len());
            out.extend_from_slice(&bytes[at..end]);
            out.extend_from_slice(&bytes[at..]);
        }
        _ => {
            let from = rng.below(bytes.len());
            out.extend_from_slice(&bytes[from..]);
        }
    }
    out
}

// ---------------------------------------------------------------------------
// Cases and the run's environment.

#[derive(Clone, Debug, PartialEq)]
pub struct Case {
    pub config: Json,
    pub input: Vec<u8>,
    pub chunks: Vec<Json>,
}

impl Case {
    fn entry(&self) -> Vec<(String, Json)> {
        vec![
            ("config".into(), self.config.clone()),
            ("input".into(), hex(&self.input).into()),
            ("chunks".into(), Json::Arr(self.chunks.clone())),
        ]
    }

    fn digest(&self) -> String {
        format!("{:016x}", mix(&Json::Obj(self.entry()).to_string()))
    }

    fn from_row(row: &Json) -> Result<Case, String> {
        let config = row.get("config").cloned().ok_or("no config")?;
        let input = row
            .get("input")
            .and_then(Json::as_str)
            .and_then(unhex)
            .ok_or("input is not a hex string")?;
        let chunks = match row.get("chunks") {
            None | Some(Json::Null) => Vec::new(),
            Some(Json::Arr(items)) => items.clone(),
            Some(_) => return Err("chunks is not an array".into()),
        };
        Ok(Case {
            config,
            input,
            chunks,
        })
    }
}

struct Env {
    seed: u64,
    scale: f64,
    only: Option<Vec<String>>,
    case: Option<u64>,
    replay: Option<PathBuf>,
    log: Option<PathBuf>,
    progress: Option<PathBuf>,
    failures: PathBuf,
    report: Option<PathBuf>,
}

fn variable(name: &str) -> Option<String> {
    std::env::var(name).ok().filter(|value| !value.is_empty())
}

impl Env {
    fn read() -> Self {
        let number = |name: &str| {
            variable(name).map(|text| {
                text.parse::<u64>().unwrap_or_else(|_| {
                    panic!("{name} must be a non-negative integer, not {text:?}")
                })
            })
        };
        let scale = variable("CONNECTRPC_FUZZ_CASES").map_or(1.0, |text| {
            text.parse::<f64>()
                .ok()
                .filter(|value| value.is_finite() && *value >= 0.0)
                .unwrap_or_else(|| {
                    panic!("CONNECTRPC_FUZZ_CASES must be a non-negative number, not {text:?}")
                })
        });
        Self {
            seed: number("CONNECTRPC_FUZZ_SEED").unwrap_or(DEFAULT_SEED),
            scale,
            only: variable("CONNECTRPC_FUZZ_ONLY").map(|text| {
                text.split(',')
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                    .map(str::to_owned)
                    .collect()
            }),
            case: number("CONNECTRPC_FUZZ_CASE"),
            replay: variable("CONNECTRPC_FUZZ_REPLAY").map(PathBuf::from),
            log: variable("CONNECTRPC_FUZZ_LOG").map(PathBuf::from),
            progress: variable("CONNECTRPC_FUZZ_PROGRESS").map(PathBuf::from),
            failures: variable("CONNECTRPC_FUZZ_FAILURES")
                .map_or_else(|| root().join("vendor/hyper/fuzz/failures"), PathBuf::from),
            report: variable("CONNECTRPC_FUZZ_REPORT").map(PathBuf::from),
        }
    }

    fn selected(&self, name: &str) -> bool {
        self.only
            .as_ref()
            .is_none_or(|only| only.iter().any(|item| item == name))
    }
}

fn env() -> &'static Env {
    static ENV: OnceLock<Env> = OnceLock::new();
    ENV.get_or_init(Env::read)
}

/// The checkout root: the crate is ext/connectrpc_hyper in gems/connectrpc-hyper.
fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(4)
        .expect("the crate lives four levels below the checkout")
        .to_path_buf()
}

fn shown(path: &Path) -> String {
    let root = root();
    path.strip_prefix(&root)
        .unwrap_or(path)
        .display()
        .to_string()
}

fn shell(text: &str) -> String {
    if !text.is_empty()
        && text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"._-/:=,+@".contains(&byte))
    {
        text.to_owned()
    } else {
        format!("'{}'", text.replace('\'', "'\\''"))
    }
}

fn declared() -> Vec<&'static str> {
    TARGETS
        .iter()
        .flat_map(|target| target.properties.iter().copied())
        .collect()
}

fn load_rows(path: &Path) -> Result<Vec<(String, Json)>, String> {
    let text = fs::read_to_string(path).map_err(|error| format!("{}: {error}", path.display()))?;
    let name = path
        .file_name()
        .map_or_else(String::new, |name| name.to_string_lossy().into_owned());
    let mut rows = Vec::new();
    for (index, line) in text.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let label = format!("{name}:{}", index + 1);
        let row = Json::parse(line).map_err(|error| format!("{label}: {error}"))?;
        rows.push((label, row));
    }
    Ok(rows)
}

fn corpus(target: &str) -> Result<Vec<(String, Json)>, String> {
    let path = root().join(format!("spec/fixtures/fuzz/{target}.jsonl"));
    if path.exists() {
        load_rows(&path)
    } else {
        Ok(Vec::new())
    }
}

fn row_property(row: &Json) -> &str {
    row.get("property").and_then(Json::as_str).unwrap_or("")
}

// ---------------------------------------------------------------------------
// Records: the case log, progress records and campaign records.

fn append(path: &Path, line: &str) -> io::Result<()> {
    OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)?
        .write_all(format!("{line}\n").as_bytes())
}

/// One line per case, for the determinism check: property, label, digest.
fn log(property: &str, label: &str, case: Option<&Case>) {
    if let Some(path) = &env().log {
        let digest = case.map_or_else(|| "discarded".to_owned(), Case::digest);
        append(path, &format!("{property}\t{label}\t{digest}"))
            .unwrap_or_else(|error| panic!("CONNECTRPC_FUZZ_LOG {}: {error}", path.display()));
    }
}

/// Appends one campaign record when CONNECTRPC_FUZZ_REPORT names a directory.
fn campaign(record: Json) -> io::Result<()> {
    match &env().report {
        Some(directory) => append(&directory.join("campaign.jsonl"), &record.to_string()),
        None => Ok(()),
    }
}

/// The environment record, once per process before the first case, so the
/// supervisor can check the run's selection and name what to replay.
fn environment() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let env = env();
        let record = obj([
            ("type", "environment".into()),
            ("lane", "hyper".into()),
            ("seed", env.seed.into()),
            ("cases", Json::Float(env.scale)),
            ("only", env.only.clone().into()),
            ("case", env.case.into()),
            (
                "replay",
                env.replay
                    .as_ref()
                    .map(|path| path.display().to_string())
                    .into(),
            ),
            ("properties", declared().into()),
            ("pid", std::process::id().into()),
            ("replay_task", REPLAY_TASK.into()),
        ]);
        campaign(record).unwrap_or_else(|error| panic!("CONNECTRPC_FUZZ_REPORT: {error}"));
    });
}

#[derive(Clone)]
enum Label {
    Index(u64),
    Row(String),
}

impl Label {
    fn json(&self) -> Json {
        match self {
            Label::Index(index) => (*index).into(),
            Label::Row(line) => line.as_str().into(),
        }
    }

    fn text(&self) -> String {
        match self {
            Label::Index(index) => index.to_string(),
            Label::Row(line) => line.clone(),
        }
    }
}

/// A case's or shrink attempt's progress records: the start record on
/// creation, then exactly one finish record with its disposition (pass,
/// fail, pending, discarded, hang or error). Written only when
/// CONNECTRPC_FUZZ_PROGRESS names a file, each record one append, so a
/// killed worker leaves every earlier record. A record dropped unfinished,
/// by a harness panic, finishes as an error.
struct Tracked {
    property: &'static str,
    label: Label,
    attempt: Option<u64>,
    finished: bool,
}

impl Tracked {
    fn start(property: &'static str, label: &Label, attempt: Option<u64>) -> Self {
        let tracked = Self {
            property,
            label: label.clone(),
            attempt,
            finished: false,
        };
        tracked
            .write("start", None)
            .unwrap_or_else(|error| panic!("CONNECTRPC_FUZZ_PROGRESS: {error}"));
        tracked
    }

    fn write(&self, event: &str, outcome: Option<&str>) -> io::Result<()> {
        let Some(path) = &env().progress else {
            return Ok(());
        };
        let mut fields = vec![
            ("event".to_owned(), event.into()),
            ("property".to_owned(), self.property.into()),
            ("seed".to_owned(), env().seed.into()),
            ("case".to_owned(), self.label.json()),
        ];
        if let Some(attempt) = self.attempt {
            fields.push(("attempt".to_owned(), attempt.into()));
        }
        if let Some(outcome) = outcome {
            fields.push(("outcome".to_owned(), outcome.into()));
        }
        append(path, &Json::Obj(fields).to_string())
    }

    fn try_finish(&mut self, outcome: &str) -> io::Result<()> {
        if self.finished {
            return Ok(());
        }
        self.finished = true;
        self.write("finish", Some(outcome))
    }

    fn finish(&mut self, outcome: &str) {
        self.try_finish(outcome)
            .unwrap_or_else(|error| panic!("CONNECTRPC_FUZZ_PROGRESS: {error}"));
    }
}

impl Drop for Tracked {
    fn drop(&mut self) {
        let _ = self.try_finish("error");
    }
}

// ---------------------------------------------------------------------------
// Case execution.

/// A property violation: a model mismatch or a crash. `kind` is the shrink
/// key; `observed` is what the failure file and pending markers pin.
#[derive(Clone, Debug)]
struct Failure {
    kind: String,
    message: String,
    observed: Json,
    /// The model's side of a mismatch, for the message.
    expected: Option<Json>,
}

enum Exec {
    Pass(Json),
    Fail(Failure),
    Hang,
}

thread_local! {
    static IN_CASE: Cell<bool> = const { Cell::new(false) };
    static PANIC: RefCell<Option<(String, String)>> = const { RefCell::new(None) };
}

/// Records a case thread's panic message and location instead of printing
/// it; every other thread's panic goes to the previous hook.
fn install_hook() {
    static HOOK: Once = Once::new();
    HOOK.call_once(|| {
        let previous = panic::take_hook();
        panic::set_hook(Box::new(move |info| {
            if IN_CASE.with(Cell::get) {
                let location = info.location().map_or_else(
                    || "unknown".to_owned(),
                    |location| format!("{}:{}", location.file(), location.line()),
                );
                let message = payload_text(info.payload());
                PANIC.with(|slot| *slot.borrow_mut() = Some((message, location)));
            } else {
                previous(info);
            }
        }));
    });
}

fn payload_text(payload: &(dyn std::any::Any + Send)) -> String {
    payload
        .downcast_ref::<&str>()
        .map(|text| (*text).to_owned())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "a non-string panic".to_owned())
}

/// Names the first field that differs, nested fields joined by dots.
fn difference(expected: &Json, observed: &Json) -> Option<String> {
    if expected == observed {
        return None;
    }
    let (Json::Obj(left), Json::Obj(right)) = (expected, observed) else {
        return Some("value".to_owned());
    };
    let keys = left.iter().map(|(key, _)| key).chain(
        right
            .iter()
            .map(|(key, _)| key)
            .filter(|key| expected.get(key).is_none()),
    );
    for key in keys {
        match (expected.get(key), observed.get(key)) {
            (Some(a), Some(b)) if a == b => {}
            (Some(a @ Json::Obj(_)), Some(b @ Json::Obj(_))) => {
                return Some(format!("{key}.{}", difference(a, b)?));
            }
            _ => return Some(key.clone()),
        }
    }
    Some("value".to_owned())
}

struct Counts {
    corpus: u64,
    pending: u64,
    generated: u64,
    discarded: u64,
    targeted: u64,
}

/// What the runner reports: the minimized case and its failure, or a
/// shrink attempt that hung and ended shrinking, with its expected outcome.
struct Shrunk {
    best: Case,
    failure: Failure,
    hung: Option<(Case, Json, Tracked)>,
}

enum Tried {
    Same,
    Other,
    Stop,
}

/// Runs one property: corpus cases first, then generated ones. The first
/// failure is minimized, written to a failure file and fails the test.
struct Runner {
    property: &'static Property,
    counts: Counts,
    outcomes: BTreeMap<String, u64>,
    markers: Vec<Json>,
    attempts: u64,
}

/// Runs `property` as one libtest test.
pub fn run(property: &'static Property) {
    let env = env();
    environment();
    let declared = declared();
    if let Some(only) = &env.only {
        let unknown: Vec<&str> = only
            .iter()
            .map(String::as_str)
            .filter(|name| !declared.contains(name))
            .collect();
        if !unknown.is_empty() {
            let message = format!(
                "CONNECTRPC_FUZZ_ONLY names no declared property: {}",
                unknown.join(", ")
            );
            static PROBLEM: Once = Once::new();
            PROBLEM.call_once(|| {
                let _ = campaign(obj([
                    ("type", "problem".into()),
                    ("message", message.as_str().into()),
                ]));
            });
            panic!("{message}");
        }
    }
    let mut runner = Runner {
        property,
        counts: Counts {
            corpus: 0,
            pending: 0,
            generated: 0,
            discarded: 0,
            targeted: 0,
        },
        outcomes: BTreeMap::new(),
        markers: Vec::new(),
        attempts: 0,
    };
    if !env.selected(property.name) {
        runner.report("skipped", Duration::ZERO);
        return;
    }
    let started = Instant::now();
    let result = panic::catch_unwind(AssertUnwindSafe(|| runner.run()));
    let status = if matches!(result, Ok(Ok(()))) {
        "passed"
    } else {
        "failed"
    };
    runner.report(status, started.elapsed());
    match result {
        Ok(Ok(())) => {}
        Ok(Err(message)) => panic!("{message}"),
        Err(payload) => panic::resume_unwind(payload),
    }
}

impl Runner {
    fn name(&self) -> &'static str {
        self.property.name
    }

    fn planned(&self) -> u64 {
        if env().replay.is_some() {
            0
        } else if env().case.is_some() {
            1
        } else {
            (self.property.cases as f64 * env().scale).ceil() as u64
        }
    }

    fn indices(&self) -> Vec<u64> {
        match (env().replay.is_some(), env().case) {
            (true, _) => Vec::new(),
            (false, Some(index)) => vec![index],
            (false, None) => (0..self.planned()).collect(),
        }
    }

    /// The property record (campaign only) and the summary line.
    fn report(&self, status: &str, elapsed: Duration) {
        println!("{}", self.write_record(status, elapsed));
    }

    /// Writes the property record (campaign only) and returns the summary
    /// line.
    fn write_record(&self, status: &str, elapsed: Duration) -> String {
        let counts = &self.counts;
        let outcomes = self
            .outcomes
            .iter()
            .map(|(name, count)| (name.clone(), (*count).into()))
            .collect();
        let record = obj([
            ("type", "property".into()),
            ("property", self.name().into()),
            ("file", self.property.file.into()),
            ("status", status.into()),
            (
                "elapsed",
                Json::Float((elapsed.as_secs_f64() * 1000.0).round() / 1000.0),
            ),
            (
                "floor",
                self.property
                    .coverage
                    .map_or(Json::Null, |(floor, _)| Json::Float(floor)),
            ),
            ("corpus", counts.corpus.into()),
            ("pending", counts.pending.into()),
            ("generated", counts.generated.into()),
            ("discarded", counts.discarded.into()),
            ("targeted", counts.targeted.into()),
            ("base", self.property.cases.into()),
            ("planned", self.planned().into()),
            ("outcomes", Json::Obj(outcomes)),
        ]);
        if let Err(error) = campaign(record) {
            let _ = writeln!(io::stderr(), "CONNECTRPC_FUZZ_REPORT: {error}");
        }
        let env = env();
        if status == "skipped" {
            format!(
                "Property tests: {} skipped by CONNECTRPC_FUZZ_ONLY",
                self.name()
            )
        } else {
            format!(
                "Property tests (CONNECTRPC_FUZZ_SEED={}, CONNECTRPC_FUZZ_CASES={:?}): {}: corpus {}, pending {}, generated {}, discarded {}",
                env.seed,
                env.scale,
                self.name(),
                counts.corpus,
                counts.pending,
                counts.generated,
                counts.discarded
            )
        }
    }

    fn run(&mut self) -> Result<(), String> {
        let rows = self.rows()?;
        for (label, row) in rows {
            self.run_corpus(label, &row)?;
        }
        if env().replay.is_some() {
            return Ok(());
        }
        for index in self.indices() {
            self.run_generated(index)?;
        }
        self.check_coverage()
    }

    /// The rows this property runs: the replay file's or, unless a case
    /// index is set, the target's corpus. A replay fails when it names an
    /// undeclared property or holds no row for any selected property; a
    /// corpus when a row names no property of its target.
    fn rows(&mut self) -> Result<Vec<(String, Json)>, String> {
        let target = self.property.target;
        let all = corpus(target).map_err(|error| self.problem(&format!("corpus: {error}")))?;
        self.markers = all
            .iter()
            .filter(|(_, row)| row_property(row) == self.name())
            .filter(|(_, row)| {
                row.get("pending")
                    .and_then(|p| p.get("predicate"))
                    .is_some()
            })
            .map(|(_, row)| row.clone())
            .collect();
        let rows = if let Some(path) = &env().replay {
            let rows =
                load_rows(path).map_err(|error| self.problem(&format!("replay: {error}")))?;
            let declared = declared();
            let unknown: Vec<&str> = rows
                .iter()
                .filter(|(_, row)| !declared.contains(&row_property(row)))
                .map(|(label, _)| label.as_str())
                .collect();
            if !unknown.is_empty() {
                return Err(self.problem(&format!(
                    "CONNECTRPC_FUZZ_REPLAY rows name no declared property: {}",
                    unknown.join(", ")
                )));
            }
            if !rows
                .iter()
                .any(|(_, row)| env().selected(row_property(row)))
            {
                return Err(self.problem(&format!(
                    "CONNECTRPC_FUZZ_REPLAY {} holds no row for a selected property",
                    path.display()
                )));
            }
            rows
        } else {
            let (names, elsewhere) = TARGETS
                .iter()
                .find(|item| item.name == target)
                .map_or((&[][..], &[][..]), |item| (item.properties, item.elsewhere));
            let unknown: Vec<&str> = all
                .iter()
                .filter(|(_, row)| {
                    !names.contains(&row_property(row)) && !elsewhere.contains(&row_property(row))
                })
                .map(|(label, _)| label.as_str())
                .collect();
            if !unknown.is_empty() {
                return Err(self.problem(&format!(
                    "corpus rows name no declared {target} property: {}",
                    unknown.join(", ")
                )));
            }
            if env().case.is_some() {
                Vec::new()
            } else {
                all
            }
        };
        Ok(rows
            .into_iter()
            .filter(|(_, row)| row_property(row) == self.name())
            .collect())
    }

    fn problem(&self, text: &str) -> String {
        format!("Property {}: {text}", self.name())
    }

    fn problem_case(&self, text: &str, case: &Case) -> String {
        self.problem(&format!(
            "{text}\n  config: {}\n  input: {}",
            case.config,
            hex_preview(&case.input)
        ))
    }

    fn run_corpus(&mut self, line: String, row: &Json) -> Result<(), String> {
        let label = Label::Row(line.clone());
        let mut record = Tracked::start(self.name(), &label, None);
        let case =
            Case::from_row(row).map_err(|error| self.problem(&format!("{line}: {error}")))?;
        log(self.name(), &format!("corpus {line}"), Some(&case));
        let Some(expected) = (self.property.model)(&case) else {
            return Err(self.problem_case(
                &format!("corpus case {line} is undecidable for the model"),
                &case,
            ));
        };
        let exec = self.execute(&case, &expected);
        let outcome = (self.property.outcome)(&expected);
        let failure = match exec {
            Exec::Hang => self.hang(&case, &outcome, &label, record),
            Exec::Pass(observed) => {
                self.counts.corpus += 1;
                if let Some(pending) = row.get("pending") {
                    let issue = pending.get("issue").cloned().unwrap_or(Json::Null);
                    record.finish("fail");
                    return Err(self.problem_case(
                        &format!("pending case {line} (issue {issue}) now matches the model; remove its marker"),
                        &case,
                    ));
                }
                let pinned = row.get("outcome").cloned().unwrap_or(Json::Null);
                if pinned == observed {
                    record.finish("pass");
                    return Ok(());
                }
                Failure {
                    kind: "corpus".into(),
                    message: "observed outcome differs from the corpus outcome".into(),
                    observed,
                    expected: Some(pinned),
                }
            }
            Exec::Fail(failure) => {
                self.counts.corpus += 1;
                match row.get("pending") {
                    Some(pending) if pending.get("outcome") == Some(&failure.observed) => {
                        self.counts.pending += 1;
                        record.finish("pending");
                        return Ok(());
                    }
                    Some(pending) => Failure {
                        kind: "pending".into(),
                        message: format!(
                            "pending case {line} (issue {}) failed differently from its pinned outcome: {}",
                            pending.get("issue").cloned().unwrap_or(Json::Null),
                            failure.message
                        ),
                        observed: failure.observed,
                        expected: failure.expected,
                    },
                    None => failure,
                }
            }
        };
        record.finish("fail");
        Err(self.report_failure(&label, &case, &outcome, &failure, None))
    }

    /// A failing case finishes its record before it is shrunk, so no shrink
    /// attempt's records nest inside it.
    fn run_generated(&mut self, index: u64) -> Result<(), String> {
        let label = Label::Index(index);
        let mut record = Tracked::start(self.name(), &label, None);
        let mut rng = Rng::new(case_seed(env().seed, self.name(), index));
        let generated = (self.property.generate)(&mut rng);
        let decided = generated
            .and_then(|case| (self.property.model)(&case).map(|expected| (case, expected)));
        log(
            self.name(),
            &index.to_string(),
            decided.as_ref().map(|(case, _)| case),
        );
        let Some((case, expected)) = decided else {
            self.counts.discarded += 1;
            record.finish("discarded");
            return Ok(());
        };
        let outcome = (self.property.outcome)(&expected);
        self.counts.generated += 1;
        if self.property.coverage.is_some_and(|(_, hit)| hit(&outcome)) {
            self.counts.targeted += 1;
        }
        let failure = match self.execute(&case, &expected) {
            Exec::Hang => self.hang(&case, &outcome, &label, record),
            Exec::Pass(observed) => {
                *self
                    .outcomes
                    .entry((self.property.class)(&observed))
                    .or_default() += 1;
                record.finish("pass");
                return Ok(());
            }
            Exec::Fail(failure) => failure,
        };
        if self.pending_variant(&case, &failure) {
            *self.outcomes.entry("pending".into()).or_default() += 1;
            self.counts.pending += 1;
            record.finish("pending");
            return Ok(());
        }
        record.finish("fail");
        let shrunk = self.shrink(&case, &failure, &label);
        let minimized = (shrunk.best != case).then(|| {
            let expected = (self.property.model)(&shrunk.best)
                .map_or(Json::Null, |trace| (self.property.outcome)(&trace));
            (shrunk.best.clone(), expected, shrunk.failure.clone())
        });
        if let Some((hung, hung_outcome, attempt)) = shrunk.hung {
            self.hung_attempt(
                &label,
                (&case, &outcome, &failure),
                minimized,
                (hung, hung_outcome),
                attempt,
            );
        }
        Err(self.report_failure(&label, &case, &outcome, &failure, minimized))
    }

    /// A generated case inside a pending marker's predicate counts as pending
    /// only when it reproduces the marker's pinned outcome exactly.
    fn pending_variant(&self, case: &Case, failure: &Failure) -> bool {
        self.markers.iter().any(|row| {
            let pending = row.get("pending");
            let predicate = pending
                .and_then(|p| p.get("predicate"))
                .and_then(Json::as_str);
            self.property
                .predicates
                .iter()
                .find(|(name, _)| Some(*name) == predicate)
                .is_some_and(|(_, covers)| covers(case))
                && pending.and_then(|p| p.get("outcome")) == Some(&failure.observed)
        })
    }

    /// A run must execute at least half of its planned generated cases and,
    /// once it executes 20 or more, reach the targeted outcome class often
    /// enough.
    fn check_coverage(&self) -> Result<(), String> {
        if env().case.is_some() {
            return Ok(());
        }
        let planned = self.planned();
        let generated = self.counts.generated;
        if generated * 2 < planned {
            return Err(self.problem(&format!(
                "executed {generated} of {planned} planned generated cases; the rest were discarded"
            )));
        }
        match self.property.coverage {
            Some((floor, _)) if generated >= 20 && (self.counts.targeted as f64) < floor * generated as f64 => {
                Err(self.problem(&format!(
                    "generator reached the targeted outcome class in {} of {generated} cases, below {}%",
                    self.counts.targeted,
                    (floor * 100.0).round()
                )))
            }
            _ => Ok(()),
        }
    }

    /// Runs one case on a spawned thread awaited under the per-case deadline.
    fn execute(&self, case: &Case, expected: &Trace) -> Exec {
        install_hook();
        let property = self.property;
        let (sender, receiver) = mpsc::channel();
        let (moved_case, moved_expected) = (case.clone(), expected.clone());
        let spawned = thread::Builder::new()
            .name(format!("fuzz {}", property.name))
            .spawn(move || {
                IN_CASE.with(|flag| flag.set(true));
                let result = panic::catch_unwind(AssertUnwindSafe(|| {
                    (property.run)(&moved_case, &moved_expected)
                }));
                let result = result.map_err(|payload| {
                    PANIC
                        .with(|slot| slot.borrow_mut().take())
                        .unwrap_or_else(|| (payload_text(payload.as_ref()), "unknown".to_owned()))
                });
                let _ = sender.send(result);
            });
        if let Err(error) = spawned {
            return Exec::Fail(self.crash(
                format!("the case thread did not start: {error}"),
                "harness".into(),
            ));
        }
        match receiver.recv_timeout(CASE_DEADLINE) {
            Ok(Ok(observed)) => self.compare(expected, &observed),
            Ok(Err((message, location))) => Exec::Fail(self.crash(message, location)),
            Err(RecvTimeoutError::Timeout) => Exec::Hang,
            Err(RecvTimeoutError::Disconnected) => Exec::Fail(self.crash(
                "the case thread ended without a result".into(),
                "harness".into(),
            )),
        }
    }

    fn compare(&self, expected: &Trace, observed: &Trace) -> Exec {
        let differing = expected
            .iter()
            .zip(observed)
            .enumerate()
            .find_map(|(step, (want, got))| difference(want, got).map(|path| (step, path)))
            .or_else(|| {
                (expected.len() != observed.len())
                    .then(|| (expected.len().min(observed.len()), "steps".to_owned()))
            });
        let Some((step, path)) = differing else {
            return Exec::Pass((self.property.outcome)(observed));
        };
        Exec::Fail(Failure {
            kind: format!("outcome:{path}"),
            message: format!("observed outcome differs from the model at step {step} ({path})"),
            observed: obj([
                ("step", step.into()),
                ("record", observed.get(step).cloned().unwrap_or(Json::Null)),
            ]),
            expected: Some(obj([
                ("step", step.into()),
                ("record", expected.get(step).cloned().unwrap_or(Json::Null)),
            ])),
        })
    }

    /// The shrink key: the panic's location and whether it is in the code
    /// under test, so ddmin cannot trade one crash for another.
    fn crash(&self, message: String, location: String) -> Failure {
        let file = location
            .rsplit_once(':')
            .map_or(location.as_str(), |(file, _)| file);
        let role = if self
            .property
            .sources
            .iter()
            .any(|source| file.ends_with(source))
        {
            self.property.subject
        } else {
            "harness"
        };
        Failure {
            kind: format!("crash:{role}@{location}"),
            message: format!("panic in the {role} at {location}: {message}"),
            observed: obj([(
                "crash",
                obj([
                    ("role", role.into()),
                    ("location", location.as_str().into()),
                    ("message", message.as_str().into()),
                ]),
            )]),
            expected: None,
        }
    }

    // -----------------------------------------------------------------------
    // Shrinking: ddmin over the input bytes, then the split list, then the
    // tail of each array split, twice at most, under a hard 30 s cap.

    fn shrink(&mut self, case: &Case, failure: &Failure, label: &Label) -> Shrunk {
        let mut shrunk = Shrunk {
            best: case.clone(),
            failure: failure.clone(),
            hung: None,
        };
        let deadline = Instant::now() + SHRINK_CAP;
        for _ in 0..2 {
            let before = shrunk.best.clone();
            let input = shrunk.best.input.clone();
            let keep = self.reduce(&mut shrunk, deadline, label, input, |case, items| Case {
                input: items.to_vec(),
                ..case.clone()
            });
            if !keep {
                break;
            }
            let chunks = shrunk.best.chunks.clone();
            if !self.reduce(&mut shrunk, deadline, label, chunks, |case, items| Case {
                chunks: items.to_vec(),
                ..case.clone()
            }) {
                break;
            }
            if !self.reduce_splits(&mut shrunk, deadline, label) {
                break;
            }
            if shrunk.best == before {
                break;
            }
        }
        shrunk
    }

    fn reduce_splits(&mut self, shrunk: &mut Shrunk, deadline: Instant, label: &Label) -> bool {
        let head = self.property.split_head;
        for at in 0..shrunk.best.chunks.len() {
            let Some(items) = shrunk.best.chunks[at].as_arr() else {
                continue;
            };
            if items.len() <= head {
                continue;
            }
            let tail = items[head..].to_vec();
            let keep = self.reduce(shrunk, deadline, label, tail, |case, items| {
                let mut case = case.clone();
                if let Some(split) = case.chunks[at].as_arr() {
                    let mut kept = split[..head].to_vec();
                    kept.extend_from_slice(items);
                    case.chunks[at] = Json::Arr(kept);
                }
                case
            });
            if !keep {
                return false;
            }
        }
        true
    }

    /// ddmin over items; returns false once shrinking must stop.
    fn reduce<T: Clone>(
        &mut self,
        shrunk: &mut Shrunk,
        deadline: Instant,
        label: &Label,
        mut items: Vec<T>,
        make: impl Fn(&Case, &[T]) -> Case,
    ) -> bool {
        let mut granularity = 2;
        'outer: while items.len() >= 2 {
            let size = items.len().div_ceil(granularity);
            let mut start = 0;
            while start < items.len() {
                let mut candidate = items[..start].to_vec();
                candidate.extend_from_slice(&items[(start + size).min(items.len())..]);
                match self.attempt(shrunk, deadline, label, make(&shrunk.best, &candidate)) {
                    Tried::Stop => return false,
                    Tried::Same => {
                        items = candidate;
                        granularity = (granularity - 1).max(2);
                        continue 'outer;
                    }
                    Tried::Other => start += size,
                }
            }
            if granularity >= items.len() {
                break;
            }
            granularity = (granularity * 2).min(items.len());
        }
        if items.len() == 1 {
            return !matches!(
                self.attempt(shrunk, deadline, label, make(&shrunk.best, &[])),
                Tried::Stop
            );
        }
        true
    }

    /// Runs one shrink candidate under its own records. A candidate counts
    /// only when it fails with the same kind. No attempt starts, and none
    /// runs its case, unless a whole case window remains before the cap, so
    /// the time its record and model take counts against the cap. An attempt
    /// whose model leaves no window finishes as discarded without running. A
    /// hung attempt stays open until its failure file is written.
    fn attempt(
        &mut self,
        shrunk: &mut Shrunk,
        deadline: Instant,
        label: &Label,
        candidate: Case,
    ) -> Tried {
        let window = || Instant::now() + CASE_DEADLINE <= deadline;
        if !window() {
            return Tried::Stop;
        }
        self.attempts += 1;
        let mut record = Tracked::start(self.name(), label, Some(self.attempts));
        let Some(expected) = (self.property.model)(&candidate) else {
            record.finish("discarded");
            return Tried::Other;
        };
        if !window() {
            record.finish("discarded");
            return Tried::Stop;
        }
        match self.execute(&candidate, &expected) {
            Exec::Hang => {
                shrunk.hung = Some((candidate, (self.property.outcome)(&expected), record));
                Tried::Stop
            }
            Exec::Pass(_) => {
                record.finish("pass");
                Tried::Other
            }
            Exec::Fail(failure) => {
                record.finish("fail");
                if failure.kind != shrunk.failure.kind {
                    return Tried::Other;
                }
                shrunk.best = candidate;
                shrunk.failure = failure;
                Tried::Same
            }
        }
    }

    // -----------------------------------------------------------------------
    // Failure files and messages.

    fn entry(
        &self,
        case: &Case,
        outcome: &Json,
        failure: &Failure,
        role: &str,
        label: &Label,
    ) -> Json {
        let mut fields = vec![("property".to_owned(), self.name().into())];
        fields.extend(case.entry());
        fields.extend([
            ("outcome".to_owned(), outcome.clone()),
            ("observed".to_owned(), failure.observed.clone()),
            (
                "note".to_owned(),
                format!("{role} ({}): {}", failure.kind, failure.message).into(),
            ),
            (
                "found".to_owned(),
                obj([
                    ("seed", env().seed.into()),
                    ("property", self.name().into()),
                    ("case", label.json()),
                ]),
            ),
        ]);
        Json::Obj(fields)
    }

    fn write_failure(&self, label: &Label, suffix: &str, entries: &[Json]) -> io::Result<PathBuf> {
        let directory = env().failures.join(self.property.target);
        fs::create_dir_all(&directory)?;
        let name: String = format!(
            "{}-{}-{}{suffix}.jsonl",
            self.name(),
            env().seed,
            label.text()
        )
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "._-".contains(c) {
                c
            } else {
                '_'
            }
        })
        .collect();
        let path = directory.join(name);
        let text: String = entries.iter().map(|entry| format!("{entry}\n")).collect();
        fs::write(&path, text)?;
        Ok(path)
    }

    fn replay_lines(&self, label: &Label, path: &Path) -> String {
        let only = format!("CONNECTRPC_FUZZ_ONLY={}", shell(self.name()));
        let rerun = match label {
            Label::Index(index) => format!(
                "CONNECTRPC_FUZZ_SEED={} {only} CONNECTRPC_FUZZ_CASE={index}",
                env().seed
            ),
            Label::Row(_) => only.clone(),
        };
        format!(
            "  replay: {rerun} mise run {REPLAY_TASK}\n  replay file: CONNECTRPC_FUZZ_REPLAY={} {only} mise run {REPLAY_TASK}",
            shell(&shown(path))
        )
    }

    fn describe(&self, label: &Label, case: &Case, failure: &Failure) -> String {
        format!(
            "Property {} failed ({}) at case {}, CONNECTRPC_FUZZ_SEED={}\n  {}\n  config: {}\n  original input: {}, chunks {}",
            self.name(),
            failure.kind,
            label.text(),
            env().seed,
            failure.message,
            case.config,
            hex_preview(&case.input),
            Json::Arr(case.chunks.iter().take(24).cloned().collect())
        )
    }

    fn report_failure(
        &self,
        label: &Label,
        case: &Case,
        outcome: &Json,
        failure: &Failure,
        minimized: Option<(Case, Json, Failure)>,
    ) -> String {
        let mut entries = Vec::new();
        let mut text = self.describe(label, case, failure);
        let (shown_case, shown_outcome, shown_failure, shrunk) = match &minimized {
            Some((best, expected, best_failure)) => {
                entries.push(self.entry(best, expected, best_failure, "minimized", label));
                (best, expected, best_failure, best_failure.kind.as_str())
            }
            None => (case, outcome, failure, "not shrunk"),
        };
        entries.push(self.entry(case, outcome, failure, "original", label));
        let _ = write!(
            text,
            "\n  minimized input: {}, chunks {} ({shrunk})\n  expected: {}\n  observed: {}",
            hex_preview(&shown_case.input),
            Json::Arr(shown_case.chunks.iter().take(24).cloned().collect()),
            shown_failure.expected.as_ref().unwrap_or(shown_outcome),
            shown_failure.observed
        );
        match self.write_failure(label, "", &entries) {
            Ok(path) => {
                let _ = write!(
                    text,
                    "\n  failure file: {}\n{}",
                    shown(&path),
                    self.replay_lines(label, &path)
                );
            }
            Err(error) => {
                let _ = write!(text, "\n  failure file not written: {error}");
            }
        }
        text
    }

    fn hang_failure() -> Failure {
        Failure {
            kind: "hang".into(),
            message: format!(
                "no completion within {}s; not minimized",
                CASE_DEADLINE.as_secs()
            ),
            observed: obj([("hang", CASE_DEADLINE.as_secs().into())]),
            expected: None,
        }
    }

    /// A case that missed its deadline: writes its failure file, finishes
    /// its record as a hang, writes the replay lines to stderr and exits.
    fn hang(&mut self, case: &Case, outcome: &Json, label: &Label, record: Tracked) -> ! {
        exit_hung(|| {
            let failure = Self::hang_failure();
            let written = self.write_failure(
                label,
                "",
                &[self.entry(case, outcome, &failure, "original", label)],
            );
            let text = self.describe(label, case, &failure);
            self.report_hang(record, written.map(|path| (path, None)), text);
        })
    }

    /// A shrink attempt that hung: the failure file holds the best case,
    /// the original and the attempt as a separate, unshrunk hang case, which
    /// a second file holds alone for its own replay command.
    fn hung_attempt(
        &mut self,
        label: &Label,
        original: (&Case, &Json, &Failure),
        minimized: Option<(Case, Json, Failure)>,
        (hung, hung_outcome): (Case, Json),
        attempt: Tracked,
    ) -> ! {
        exit_hung(|| {
            let (case, outcome, failure) = original;
            let hang = Self::hang_failure();
            let hung_entry = self.entry(&hung, &hung_outcome, &hang, "shrink attempt", label);
            let mut entries = Vec::new();
            if let Some((best, expected, best_failure)) = &minimized {
                entries.push(self.entry(best, expected, best_failure, "minimized", label));
            }
            entries.push(self.entry(case, outcome, failure, "original", label));
            entries.push(hung_entry.clone());
            let written = self.write_failure(label, "", &entries).and_then(|path| {
                Ok((
                    path,
                    Some(self.write_failure(label, "-hang", &[hung_entry])?),
                ))
            });
            let mut text = self.describe(label, case, failure);
            let _ = write!(
                text,
                "\n  shrink attempt {} hung (no completion within {}s) and ended shrinking; the failure file holds it as a separate case\n  hung input: {}, chunks {}",
                attempt.attempt.unwrap_or(0),
                CASE_DEADLINE.as_secs(),
                hex_preview(&hung.input),
                Json::Arr(hung.chunks.iter().take(24).cloned().collect())
            );
            self.report_hang(attempt, written, text);
        })
    }

    /// The D4 order: failure file, finish record, stderr, then exit. If the
    /// failure file was not written, the record finishes as an error if it
    /// can and the error goes to stderr. Only fallible writes follow, and
    /// stdout comes last, so a closed or full stdout cannot stop the exit.
    fn report_hang(
        &self,
        mut record: Tracked,
        written: io::Result<(PathBuf, Option<PathBuf>)>,
        mut text: String,
    ) {
        match written {
            Ok((path, hang_file)) => {
                let finished = record.try_finish("hang");
                let _ = write!(
                    text,
                    "\n  failure file: {}\n{}",
                    shown(&path),
                    self.replay_lines(&record.label, &path)
                );
                if let Some(hang_file) = hang_file {
                    let _ = write!(
                        text,
                        "\n  replay the hung attempt: CONNECTRPC_FUZZ_REPLAY={} CONNECTRPC_FUZZ_ONLY={} mise run {REPLAY_TASK}",
                        shell(&shown(&hang_file)),
                        shell(self.name())
                    );
                }
                if let Err(error) = finished {
                    let _ = write!(
                        text,
                        "\n  the progress record could not be finished: {error}"
                    );
                }
            }
            Err(error) => {
                let finished = record.try_finish("error");
                let _ = write!(text, "\n  the failure file could not be written: {error}");
                if let Err(error) = finished {
                    let _ = write!(
                        text,
                        "\n  the progress record could not be finished: {error}"
                    );
                }
            }
        }
        let summary = self.write_record("aborted", Duration::ZERO);
        let mut stderr = io::stderr();
        let _ = writeln!(
            stderr,
            "{text}\nThe case thread is still running, so the process exits."
        );
        let _ = stderr.flush();
        let mut stdout = io::stdout();
        let _ = writeln!(stdout, "{summary}");
        let _ = stdout.flush();
    }
}

/// Runs a hang's report and exits with status 1 whatever it does: a panic in
/// the report would otherwise reach libtest, which runs the next test beside
/// the stuck case thread.
fn exit_hung(report: impl FnOnce()) -> ! {
    if let Err(payload) = panic::catch_unwind(AssertUnwindSafe(report)) {
        let _ = writeln!(
            io::stderr(),
            "Reporting the hang panicked: {}; the process exits.",
            payload_text(payload.as_ref())
        );
    }
    std::process::exit(1);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_round_trips_the_corpus_shape() {
        let text = r#"{"property":"p","config":{"a":[1,-2,true,null],"b":"x\"\né"},"chunks":[[3,-1,2]],"f":0.5}"#;
        let value = Json::parse(text).expect("valid JSON");
        assert_eq!(Json::parse(&value.to_string()), Ok(value.clone()));
        assert_eq!(
            value
                .get("config")
                .and_then(|c| c.get("b"))
                .and_then(Json::as_str),
            Some("x\"\né")
        );
        assert!(Json::parse("{\"a\":1} x").is_err());
        assert!(Json::parse("[1,]").is_err());
    }

    /// Seeds and case indexes are u64, so records and failure files must
    /// carry values above i64::MAX unchanged to replay them.
    #[test]
    fn json_keeps_every_u64() {
        for value in [1u64 << 63, u64::MAX] {
            let text = value.to_string();
            assert_eq!(Json::from(value).to_string(), text);
            assert_eq!(Json::parse(&text), Ok(Json::from(value)));
        }
    }

    #[test]
    fn objects_compare_without_key_order() {
        assert_eq!(
            Json::parse(r#"{"a":1,"b":2}"#),
            Json::parse(r#"{"b":2,"a":1}"#)
        );
        assert_ne!(Json::parse(r#"{"a":1}"#), Json::parse(r#"{"a":1,"b":2}"#));
    }

    #[test]
    fn seeds_depend_on_the_run_seed_property_and_index_only() {
        assert_eq!(case_seed(1, "a", 2), case_seed(1, "a", 2));
        assert_ne!(case_seed(1, "a", 2), case_seed(1, "b", 2));
        assert_ne!(case_seed(1, "a", 2), case_seed(2, "a", 2));
    }
}
