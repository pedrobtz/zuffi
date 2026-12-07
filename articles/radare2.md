# A C library from R: radare2

[radare2](https://www.radare.org) is a reverse-engineering framework: it
reads executables and libraries, disassembles them and analyses their
functions. It has official bindings for about 25 languages, but not for
R. Its library is large: about 46 MB of C, too big to vendor in an R
package. On this page we call the copy that comes with an installed
radare2, using four declarations and no compiled code.

You need radare2 itself, for example `brew install radare2` or your
Linux distribution’s package. The code on this page ran on macOS (arm64)
with radare2 6.2.6. The site does not have radare2, so the output shown
is from that run.

## Open the library

radare2 knows where its libraries are installed, and
[`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
looks there for `libr_core`.

``` r

library(zuffi)
libdir <- system2("r2", c("-H", "R2_LIBDIR"), stdout = TRUE)
r2 <- ffi_dlopen("r_core", path = libdir)
r2
#> <zuffi_lib> /opt/homebrew/Cellar/radare2/6.2.6/lib/libr_core.6.2.6.dylib
#> int64: double
#> unload: FALSE
#> 0 functions
```

## Four declarations

All of radare2 is reachable through its command language, so a **core**
and one function that runs a command are enough. The core is an `RCore`,
whose fields R never reads, so it can stay an incomplete struct. The two
annotations say who frees what: the garbage collector frees a core with
`r_core_free()`, and a command’s output with `free()`.

``` r

ffi_cdef(r2, "
  typedef struct r_core_t RCore;
  RCore *r_core_new(void);
  void   r_core_free(RCore *core);
  char  *r_core_cmd_str(RCore *core, const char *cmd);
  void   free(void *p);
", annotate = list(
  r_core_new     = list(.return = ffi_owned("r_core_free")),
  r_core_cmd_str = list(.return = ffi_owned("free"))
))
r2
#> <zuffi_lib> /opt/homebrew/Cellar/radare2/6.2.6/lib/libr_core.6.2.6.dylib
#> int64: double
#> unload: FALSE
#> 4 functions: free, r_core_cmd_str, r_core_free, r_core_new
```

`free()` is not in `libr_core` itself. The loader finds it in the C
library that `libr_core` depends on.

A command’s output is a `char *` that the caller must free. `cmd()`
reads it as a string and frees it right away, so it does not wait for
the garbage collector. When radare2 refuses a command, it returns
`NULL`; most errors are printed instead, and the output is empty.

``` r

cmd <- function(core, x) {
  out <- r2$r_core_cmd_str(core, x)
  if (is.null(out)) stop("radare2 refused `", x, "`", call. = FALSE)
  on.exit(ffi_free(out))
  ffi_string(out)
}
```

## Open a binary

``` r

core <- r2$r_core_new()
core
#> <zuffi_ptr struct r_core_t * 0x77df6e4000 (owned)>

invisible(cmd(core, "e log.level=1"))      # errors only on the console
invisible(cmd(core, "o /bin/ls"))
invisible(cmd(core, "e scr.color=0"))
cat(cmd(core, "pd 5 @ main"))
#>             ;-- main:
#>             ;-- entry0:
#>             ;-- func.100000960:
#>             0x100000960      7f2303d5       pacibsp
#>             0x100000964      fc6fbaa9       stp x28, x27, [sp, -0x60]!
#>             0x100000968      fa6701a9       stp x26, x25, [sp, 0x10]
#>             0x10000096c      f85f02a9       stp x24, x23, [sp, 0x20]
#>             0x100000970      f65703a9       stp x22, x21, [sp, 0x30]
```

## Results as R values

Almost every radare2 command has a variant ending in `j` that answers in
JSON. Here it is read with [zujson](https://github.com/pedrobtz/zujson).

``` r

info <- zujson::json_parse(cmd(core, "ij"))
str(info$bin[c("arch", "bits", "os", "lang", "stripped")])
#> List of 5
#>  $ arch    : chr "arm"
#>  $ bits    : int 64
#>  $ os      : chr "macos"
#>  $ lang    : chr "c"
#>  $ stripped: logi TRUE

imports <- zujson::json_parse(cmd(core, "iij"), data_frame = TRUE)
nrow(imports)
#> [1] 90
head(imports$name, 4)
#> [1] "_DefaultRuneLocale" "__assert_rtn"       "__error"
#> [4] "__maskrune"
```

`aa` analyses the binary, and `aflj` lists the functions the analysis
found, one row each.

``` r

invisible(cmd(core, "aa"))
fns <- zujson::json_parse(cmd(core, "aflj"), data_frame = TRUE)
nrow(fns)
#> [1] 135
head(fns[order(-fns$size), c("name", "addr", "size", "nbbs")], 5)
#>                   name       addr size nbbs
#> 85                main 4294969696 3088  153
#> 100 sym.func.100001a84 4294974084 2216  126
#> 104 sym.func.100002564 4294976868 1912   81
#> 113 sym.func.10000339c 4294980508  820   38
#> 106 sym.func.100002d78 4294978936  812   42
```

zujson reads addresses as doubles, which are exact only below 2^53. That
covers user-space addresses on today’s systems, but not every value
radare2 prints.

## What to watch

- **radare2 runs inside R.** If radare2 crashes on a malformed binary,
  the R session crashes too. To analyse binaries you do not trust, run
  `r2 -q0` as a separate process instead, as radare2’s other bindings
  do.

- **Commands can run shell commands.** `!uname` runs `uname`.
  `e cfg.sandbox=true` refuses such commands, and radare2 then returns
  `NULL`. The sandbox covers the whole R process, not only this core,
  and cannot be turned off again: no core can open another file after
  it. Turn it on after opening what you need.

  ``` r

  invisible(cmd(core, "e cfg.sandbox=true"))
  try(cmd(core, "!uname"))
  #> ERROR: Invalid command '!uname' (0x21)
  #> Error : radare2 refused `!uname`
  ```

- **Write commands are refused.** A file opened with `o` is read-only,
  and `wx` and the other write commands fail until it is reopened for
  writing with `oo+`.

- **The core is freed by the garbage collector.** Use `ffi_free(core)`
  to close it sooner.
