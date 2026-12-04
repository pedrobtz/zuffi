//! zuffi's UniFFI fixture (design §8): one function or method per value of
//! design §7.3. Each `*_text` function returns the Rust side's own account
//! of what it received, which the tests compare with text written by hand;
//! each `echo_*` returns its argument; each `make_*` returns a value whose
//! contents the tests know. Objects count themselves, so the tests can see
//! every handle released once.
use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

uniffi::setup_scaffolding!();

// ---------------------------------------------------------------------------
// Scalars

macro_rules! echo {
    ($name:ident, $t:ty) => {
        #[uniffi::export]
        pub fn $name(x: $t) -> $t {
            x
        }
    };
}

echo!(echo_i8, i8);
echo!(echo_u8, u8);
echo!(echo_i16, i16);
echo!(echo_u16, u16);
#[cfg(not(feature = "altered"))]
echo!(echo_i32, i32);
echo!(echo_u32, u32);
echo!(echo_i64, i64);
echo!(echo_u64, u64);
echo!(echo_f32, f32);
echo!(echo_f64, f64);
echo!(echo_bool, bool);

/// The altered build: another signature, so another checksum.
#[cfg(feature = "altered")]
#[uniffi::export]
pub fn echo_i32(x: i32, y: i32) -> i32 {
    x + y
}

/// Every scalar as Rust received it: integers in decimal, floats as the
/// hexadecimal of their bits, so no decimal rounding is involved.
#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn scalars_text(
    a: i8,
    b: u8,
    c: i16,
    d: u16,
    e: i32,
    f: u32,
    g: i64,
    h: u64,
    i: f32,
    j: f64,
    k: bool,
) -> String {
    format!(
        "{a} {b} {c} {d} {e} {f} {g} {h} {:08x} {:016x} {k}",
        i.to_bits(),
        j.to_bits()
    )
}

/// Scalars inside a buffer: a record of every type.
#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct Scalars {
    pub a: i8,
    pub b: u8,
    pub c: i16,
    pub d: u16,
    pub e: i32,
    pub f: u32,
    pub g: i64,
    pub h: u64,
    pub i: f32,
    pub j: f64,
    pub k: bool,
}

#[uniffi::export]
pub fn echo_scalars(x: Scalars) -> Scalars {
    x
}

#[uniffi::export]
pub fn scalars_record_text(x: Scalars) -> String {
    scalars_text(x.a, x.b, x.c, x.d, x.e, x.f, x.g, x.h, x.i, x.j, x.k)
}

/// The limits of every type, made in Rust.
#[uniffi::export]
pub fn make_scalars(max: bool) -> Scalars {
    if max {
        Scalars {
            a: i8::MAX,
            b: u8::MAX,
            c: i16::MAX,
            d: u16::MAX,
            e: i32::MAX,
            f: u32::MAX,
            g: (1i64 << 53),
            h: (1u64 << 53),
            i: f32::MAX,
            j: f64::MAX,
            k: true,
        }
    } else {
        Scalars {
            a: i8::MIN,
            b: 0,
            c: i16::MIN,
            d: 0,
            e: i32::MIN,
            f: 0,
            g: -(1i64 << 53),
            h: 0,
            i: f32::MIN_POSITIVE,
            j: -0.0,
            k: false,
        }
    }
}

// ---------------------------------------------------------------------------
// Strings and bytes

#[uniffi::export]
pub fn echo_string(s: String) -> String {
    s
}

/// The bytes Rust received for a string.
#[uniffi::export]
pub fn string_bytes(s: String) -> Vec<u8> {
    s.into_bytes()
}

#[uniffi::export]
pub fn make_string() -> String {
    "h\u{e9}llo, w\u{f6}rld \u{1F980}".to_string()
}

/// A string R cannot hold: it contains a NUL.
#[uniffi::export]
pub fn nul_string() -> String {
    "a\u{0}b".to_string()
}

