//! zuffi's UDL fixture (#29): what src/zuffi_uniffi_udl.udl declares, in
//! plain Rust with no UniFFI attributes; the scaffolding comes from the
//! UDL file (build.rs). Each result is known from the arguments, which is
//! what the tests compare with.
use std::collections::HashMap;
use std::sync::Mutex;

pub fn add(a: i32, b: i32) -> i32 {
    a.wrapping_add(b)
}

pub fn greet(name: String, title: Option<String>) -> String {
    match title {
        Some(t) => format!("Hello, {t} {name}!"),
        None => format!("Hello, {name}!"),
    }
}

pub fn sum(xs: Vec<u64>) -> u64 {
    xs.iter().fold(0u64, |a, x| a.wrapping_add(*x))
}

pub struct Point {
    pub x: f64,
    pub y: f64,
    pub label: Option<String>,
}

pub fn midpoint(a: Point, b: Point) -> Point {
    let label = match (a.label, b.label) {
        (Some(p), Some(q)) => Some(format!("{p}-{q}")),
        (p, q) => p.or(q),
    };
    Point {
        x: (a.x + b.x) / 2.0,
        y: (a.y + b.y) / 2.0,
        label,
    }
}

pub enum Kind {
    Circle,
    Square,
}

pub enum Shape {
    Circle { radius: f64 },
    Square { side: f64 },
    Empty,
}

pub fn make_shape(kind: Kind, size: f64) -> Shape {
    if size == 0.0 {
        return Shape::Empty;
    }
    match kind {
        Kind::Circle => Shape::Circle { radius: size },
        Kind::Square => Shape::Square { side: size },
    }
}

/// The shape as Rust received it, its float as the hexadecimal of its bits.
pub fn describe(shape: Shape) -> String {
    match shape {
        Shape::Circle { radius } => format!("circle {:016x}", radius.to_bits()),
        Shape::Square { side } => format!("square {:016x}", side.to_bits()),
        Shape::Empty => "empty".to_string(),
    }
}

#[derive(Debug)]
pub enum UdlError {
    DivideByZero,
    Overflow,
}

impl std::fmt::Display for UdlError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            UdlError::DivideByZero => write!(f, "divide by zero"),
            UdlError::Overflow => write!(f, "overflow"),
        }
    }
}

impl std::error::Error for UdlError {}

/// `a / b`, refusing 0 and, as the fixture's way to reach the second
/// variant, `u32::MAX / 1`.
pub fn checked_div(a: u32, b: u32) -> Result<u32, UdlError> {
    if b == 0 {
        return Err(UdlError::DivideByZero);
    }
    if a == u32::MAX && b == 1 {
        return Err(UdlError::Overflow);
    }
    Ok(a / b)
}

pub fn counts(words: Vec<String>) -> HashMap<String, i32> {
    let mut out = HashMap::new();
    for w in words {
        *out.entry(w).or_insert(0) += 1;
    }
    out
}

pub struct Tally {
    name: String,
    total: Mutex<i64>,
}

impl Tally {
    pub fn new(name: String) -> Self {
        Tally {
            name,
            total: Mutex::new(0),
        }
    }

    pub fn starting_at(name: String, start: i64) -> Self {
        Tally {
            name,
            total: Mutex::new(start),
        }
    }

    pub fn add(&self, n: i64) {
        let mut t = self.total.lock().unwrap();
        *t = t.wrapping_add(n);
    }

    pub fn total(&self) -> i64 {
        *self.total.lock().unwrap()
    }

    pub fn name(&self) -> String {
        self.name.clone()
    }
}

uniffi::include_scaffolding!("zuffi_uniffi_udl");
