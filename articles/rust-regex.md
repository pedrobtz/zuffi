# A Rust crate from R: regex

[regex](https://crates.io/crates/regex) is the most downloaded Rust
crate for regular expressions. Its matching always takes linear time in
the length of the text, whatever the pattern, so a pattern from a user
cannot hang your session. On this page we wrap it for
[UniFFI](https://mozilla.github.io/uniffi-rs/), build it, and call it
from R. R compiles nothing.

You need Rust (`cargo`) and
[uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r). The
code on this page ran on macOS; the site cannot build the crate, so the
output shown is from that run.

## The crate

A new library crate, `regex_ffi`, with two dependencies. UniFFI’s
version must be the one zuffi reads, 0.33.

``` toml
[package]
name = "regex_ffi"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib"]

[dependencies]
uniffi = "=0.33.0"
regex = "1.12"
```

`src/lib.rs` exports one object, `Regex`, and one error, `RegexError`.
The attributes are UniFFI’s: they say what R may see.

``` rust
use std::collections::HashMap;
use std::sync::Arc;

uniffi::setup_scaffolding!();

#[derive(uniffi::Error, Debug)]
pub enum RegexError {
    Syntax { message: String },
    TooBig { limit: u64 },
}

impl std::fmt::Display for RegexError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RegexError::Syntax { message } => f.write_str(message),
            RegexError::TooBig { limit } => write!(f, "compiled regex exceeds {limit} bytes"),
        }
    }
}

impl std::error::Error for RegexError {}

impl From<regex::Error> for RegexError {
    fn from(e: regex::Error) -> Self {
        match e {
            regex::Error::CompiledTooBig(limit) => RegexError::TooBig { limit: limit as u64 },
            other => RegexError::Syntax { message: other.to_string() },
        }
    }
}

#[derive(uniffi::Object)]
pub struct Regex {
    text: regex::Regex,
    bytes: regex::bytes::Regex,
}

#[uniffi::export]
impl Regex {
    #[uniffi::constructor]
    pub fn new(pattern: String) -> Result<Arc<Self>, RegexError> {
        Ok(Arc::new(Regex {
            text: regex::Regex::new(&pattern)?,
            bytes: regex::bytes::Regex::new(&pattern)?,
        }))
    }

    pub fn is_match(&self, haystack: Vec<String>) -> Vec<bool> {
        haystack.iter().map(|h| self.text.is_match(h)).collect()
    }

    pub fn find_all(&self, haystack: String) -> Vec<String> {
        self.text.find_iter(&haystack).map(|m| m.as_str().to_owned()).collect()
    }

    pub fn captures(&self, haystack: String) -> Option<HashMap<String, String>> {
        let caps = self.text.captures(&haystack)?;
        Some(
            self.text
                .capture_names()
                .flatten()
                .filter_map(|n| caps.name(n).map(|m| (n.to_owned(), m.as_str().to_owned())))
                .collect(),
        )
    }

    pub fn replace_all(&self, haystack: Vec<String>, rep: String) -> Vec<String> {
        haystack.iter().map(|h| self.text.replace_all(h, rep.as_str()).into_owned()).collect()
    }

    pub fn count_raw(&self, haystack: &[u8]) -> u64 {
        self.bytes.find_iter(haystack).count() as u64
    }
}
```

## Build it and write the bindings

``` sh
cargo build --release
uniffi-bindgen-r target/release/libregex_ffi.dylib
```

The library is `libregex_ffi.so` on Linux and `regex_ffi.dll` on
Windows. The second command reads the library and writes `regex_ffi.R`
beside it: the R side of every function, object and error. Keep the two
files together, and generate the bindings again after every build.

## Call it from R

[`uniffi_load()`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md)
opens the library, finds the bindings beside it, and checks that they
were generated from this build. The constructor is `Regex_new()`, and
methods are reached with `$`.

``` r

library(zuffi)
re <- uniffi_load("target/release/libregex_ffi.dylib")

date <- re$Regex_new("(?<y>\\d{4})-(?<m>\\d{2})-(?<d>\\d{2})")
date$is_match(c("due 2026-12-05", "no date here", "ünïcode 1999-01-31"))
#> [1]  TRUE FALSE  TRUE
date$find_all("from 2026-01-02 to 2026-03-04")
#> [1] "2026-01-02" "2026-03-04"
date$replace_all(c("2026-12-05", "1999-01-31"), "$d/$m/$y")
#> [1] "05/12/2026" "31/01/1999"
```

Rust’s types arrive as R’s: a `Vec<bool>` is a logical vector and a
`Vec<String>` a character vector. An `Option` is `NULL` when it is
empty, and a `HashMap` is a named list. A map has no order, so take its
elements by name.

``` r

parts <- date$captures("released on 2026-12-05")
parts[c("y", "m", "d")]
#> $y
#> [1] "2026"
#>
#> $m
#> [1] "12"
#>
#> $d
#> [1] "05"
date$captures("no date here")
#> NULL
```

## Bytes are read in place

`count_raw()` takes `&[u8]`. Rust reads the raw vector where it is in
R’s memory; nothing is copied, however long it is.

``` r

log <- charToRaw(strrep("log line 2026-12-05 ok\n", 1e5))
date$count_raw(log)
#> [1] 1e+05
```

A `u64` arrives as a double. Pass `int64 = "zuint"` to
[`uniffi_load()`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md)
to get 64-bit integers exact.

## Errors are conditions

A Rust error is an R condition. Its class names the crate and the error,
and its `value` holds the variant and its fields.

``` r

re$Regex_new("(\\d{4}")
#> Error: `Regex_new()` failed with RegexError.Syntax: regex parse error:
#>     (\d{4}
#>     ^
#> error: unclosed group

err <- tryCatch(re$Regex_new("(\\d{4}"), error = function(e) e)
class(err)
#> [1] "regex_ffi_RegexError" "uniffi_error"         "zuffi_error"
#> [4] "error"                "condition"
err$value$variant
#> [1] "Syntax"
```

## Linear time

Some patterns make a backtracking engine try every way to match. With
PCRE, R’s `perl = TRUE` engine, this one gives up; the Rust crate
answers at once.

``` r

x <- paste0(strrep("a", 28), "b")
grepl("^(a|a?)+$", x, perl = TRUE)
#> Warning: PCRE error
#>  'match limit exceeded'
#>  for element 1
#> [1] FALSE

evil <- re$Regex_new("^(a|a?)+$")
system.time(evil$is_match(x))[["elapsed"]]
#> [1] 0
```

PCRE’s `FALSE` is not an answer: it stopped before it knew. The `regex`
crate gives up the features that need backtracking, back-references and
look-around, in exchange for this guarantee.

## Where next

- [`?uniffi_load`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md):
  the Rust types the bindings support, and what they leave out.
- [uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r):
  installing the generator.
- [The UniFFI user guide](https://mozilla.github.io/uniffi-rs/latest/):
  how to describe a crate’s API.