#[uniffi::export]
pub fn echo_bytes(b: Vec<u8>) -> Vec<u8> {
    b
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

#[uniffi::export]
pub fn bytes_hex(b: Vec<u8>) -> String {
    hex(&b)
}

/// Borrowed bytes.
#[uniffi::export]
pub fn borrowed_hex(b: &[u8]) -> String {
    hex(b)
}

// ---------------------------------------------------------------------------
// Option, Vec, HashMap

#[uniffi::export]
pub fn echo_opt_i32(x: Option<i32>) -> Option<i32> {
    x
}

#[uniffi::export]
pub fn echo_opt_string(x: Option<String>) -> Option<String> {
    x
}

#[uniffi::export]
pub fn opt_text(x: Option<String>) -> String {
    format!("{x:?}")
}

#[uniffi::export]
pub fn echo_vec_i32(x: Vec<i32>) -> Vec<i32> {
    x
}

#[uniffi::export]
pub fn echo_vec_u64(x: Vec<u64>) -> Vec<u64> {
    x
}

#[uniffi::export]
pub fn echo_vec_f64(x: Vec<f64>) -> Vec<f64> {
    x
}

#[uniffi::export]
pub fn echo_vec_bool(x: Vec<bool>) -> Vec<bool> {
    x
}

#[uniffi::export]
pub fn echo_vec_string(x: Vec<String>) -> Vec<String> {
    x
}

#[uniffi::export]
pub fn vec_text(x: Vec<String>) -> String {
    format!("{x:?}")
}

#[uniffi::export]
pub fn sum_i32(x: Vec<i32>) -> i64 {
    x.iter().map(|&v| v as i64).sum()
}

#[uniffi::export]
pub fn echo_nested(x: Vec<Vec<i32>>) -> Vec<Vec<i32>> {
    x
}

#[uniffi::export]
pub fn nested_text(x: Vec<Vec<i32>>) -> String {
    format!("{x:?}")
}

#[uniffi::export]
pub fn echo_vec_opt(x: Vec<Option<i32>>) -> Vec<Option<i32>> {
    x
}

#[uniffi::export]
pub fn vec_opt_text(x: Vec<Option<i32>>) -> String {
    format!("{x:?}")
}

/// A map's entries sorted by key, so the text does not depend on the
/// order Rust's hash map iterates in.
#[uniffi::export]
pub fn map_text(x: HashMap<String, i32>) -> String {
    let sorted: BTreeMap<_, _> = x.into_iter().collect();
    format!("{sorted:?}")
}

#[uniffi::export]
pub fn echo_map(x: HashMap<String, i32>) -> HashMap<String, i32> {
    x
}

#[uniffi::export]
pub fn make_map() -> HashMap<String, i32> {
    HashMap::from([
        ("one".to_string(), 1),
        ("two".to_string(), 2),
        ("thr\u{e9}e".to_string(), 3),
    ])
}

#[uniffi::export]
pub fn echo_map_points(x: HashMap<String, Point>) -> HashMap<String, Point> {
    x
}

// ---------------------------------------------------------------------------
// Records

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct Person {
    pub name: String,
    pub age: u8,
    pub email: Option<String>,
    pub tags: Vec<String>,
    pub home: Point,
}

#[uniffi::export]
pub fn echo_person(p: Person) -> Person {
    p
}

#[uniffi::export]
pub fn person_text(p: Person) -> String {
    format!("{p:?}")
}

#[uniffi::export]
pub fn make_person() -> Person {
    Person {
        name: "Ad\u{e1}".to_string(),
        age: 36,
        email: None,
        tags: vec!["a".to_string(), "b".to_string()],
        home: Point { x: 1.5, y: -2.0 },
    }
}

// ---------------------------------------------------------------------------
// Enums

#[derive(uniffi::Enum, Debug, Clone, PartialEq)]
pub enum Color {
    Red,
    Green,
    Blue,
}

#[derive(uniffi::Enum, Debug, Clone, PartialEq)]
pub enum Shape {
    Circle { radius: f64 },
    Rect { w: f64, h: f64 },
    Empty,
}

#[uniffi::export]
pub fn echo_color(c: Color) -> Color {
    c
}

#[uniffi::export]
pub fn color_text(c: Color) -> String {
    format!("{c:?}")
}

#[uniffi::export]
pub fn echo_shape(s: Shape) -> Shape {
    s
}

#[uniffi::export]
pub fn shape_text(s: Shape) -> String {
    format!("{s:?}")
}

#[uniffi::export]
pub fn make_shapes() -> Vec<Shape> {
    vec![
        Shape::Circle { radius: 0.5 },
        Shape::Rect { w: 2.0, h: 3.0 },
        Shape::Empty,
    ]
}

// ---------------------------------------------------------------------------
// Custom types: cross as their underlying type

pub struct Celsius(pub f64);
uniffi::custom_newtype!(Celsius, f64);

#[uniffi::export]
pub fn warmer(t: Celsius, by: f64) -> Celsius {
    Celsius(t.0 + by)
}

// ---------------------------------------------------------------------------
// Errors and panics

#[derive(uniffi::Error, Debug)]
pub enum MathError {
    DivideByZero,
    Overflow { a: i32, b: i32 },
}

impl std::fmt::Display for MathError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for MathError {}

/// Division whose quotient must fit in 16 bits, so that R, which has no
/// `i32::MIN`, can reach the variant with fields.
#[uniffi::export]
pub fn checked_div(a: i32, b: i32) -> Result<i32, MathError> {
    if b == 0 {
        return Err(MathError::DivideByZero);
    }
    let q = a / b;
    if q > i16::MAX as i32 || q < i16::MIN as i32 {
        return Err(MathError::Overflow { a, b });
    }
    Ok(q)
}

/// A flat error: each variant crosses as its index and its message.
#[derive(uniffi::Error, Debug)]
#[uniffi(flat_error)]
pub enum ParseError {
    Empty,
    Invalid(String),
}

impl std::fmt::Display for ParseError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ParseError::Empty => write!(f, "nothing to parse"),
            ParseError::Invalid(s) => write!(f, "not a number: {s}"),
        }
    }
}

