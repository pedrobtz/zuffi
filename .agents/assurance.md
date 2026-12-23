# Assurance

How this package meets the shared `assurance.md` rules. CI checks this
file (r-actions `assurance.yml`), so keep the headings and table
columns as they are.

- **Statuses:** a cell is a fact, `gap #<issue>` or `n/a: <reason>`.
- **Kinds:** delete the ones that do not apply.
- **Tables:** delete a table only when no kind requires it. Delete the
  example rows.

Written 2026-12-02 in Stage 1 (#3), before any code beyond the
registration entry existed; Stages 2 (#4), 3 (#5), 4 (#6), 5 (#7), 6 (#8), 7 (#9), 8 (#10) and 10 (#12) turned their rows into facts. Every row comes from
[design.md](design.md) and [roadmap.md](roadmap.md), not from code, so
almost every cell is a gap. A gap names the stage issue whose pull
request writes the test; each stage turns its rows into facts.

## Kinds

`compiled` `untrusted-input` `spec` `lifecycle` `emits`

<!-- Evidence: compiled, src/ and vendored libffi (design §4.8);
untrusted-input, C declaration text and headers from users (§4.2, §4.3)
and the bytes a library returns, RustBuffers included (§7); spec, the C
ABI through libffi, C declarations and UniFFI's wire format (§4.1, §4.2,
§7); lifecycle, library handles, zuffi_ptr, callbacks and UniFFI objects
(§4.4, §4.5, §7); emits, the RustBuffers the crate reads (§7). -->

## Required checks

`Where` names the workflow file under `.github/workflows/` that runs the
check. Add `(own)` when that workflow is the package's own rather than a
call to r-actions.

| Check         | Status  | Where              |
| ------------- | ------- | ------------------ |
| sanitizers    | done    | native-checks.yaml |
| valgrind      | done    | native-checks.yaml |
| rchk          | done    | native-checks.yaml |
| gctorture     | done    | gctorture.yaml     |
| analyzers     | done    | native-checks.yaml |
| alloc-failure | done    | alloc-failure.yaml |
| mutation      | done    | mutation.yaml      |
| fuzz          | done    | fuzz.yaml          |
| fuzz-reach    | done    | fuzz.yaml          |

Stage 1 (#3) wired `native-checks.yaml` and `gctorture.yaml` on
2026-12-02 without `sanitizers`: its UBSan job checks with `nm` that the
installed object references `__ubsan` symbols, and the registration
entry alone gave the compiler nothing to instrument. Stage 2 (#4) added
it with the call path and libffi. The analyzers skip `src/vendor` and
the `src/ffi` wrappers that include it. Stage 4 (#6) wired `fuzz`
and `fuzz-reach` on 2026-12-03, for the declaration parser
(`src/zuffi_cdef.c`, which has no R in it, through
`tools/fuzz/harness.c`). Stage 10 (#12) wired `alloc-failure` and
`mutation` on 2026-12-04, both weekly and by dispatch. `alloc-failure`
sweeps `tools/alloc-exercise.R` (the parser's tables, calls, `ffi_new()`,
a callback), checking every result, and requires at least one run to end
in the parser's own "out of memory" error. `mutation` runs Mull over the
parser alone (`src/zuffi_cdef.c`) against `tools/ctest/cdef_test`, the
parser's C test with no R: the fixture's layouts against the compiler's
tables, the fuzz corpus through the harness's round trip, and the limits
at their edges (`platform.sh` runs it too, on Linux and macOS). The rest
of the C calls R throughout and has no test outside R, so the R suite,
the sanitizers and valgrind are its checks, not mutation. Stage 7 (#9) added r-actions' `threadcheck` to
`native-checks.yaml`, beyond the required set: the suite under an R
that ends the process when a thread other than R's main one calls the R
API, which a callback called from a second thread must not do (D6).

Platforms no leg builds (#83), recorded 2026-12-23. R before 4.5 is
not supported (`Depends: R (>= 4.5.0)`): oldrel-1, the oldest leg, is
4.5, and the fallbacks compiled only before it were deleted. x86-64
macOS is unverified: libffi's `ffi64.c` and `unix64.S` build there
under Apple's toolchain (`src/vendor/libffi-config/zuffi_target.h`),
with closures from writable and executable memory (design §4.9), and
the only macOS runner is arm64; the Linux x86-64 legs run the same
sources under another assembler and loader. Runners are shared across
the portfolio, so adding an Intel macOS leg to the full profile is the
maintainer's call.

## Boundaries

One row per boundary the package crosses. An oracle knows the answer:

- a conformance suite or test vectors;
- a reference implementation;
- a round trip;
- equivalent inputs compared;
- the bytes the other side received.

"No crash" is not an oracle.

<!-- markdownlint-disable MD013 -->
| Boundary | Oracle | Carried by |
| --- | --- | --- |
| Calls through libffi, scalars | the same fixture function called through a `.Call` entry point on the same input, both directions, every scalar row of design §6; the type table against the compiler's `sizeof` and signedness; a `const char *` argument (direct, variadic, a callback's result) and an enum's name with a class, against the fixture's result for the same value without it (#51) | `test-scalars.R`, `test-exact.R`, `test-callback.R`, `test-enum.R` |
| Calls through libffi, variadic | the C library's `vsnprintf()` in the fixture against its `snprintf()` reached through R's `sprintf()`, on the same values; past the register count | `test-variadic.R` |
| errno | the value the fixture set in its own frame, cleared before the call | `test-errno.R` |
| Library lookup (`ffi_dlopen()`) | each platform's candidate list on a scripted file system; the C math library's `cos()` against base R's | `test-dlopen.R` |
| Calls through libffi, the ABI | each generated callee folds its arguments into a checksum, compared with the checksum from the leg's compiler calling it directly; past the register count, by-value structs of every size class, as arguments, results and echoes; generated by `tools/abi-gen.R`, its output checked to be current | `test-abi.R` |
| Vendored libffi | libffi's own `libffi.call` programs against the vendored objects, their exit status and `dg-output` patterns, on every leg; the vendored tree against the pinned release plus exactly the listed patches | `tools/ci/libffi-tests.sh` (`platforms.yaml`), `tools/verify-vendor` (`vendor.yaml`) |
| Vendored libffi, closures | libffi's own `libffi.closures` programs (the C ones) against the vendored objects, their exit status and `dg-output` patterns, on every leg; a program whose `dg-do` target excludes the leg is skipped and counted, as DejaGnu would | `tools/ci/libffi-tests.sh` (`platforms.yaml`) |
| Compiled code against CRAN's rules | the shared object exports `R_init_zuffi` alone, and links no `abort`, `exit` or standard-stream symbol (`nm`; `objdump -p` on Windows) | `test-symbols.R`, `tools/ci/platform.sh` |
| Struct layout | `ffi_sizeof()`, alignment and `ffi_offsetof()` (nested and indexed members too) against a table the leg's compiler emitted at build time, for padded, packed, `#pragma pack`, aligned, union, array and generated structs; zuffi's layout against libffi's before a struct goes by value; members written in R read by the fixture in C and the other way | `test-layout.R`, `test-cdef-layout.R`, `test-abi.R`, `test-pointers.R` |
| Strings from C | `ffi_string()` on the fixture's known bytes, on seeded random bytes and on UTF-8's edge cases against `validUTF8()`, `iconv(from = "latin1")` and the raw bytes read back | `test-strings.R` |
| C declaration text | round trip: declarations printed from the type table parse back to the same table (every layout, value and reason compared), over the fixture, the fuzz corpus and every fuzz input; a failed parse leaves the table byte-for-byte as it was; the same header read twice gives the same table; parsed sizes, alignments, offsets (through anonymous members, 2-D arrays and flexible arrays) and `sizeof`/`_Alignof`/cast constants against the table the leg's compiler emitted from the same text; the whole fixture declared from the header its compiler checked | `test-cdef.R`, `test-cdef-layout.R`, `test-cdef-errors.R`, `test-incomplete.R`, `test-enum.R`, `tools/fuzz/harness.c` (`fuzz.yaml`), `tools/ctest/cdef_test.c` (`platform.sh`, `mutation.yaml`) |
| Headers (`ffi_include()`) | every struct's and union's size, alignment and member offsets from `zstd.h`, `sqlite3.h` and `uv.h` (upstream releases, with the system headers each reaches), from packed, aligned and `#pragma pack` headers and from fixed-type enums, against a program the leg's compiler builds from the same header; every constant bound from a header against the value the compiler prints for it (integers, the bits of doubles, string bytes), and every macro skipped refused by the compiler as an arithmetic constant initializer; `ZSTD_compress()` through annotations, decompressed by `ZSTD_decompress()` and by R's own `memDecompress()` and checked against the frame format's magic number and content size (RFC 8878), on the Linux legs at least; zstd.h's API functions against the header's own `ZSTDLIB_API` lines. A header's string constant, a non-ASCII `defines` value and Latin-1 `ffi_cdef()` text: the bytes bound, in a child R under `LC_ALL=C`, against the UTF-8 bytes written; a header that is not UTF-8 refused in the session's locale and in C (#75). The `c2mir` type table against the `cc -E` one waits with the `c2mir` route (roadmap, After 0.1.0) | `test-include.R`, `test-include-constants.R`, `tools/ci/platform.sh` (`ZUFFI_REQUIRE_LIBZSTD=1` on Linux) |
| UniFFI wire format, read | values lifted from byte strings written by hand from UniFFI's format table (every type of design §7.3, nested, at each scalar's limits), through the mock scaffolding; malformed bytes (short, trailing, bad tags, negative lengths, unknown variants) refused as `wire` with every buffer freed; the fixture crate's values (`make_*`) against what its Rust source builds | `test-uniffi-wire.R`, `test-uniffi-fixture.R` |
| UniFFI wire format, emitted | the bytes the mock scaffolding received against byte strings written by hand, for every type of design §7.3, a character vector with a class (as a string, an option, a sequence, a map value and an enum's name) the same bytes as without it (#51); the fixture crate's Rust side returning, as text, what it received (floats as the hex of their bits, maps sorted) | `test-uniffi-wire.R`, `test-uniffi-fixture.R` |
| UniFFI bindings against the library | contract version 32 and 34 refused and 33 read, from the library and from the bindings; a crate defined by a UDL file (`tools/uniffi-udl-fixture`: functions, a dictionary, enums with and without data, a flat error, an interface with two constructors) called through its generated bindings, each result against what its Rust source does with the arguments, its bindings generated again on each platform leg; a checksum the mock changes, and the fixture crate built with another signature, refused naming the function through `uniffi_load()`; each scaffolding declaration against the signature its description needs. Generated bindings: the fixture crate's, written by `uniffi-bindgen-r` at the pinned commit, were compared with Stage 5's hand-written ones (whose declarations and checksums came from UniFFI's Swift header) on every function's declaration, type descriptions and checksums before replacing them; every fixture test passes on them unchanged; the generator run again on each platform leg gives the same file; the generator's own snapshot tests over the same crate on Linux, macOS and Windows | `test-uniffi-wire.R`, `test-uniffi-fixture.R`, `test-uniffi-load.R`, `test-uniffi-udl.R`; `tests/snapshots.rs` in `pedrobtz/uniffi-bindgen-r` |
| Strings, 128-bit out-buffers and `ffi_inout()` paths native coverage never reached (#41) | a string in the session's encoding: R's own `iconv()` from that encoding, its bytes hashed by the fixture called directly, in this session and in child R processes in a Latin-1 locale (required on Linux, `ZUFFI_REQUIRE_LATIN1=1`) and an EUC-JP one, where a byte `iconv()` refuses is refused without calling the fixture; `__int128` and `unsigned __int128` out-buffers: the bytes the fixture writes, called directly, read by zuint's `zu_from_storage()`, the limits against C's decimal values, and zuint's NA at elements 1, 2 and n refused naming the element; `ffi_inout()`: `NULL` reaching C as address 0 and coming back `NULL`, and a vector of another R type converted into the buffer and read back as the fixture filled it; a callback with no continuation token left (nested through free functions) returning its default to the fixture, the fixture's frame counters balanced, and the call raising `zuffi_callback_error` after it returned | `test-exact.R`, `test-buffers.R`, `test-callback-unwind.R` |
| Buffers with a direction (#69, #70) | an `ffi_out()` buffer of structs or of pointers (`int **`, `void **`) read element by element against the fixture's own record of what it wrote, with the count it wrote; the address of an over-aligned struct buffer as the fixture received it; the length the fixture received (`fx_last_n()`) for an `ffi_in(len)` and `ffi_inout(len)` buffer given as a vector and as a `zuffi_ptr` to the same elements, bytes for `void *`, and a pointer of unknown size or another element type refused without calling the fixture | `test-buffers.R` |
| C constant expressions with floating operands, float casts and enum redeclarations (#42) | each `#define` against the value the leg's compiler prints for it, bit for bit: arithmetic and comparison with `double` operands, `float` arithmetic in `float` (C11 6.3.1.8, `FLT_EVAL_METHOD` 0), casts of floating values to `float` (`FLT_MAX` straddled, infinities) and to integer types at their limits; `%`, `<<`, `>>`, `&`, `\|`, `^`, `~` on a floating operand refused as the compiler refuses them; a cast C leaves undefined (C11 6.3.1.4, 6.3.1.5) refused; an enum or unsupported type (vector, `mode`, `_Complex`, `_Atomic`, `__builtin_va_list`) declared again accepted or refused as the compiler does, with the table unchanged after a refusal, and an anonymous enum declared again the same table (design §4.2); a parameter with `vector_size` or `mode` declared, listed with its reason and refused at the call (D12); the inputs in `tools/fuzz/corpus` | `test-cdef-expr.R`, `test-cdef-errors.R`, `test-incomplete.R`, `tools/ctest/cdef_test.c` |
| Callbacks | `qsort` with an R comparator against `order()` (doubles, and records by key); every integer type: the values the callback received and what the fixture received back (folded in C) against `fx_<id>_xor()` called directly by the leg's compiler; floats, strings (the fixture's hash of the bytes it received; a result or `default` that is not valid text refused as the same string as an argument is, in the session's locale and in C, #75), pointers (addresses), structs and enums both ways; the fixture's frame counters (entered, returned) and its log of what each callback returned show no R jump (error, interrupt, a real SIGINT in a child, restart, continuation, `return()`, `warn = 2`, nested) crossed its frames and later callbacks returned `default`; a callback on a second fixture thread returns `default` without running R, and the next call raises `zuffi_thread_error` (`threadcheck` in `native-checks.yaml` ends the process on any R API call from that thread) | `test-callback.R`, `test-callback-unwind.R`, `test-callback-thread.R` |
| A real library never built for R (radare2's `libr_core`) | `r_core_cmd_str()` answers against what radare2's own commands print (`?e`, the binary's path in `ij`); each owned result freed by `free()` and the core by `r_core_free()`; installed and required on the Linux x86-64 platform leg (`ZUFFI_REQUIRE_RADARE2=1`, #81), skipped elsewhere | `test-radare2.R` (`platforms.yaml`) |
<!-- markdownlint-enable MD013 -->

## Objects

One row per object that outlives the call that made it. "Sequences" is
the test of its out-of-order use (abort then read, use after end, use
after free). The guard columns name the test, or say why the guard
cannot apply.

<!-- markdownlint-disable MD013 -->
| Object | Sequences | Fork | Unwind | Owner |
| --- | --- | --- | --- | --- |
| Library handle (`ffi_dlopen()`) | `test-dlopen.R` (close, then call, look up, declare and close again; closed by default with the library still loaded, as the system loader sees it, and reopened as the same mapping; closed with `unload = TRUE` and unloaded, unless another handle kept it; reopened after its file was replaced or touched, refused); `test-ownership.R` (close under an owned pointer refused, then freed and closed); `test-dlopen.R` (closed with `unload = TRUE` from a callback, directly or through a free function, while the call into the library is on the stack: refused as `busy`, then unloaded once it returned, #72); `test-uniffi-load.R` (a `uniffi_load()` that fails after opening gives the library back whatever `unload` says, as the system loader sees it, also when its bindings made an object first; a kept crate reloaded and checked again); `test-include.R` (an `ffi_include()` given a path that fails to preprocess, parse or bind gives the library back, as the system loader sees it; a handle the caller gave stays open, #58) | n/a: the handle has no finaliser and the collector never closes it (D11), so a child has nothing to release | n/a: opening and closing are single C calls that hold nothing across an R jump | `test-ownership.R` (the library outlives its handle while an owned pointer needs it; zuffi's own object stays loaded while one is alive); `test-dlopen.R` (a thread of the library that runs on after `ffi_close()`, its count still rising, D16) |
| `zuffi_ptr` | `test-ownership.R` (free twice, use after free, pointers derived from a freed one, own twice, collected then counted, a restored pointer), `test-pointers.R` (wrong tags) | `test-ownership.R` (a forked child frees nothing, the parent frees once; finalisers do not run at exit) | `test-ownership.R` (an `ffi_owned()` result is owned before a later conversion fails; an error after the call leaves it to its finaliser) | `test-ownership.R` (the free function's library is kept reachable and open; the fixture's counter shows each block freed once by its own function) |
| Type table (per handle, `ffi_cdef()`) | `test-cdef-errors.R` (an error part way, in the text or while binding, then the handle used as before; a table restored from a saved session refused), `test-cdef.R` (a header read twice, a function declared again) | n/a: its finaliser frees process memory only, which a child's copy holds apart from the parent's | `test-cdef-errors.R` (the parser reads into a copy owned by an external pointer before anything can raise, and R binds through a journal undone on error) | n/a: the handle holds it, and it refers to no library memory |
| Callback (`ffi_callback()`) | `test-callback.R` (freed, then called, cast and freed again; freed while running is `busy`; owned refused; restored from a saved session; collected when untied; tied, dropped and collected, then called by the fixture; tied, dropped, its library closed by default and collected, then called by the fixture through a new handle after new closures were made, and freed; closed with `unload = TRUE` while another handle keeps the library loaded, the same; closed with `unload = TRUE` and unloaded, as the system loader sees it, released (#57); closure allocation failing, then calls still work) | `test-callback.R` (a forked child calls the parent's callback and collects its copy; the parent's still works) | `test-callback-unwind.R` (every jump held until the call returns, checked by the fixture's frame counters; an owned result of a failed call freed; a failure outside any call becomes a warning or is dropped, and returns `default`, also from a free function or a UniFFI helper called inside another callback, which leaves that call's result and log exact, #71) | `test-callback.R` (a callback made with `lib` is preserved while its library stays loaded, past `ffi_close()`, and released only by a close that unloads it or by `ffi_free()`, counted by the live-object counter that keeps zuffi's object loaded, #57) |
| UniFFI object handle | `test-uniffi-objects.R` (method and pass after free, free twice, wrong type, a restored object, collected once, a failed constructor; the mock's reference count unchanged after 10^5 calls), `test-uniffi-fixture.R` (Rust's `Arc::strong_count()` 2 during a call after 10^5 calls; live counters back to their count) | `test-uniffi-objects.R` (a forked child frees nothing, the parent frees once) | `test-uniffi-objects.R` (a failed clone or allocation releases the clones made; handles in a result that fails to lift part way freed once, wrapped or not) | `test-uniffi-objects.R` (`ffi_close()` busy while an object lives; a closed library refuses its objects) |
| Preprocessed-header cache (`ffi_include()`, one per session) | `test-include.R` (a second include uses it; other `defines` are another entry; an included file that changes is read again; a header created earlier on `include` that shadows the one read, and a changed `CPATH` or `C_INCLUDE_PATH`, read again, #77) | n/a: R memory only, a child's copy apart from the parent's | n/a: an entry is stored only after both preprocessor runs succeed, and a failure stores nothing | n/a: plain R values with no native resource |
<!-- markdownlint-enable MD013 -->

## Limits

One row per limit the package enforces. "Straddled by" is the test of
`limit - 1`, `limit` and `limit + 1` on every path that reaches it.

| Limit | Unit | Straddled by |
| --- | --- | --- |
| Each C integer type's range | the C type's values, as R integers, doubles and zuint values | `test-exact.R` |
| 64-bit results returned as doubles | integer magnitude, either side of 2^53 | `test-exact.R` |
| `float` arguments | magnitude, either side of 2^128 - 2^103, where rounding reaches infinity | `test-exact.R` |
| Arguments in one call | count, 255, fixed and variadic together: `fx_abi_255` (generated by `tools/abi-gen.R`) called with 1 to 255 against the leg's compiler calling it directly; declarations of 254, 255 and 256 fixed arguments callable, callable and not; 254 fixed + 1 variadic called, 255 + 1 refused (#82); a declaration past it is declared and not callable | `test-exact.R`, `test-incomplete.R` |
| Nesting in C declarations | levels of a type, declarator or expression, 256 | `test-cdef-layout.R` |
| Object size in C declarations | bytes, 2^53 - 1, one array and members together | `test-cdef-layout.R` |
| Alignment, packing and vector size | bytes, a power of two up to 2^28 | `test-cdef-layout.R` |
| Enumerators of an enum with a fixed underlying type | the type's range: -129, -128, 127 and 128 for `signed char`; -1, 255 and 256 for `unsigned char` | `test-cdef.R` |
| Integer constants bound as doubles | exact or refused: 2^53, 2^53 + 1, 2^53 + 2, -2^63, 2^63, 2^64 - 2, 2^62 + 1, as `#define`s and enumerators | `test-cdef.R` |
| Type texts R keeps read (`parse_type()`, per session) | texts, 4096: dropped all at once at the 4097th, each read again the same | `test-types.R` |
| Reads through a pointer of known size | bytes, for elements, members, `ffi_string()`'s `n` and its NUL scan | `test-ownership.R`, `test-strings.R` |
| `ffi_new()` alignment | bytes, 4096, a power of two: types aligned to 2048 and 4096 allocated at addresses divisible by it every time, 8192 refused as `range` (#84) | `test-pointers.R` |
| UniFFI lengths (`RustBuffer`, `ForeignBytes`, wire counts) | bytes or elements, 2^31 - 1: owned and borrowed bytes at 2^31 - 2, 2^31 - 1 and 2^31 on Linux legs; claimed lengths at 2^31 - 1 against the bytes that remain | `test-uniffi-wire.R` |

## Error branches no test reaches

The native coverage job (`coverage.yaml`) lists the C error branches no
test takes. Each is reached by a test or has its reason here (#84,
2026-12-23):

- `src/zuffi_call.c`, `zarg_of()` and `zuffi_declare()`'s "malformed
  declaration": `ffi_declare()`, unexported, is their only caller, and
  builds every spec and name vector itself (`spec_of()`), so the shapes
  they check cannot differ.
- `src/zuffi_call.c`, `zuffi_declare()`'s "at most 255 arguments": the
  parser gives such a function its reason first (`zuffi_cdef.c`), and
  `ffi_cdef()` binds it as not callable without declaring it;
  `test-incomplete.R` and `test-exact.R` reach that reason.
- `src/zuffi_call.c`, `do_call()`'s "must be a raw vector, a zuffi_ptr
  or NULL": the check before `same_layout()` refuses every vector given
  for a pointee with no R vector form but a raw one for a one-byte
  pointee, which `same_layout()` takes, so this is a backstop. The check
  before it is reached (`test-buffers.R`, #84), and removing both turns
  that test red; removing the first alone does not, as this one then
  raises the same class.
- `src/zuffi_callback.c`, `zuffi_callback_tie()`'s "not a callback of
  this session": its callers are `ffi_callback()`, on the callback it
  has just made, and `ffi_close()`, on the callbacks the open handle
  holds, which were made in this session.
- `src/zuffi_uniffi.c`, `lower()`'s "is only an argument": borrowed
  bytes are the one kind `lower()` does not take, and they reach it only
  inside another type, which `type_node()` refuses when the type is
  described (`test-uniffi-wire.R`); as an argument they are passed by
  `zuffi_uniffi_call()` itself.

`src/zuffi_ptr.c`'s alignment limit in `zuffi_ptr_new()` and
`src/zuffi_lib.c`'s "not a zuffi library handle" are reached
(`test-pointers.R`, `test-dlopen.R`, #84), each seen red by a hand
mutant (the limit at 8192, the class changed).
