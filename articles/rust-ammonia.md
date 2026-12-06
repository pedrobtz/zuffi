# Safe HTML from untrusted text: ammonia

A Shiny app that shows what its users write, or what a language model
writes, has to turn that text into HTML that is safe to put in a page.
Rendering Markdown is not enough: `commonmark` passes a `javascript:`
link and an `<img onerror>` through unchanged, and so does
`shiny::markdown()`.
[`htmltools::htmlEscape()`](https://rstudio.github.io/htmltools/reference/htmlEscape.html)
is safe but keeps no formatting. No CRAN package sanitises HTML.

[ammonia](https://crates.io/crates/ammonia) does. It is the Rust crate
behind Python’s `nh3`: it parses HTML as a browser does and keeps only
an allowlist of tags, attributes and URL schemes. On this page we wrap
it for [UniFFI](https://mozilla.github.io/uniffi-rs/), build it, and
call it from R. R compiles nothing.

You need Rust (`cargo`) and
[uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r). The
code on this page ran on macOS; the site cannot build the crate, so the
output shown is from that run.

## Clean HTML

`clean()` applies ammonia’s default policy: the formatting tags stay,
scripts, event handlers and unsafe links go.

``` r

library(zuffi)
am <- uniffi_load("target/release/libammonia_ffi.dylib")

am$clean(c(
  '<p onclick="steal()">Hi <b>there</b><script>alert(1)</script></p>',
  '<img src="x.png" onerror="alert(2)"> <a href="javascript:alert(3)">win</a>'
))
#> [1] "<p>Hi <b>there</b></p>"
#> [2] "<img src=\"x.png\"> <a rel=\"noopener noreferrer\">win</a>"
```

## Markdown from users

Render the Markdown first, then clean what it gives.

``` r

md <- commonmark::markdown_html(
  "**Done.** [docs](javascript:fetch('/token')) <img src=x onerror=alert(4)>"
)
md
#> [1] "<p><strong>Done.</strong> <a href=\"javascript:fetch(&#x27;/token&#x27;)\">docs</a> <img src=x onerror=alert(4)></p>\n"
am$clean(md)
#> [1] "<p><strong>Done.</strong> <a rel=\"noopener noreferrer\">docs</a> <img src=\"x\"></p>\n"
```

In Shiny, `HTML(am$clean(md))` is then safe to render.

## Your own policy

A `Sanitizer` object holds a policy: tags to allow and deny, attributes
per tag, URL schemes, the `rel` given to links, and a base URL that
relative links are resolved against. The bindings have no default
arguments, so every argument is given.

``` r

s <- am$Sanitizer_new(
  allow_tags = "video",
  deny_tags = "img",
  allow_attributes = list(video = c("src", "controls")),
  url_schemes = "https",
  link_rel = "nofollow",
  base_url = "https://example.org/docs/"
)
s$clean(paste(
  '<video src="https://cdn.org/a.mp4" controls autoplay></video>',
  '<a href="guide">guide</a> <a href="http://x.org">x</a> <img src="a.png">'
))
#> [1] "<video src=\"https://cdn.org/a.mp4\" controls=\"\"></video> <a href=\"https://example.org/docs/guide\" rel=\"nofollow\">guide</a> <a rel=\"nofollow\">x</a> "
```

`autoplay` was not allowed, the `http` link lost its URL, the relative
link became absolute, and the image went.

A policy that cannot work is refused when it is made. The error is an R
condition whose class names the crate and the error, and whose `value`
holds the variant and its fields.

``` r

err <- tryCatch(
  am$Sanitizer_new(
    allow_tags = character(), deny_tags = character(),
    allow_attributes = NULL, url_schemes = NULL, link_rel = NULL,
    base_url = "docs/"
  ),
  error = function(e) e
)
err
#> <ammonia_ffi_SanitizeError: `Sanitizer_new()` failed with SanitizeError.BadUrl (url = docs/, reason = relative URL without a base)>
err$value$variant
#> [1] "BadUrl"
```

## The crate

The wrapper is a library crate, `ammonia_ffi`. UniFFI’s version must be
the one zuffi reads, 0.33.

``` toml
[package]
name = "ammonia_ffi"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib"]

[dependencies]
uniffi = "=0.33.0"
ammonia = "4.1"
```

`src/lib.rs` exports two functions, one object and one error. Rust’s
`Vec<String>` is a character vector in R, `HashMap<String, Vec<String>>`
a named list, and `Option` an argument that may be `NULL`.

``` rust
use std::collections::HashMap;
use std::sync::Arc;

uniffi::setup_scaffolding!();

#[derive(uniffi::Error, Debug)]
pub enum SanitizeError {
    BadUrl { url: String, reason: String },
    Conflict { message: String },
}

impl std::fmt::Display for SanitizeError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SanitizeError::BadUrl { url, reason } => write!(f, "`{url}` is not a base URL: {reason}"),
            SanitizeError::Conflict { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for SanitizeError {}

#[uniffi::export]
pub fn clean(html: Vec<String>) -> Vec<String> {
    html.iter().map(|h| ammonia::clean(h)).collect()
}

#[uniffi::export]
pub fn clean_text(text: Vec<String>) -> Vec<String> {
    text.iter().map(|t| ammonia::clean_text(t)).collect()
}

#[derive(uniffi::Object)]
pub struct Sanitizer {
    allow_tags: Vec<String>,
    deny_tags: Vec<String>,
    allow_attributes: HashMap<String, Vec<String>>,
    url_schemes: Option<Vec<String>>,
    link_rel: Option<String>,
    base: Option<ammonia::Url>,
}

#[uniffi::export]
impl Sanitizer {
    #[uniffi::constructor]
    pub fn new(
        allow_tags: Vec<String>,
        deny_tags: Vec<String>,
        allow_attributes: HashMap<String, Vec<String>>,
        url_schemes: Option<Vec<String>>,
        link_rel: Option<String>,
        base_url: Option<String>,
    ) -> Result<Arc<Self>, SanitizeError> {
        if let Some(tag) = allow_tags.iter().find(|t| deny_tags.contains(t)) {
            return Err(SanitizeError::Conflict { message: format!("<{tag}> is both allowed and denied") });
        }
        // ammonia panics on this when cleaning; refuse it here instead
        let rel_set = link_rel.as_deref() != Some("");
        if rel_set && allow_attributes.get("a").is_some_and(|a| a.iter().any(|x| x == "rel")) {
            return Err(SanitizeError::Conflict {
                message: "<a rel> cannot be allowed while ammonia sets rel itself (link_rel)".into(),
            });
        }
        let base = match base_url {
            None => None,
            Some(url) => {
                let parsed = ammonia::Url::parse(&url)
                    .map_err(|e| SanitizeError::BadUrl { url: url.clone(), reason: e.to_string() })?;
                if parsed.cannot_be_a_base() {
                    return Err(SanitizeError::BadUrl { url, reason: "cannot be a base".into() });
                }
                Some(parsed)
            }
        };
        Ok(Arc::new(Sanitizer { allow_tags, deny_tags, allow_attributes, url_schemes, link_rel, base }))
    }

    pub fn clean(&self, html: Vec<String>) -> Vec<String> {
        let mut b = ammonia::Builder::default();
        b.add_tags(self.allow_tags.iter().map(String::as_str));
        b.rm_tags(self.deny_tags.iter().map(String::as_str));
        for (tag, attrs) in &self.allow_attributes {
            b.add_tag_attributes(tag.as_str(), attrs.iter().map(String::as_str));
        }
        if let Some(schemes) = &self.url_schemes {
            b.url_schemes(schemes.iter().map(String::as_str).collect());
        }
        // NULL keeps ammonia's "noopener noreferrer"; "" turns rel off
        if let Some(rel) = &self.link_rel {
            b.link_rel(if rel.is_empty() { None } else { Some(rel.as_str()) });
        }
        if let Some(base) = &self.base {
            b.url_relative(ammonia::UrlRelative::RewriteWithBase(base.clone()));
        }
        html.iter().map(|h| b.clean(h).to_string()).collect()
    }
}
```

Build it and write the bindings beside the library (`.so` on Linux,
`.dll` on Windows):

``` sh
cargo build --release
uniffi-bindgen-r target/release/libammonia_ffi.dylib
```

[`uniffi_load()`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md)
checks that the bindings were generated from this build, so generate
them again after every build.

## Where next

- [A Rust crate from R:
  regex](https://pedrobtz.github.io/zuffi/articles/rust-regex.md): the
  same steps with a smaller crate, and bytes read in place.
- [`?uniffi_load`](https://pedrobtz.github.io/zuffi/reference/uniffi_load.md):
  the Rust types the bindings support.
- [ammonia’s documentation](https://docs.rs/ammonia): the default policy
  and everything a `Builder` can change.