impl std::error::Error for ParseError {}

#[uniffi::export]
pub fn parse_u8(s: String) -> Result<u8, ParseError> {
    if s.is_empty() {
        return Err(ParseError::Empty);
    }
    s.parse::<u8>().map_err(|_| ParseError::Invalid(s))
}

#[uniffi::export]
pub fn panics(msg: String) -> i32 {
    panic!("{msg}")
}

// ---------------------------------------------------------------------------
// Objects

static LIVE: AtomicI64 = AtomicI64::new(0);

#[derive(uniffi::Object)]
pub struct Counter {
    value: Mutex<i64>,
}

impl Counter {
    fn make(value: i64) -> Arc<Self> {
        LIVE.fetch_add(1, Ordering::SeqCst);
        Arc::new(Counter {
            value: Mutex::new(value),
        })
    }
}

impl Drop for Counter {
    fn drop(&mut self) {
        LIVE.fetch_sub(1, Ordering::SeqCst);
    }
}

#[uniffi::export]
impl Counter {
    #[uniffi::constructor]
    pub fn new(start: i64) -> Arc<Self> {
        Counter::make(start)
    }

    /// A named constructor that can fail.
    #[uniffi::constructor]
    pub fn parse(s: String) -> Result<Arc<Self>, MathError> {
        s.parse::<i64>()
            .map(Counter::make)
            .map_err(|_| MathError::DivideByZero)
    }

    pub fn increment(&self, by: i64) -> i64 {
        let mut v = self.value.lock().unwrap();
        *v += by;
        *v
    }

    /// Adds the UTF-8 byte length of `s`: a method with a string
    /// argument, the benchmark's UniFFI row (design section 9).
    pub fn add_len(&self, s: String) -> i64 {
        self.increment(s.len() as i64)
    }

    pub fn get(&self) -> i64 {
        *self.value.lock().unwrap()
    }

    /// How many references Rust holds to this counter during the call:
    /// R's own and the clone this call consumed.
    pub fn strong_count(self: Arc<Self>) -> u64 {
        Arc::strong_count(&self) as u64
    }

    /// A new counter with this one's value.
    pub fn split(&self) -> Arc<Counter> {
        Counter::make(self.get())
    }

    pub fn add_from(&self, other: Arc<Counter>) -> i64 {
        let o = other.get();
        self.increment(o)
    }
}

/// Counters alive in this process.
#[uniffi::export]
pub fn live_counters() -> i64 {
    LIVE.load(Ordering::SeqCst)
}

#[uniffi::export]
pub fn counter_sum(cs: Vec<Arc<Counter>>) -> i64 {
    cs.iter().map(|c| c.get()).sum()
}

#[uniffi::export]
pub fn make_counters(n: u32) -> Vec<Arc<Counter>> {
    (0..n).map(|i| Counter::make(i as i64)).collect()
}

#[uniffi::export]
pub fn maybe_counter(make: bool) -> Option<Arc<Counter>> {
    if make {
        Some(Counter::make(7))
    } else {
        None
    }
}

#[derive(uniffi::Record)]
pub struct Holder {
    pub name: String,
    pub counter: Arc<Counter>,
}

#[uniffi::export]
pub fn make_holder(name: String, start: i64) -> Holder {
    Holder {
        name,
        counter: Counter::make(start),
    }
}

#[uniffi::export]
pub fn holder_value(h: Holder) -> i64 {
    h.counter.get()
}
