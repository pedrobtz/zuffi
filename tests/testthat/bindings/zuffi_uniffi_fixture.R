# Bindings for the UniFFI fixture crate (tools/uniffi-fixture), written by
# hand for roadmap Stage 5; Stage 6's uniffi-bindgen-r generates them. The
# declarations are those of the C header UniFFI 0.33's Swift generator
# writes for the crate; the descriptions follow tools/uniffi-fixture/src/
# lib.rs; the checksums are the values the Swift bindings check at load.
#
# Evaluated in an environment whose enclosure is zuffi's namespace, with the
# library handle in `.lib` (helper-uniffi.R).

ns <- "zuffi_uniffi_fixture"

ffi_cdef(.lib, uniffi_core_types)
ffi_cdef(.lib, "
  uint64_t uniffi_zuffi_uniffi_fixture_fn_clone_counter(uint64_t handle, RustCallStatus *out_status);
  void uniffi_zuffi_uniffi_fixture_fn_free_counter(uint64_t handle, RustCallStatus *out_status);
  uint64_t uniffi_zuffi_uniffi_fixture_fn_constructor_counter_new(int64_t start, RustCallStatus *out_status);
  uint64_t uniffi_zuffi_uniffi_fixture_fn_constructor_counter_parse(RustBuffer s, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_method_counter_add_from(uint64_t ptr, uint64_t other, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_method_counter_get(uint64_t ptr, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_method_counter_increment(uint64_t ptr, int64_t by, RustCallStatus *out_status);
  uint64_t uniffi_zuffi_uniffi_fixture_fn_method_counter_split(uint64_t ptr, RustCallStatus *out_status);
  uint64_t uniffi_zuffi_uniffi_fixture_fn_method_counter_strong_count(uint64_t ptr, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_borrowed_hex(ForeignBytes b, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_bytes_hex(RustBuffer b, RustCallStatus *out_status);
  int32_t uniffi_zuffi_uniffi_fixture_fn_func_checked_div(int32_t a, int32_t b, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_color_text(RustBuffer c, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_func_counter_sum(RustBuffer cs, RustCallStatus *out_status);
  int8_t uniffi_zuffi_uniffi_fixture_fn_func_echo_bool(int8_t x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_bytes(RustBuffer b, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_color(RustBuffer c, RustCallStatus *out_status);
  float uniffi_zuffi_uniffi_fixture_fn_func_echo_f32(float x, RustCallStatus *out_status);
  double uniffi_zuffi_uniffi_fixture_fn_func_echo_f64(double x, RustCallStatus *out_status);
  int16_t uniffi_zuffi_uniffi_fixture_fn_func_echo_i16(int16_t x, RustCallStatus *out_status);
  int32_t uniffi_zuffi_uniffi_fixture_fn_func_echo_i32(int32_t x, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_func_echo_i64(int64_t x, RustCallStatus *out_status);
  int8_t uniffi_zuffi_uniffi_fixture_fn_func_echo_i8(int8_t x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_map(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_map_points(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_nested(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_opt_i32(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_opt_string(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_person(RustBuffer p, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_scalars(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_shape(RustBuffer s, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_string(RustBuffer s, RustCallStatus *out_status);
  uint16_t uniffi_zuffi_uniffi_fixture_fn_func_echo_u16(uint16_t x, RustCallStatus *out_status);
  uint32_t uniffi_zuffi_uniffi_fixture_fn_func_echo_u32(uint32_t x, RustCallStatus *out_status);
  uint64_t uniffi_zuffi_uniffi_fixture_fn_func_echo_u64(uint64_t x, RustCallStatus *out_status);
  uint8_t uniffi_zuffi_uniffi_fixture_fn_func_echo_u8(uint8_t x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_bool(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_f64(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_i32(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_opt(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_string(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_echo_vec_u64(RustBuffer x, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_func_holder_value(RustBuffer h, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_func_live_counters(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_counters(uint32_t n, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_holder(RustBuffer name, int64_t start, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_map(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_person(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_scalars(int8_t max, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_shapes(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_make_string(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_map_text(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_maybe_counter(int8_t make, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_nested_text(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_nul_string(RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_opt_text(RustBuffer x, RustCallStatus *out_status);
  int32_t uniffi_zuffi_uniffi_fixture_fn_func_panics(RustBuffer msg, RustCallStatus *out_status);
  uint8_t uniffi_zuffi_uniffi_fixture_fn_func_parse_u8(RustBuffer s, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_person_text(RustBuffer p, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_scalars_record_text(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_scalars_text(int8_t a, uint8_t b, int16_t c, uint16_t d, int32_t e, uint32_t f, int64_t g, uint64_t h, float i, double j, int8_t k, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_shape_text(RustBuffer s, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_string_bytes(RustBuffer s, RustCallStatus *out_status);
  int64_t uniffi_zuffi_uniffi_fixture_fn_func_sum_i32(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_vec_opt_text(RustBuffer x, RustCallStatus *out_status);
  RustBuffer uniffi_zuffi_uniffi_fixture_fn_func_vec_text(RustBuffer x, RustCallStatus *out_status);
  double uniffi_zuffi_uniffi_fixture_fn_func_warmer(double t, double by, RustCallStatus *out_status);
")

crate <- uniffi_crate(.lib, ns, contract = 33L, checksums = c(
  func_borrowed_hex = 34769L,
  func_bytes_hex = 40990L,
  func_checked_div = 60675L,
  func_color_text = 17912L,
  func_counter_sum = 33089L,
  func_echo_bool = 21529L,
  func_echo_bytes = 16907L,
  func_echo_color = 23012L,
  func_echo_f32 = 63346L,
  func_echo_f64 = 57954L,
  func_echo_i16 = 65526L,
  func_echo_i32 = 6926L,
  func_echo_i64 = 57487L,
  func_echo_i8 = 42090L,
  func_echo_map = 28688L,
  func_echo_map_points = 23631L,
  func_echo_nested = 15700L,
  func_echo_opt_i32 = 7198L,
  func_echo_opt_string = 48046L,
  func_echo_person = 3389L,
  func_echo_scalars = 61001L,
  func_echo_shape = 32389L,
  func_echo_string = 44070L,
  func_echo_u16 = 7121L,
  func_echo_u32 = 57252L,
  func_echo_u64 = 2516L,
  func_echo_u8 = 51094L,
  func_echo_vec_bool = 5023L,
  func_echo_vec_f64 = 1478L,
  func_echo_vec_i32 = 51195L,
  func_echo_vec_opt = 1282L,
  func_echo_vec_string = 36046L,
  func_echo_vec_u64 = 16070L,
  func_holder_value = 54754L,
  func_live_counters = 62116L,
  func_make_counters = 13146L,
  func_make_holder = 4228L,
  func_make_map = 19141L,
  func_make_person = 46149L,
  func_make_scalars = 34566L,
  func_make_shapes = 14830L,
  func_make_string = 7685L,
  func_map_text = 43390L,
  func_maybe_counter = 27299L,
  func_nested_text = 9985L,
  func_nul_string = 17395L,
  func_opt_text = 61591L,
  func_panics = 45510L,
  func_parse_u8 = 3352L,
  func_person_text = 1378L,
  func_scalars_record_text = 17138L,
  func_scalars_text = 4920L,
  func_shape_text = 22610L,
  func_string_bytes = 16955L,
  func_sum_i32 = 46741L,
  func_vec_opt_text = 10880L,
  func_vec_text = 3955L,
  func_warmer = 28792L,
  method_counter_add_from = 65284L,
  method_counter_get = 38141L,
  method_counter_increment = 63388L,
  method_counter_split = 21031L,
  method_counter_strong_count = 32214L,
  constructor_counter_new = 291L,
  constructor_counter_parse = 58112L
))

fn <- function(f, ...) uniffi_fn(crate, paste0("uniffi_", ns, "_fn_func_", f), ..., name = f)

# Types
uniffi_record(crate, "Scalars", c(
  a = "i8", b = "u8", c = "i16", d = "u16", e = "i32", f = "u32", g = "i64",
  h = "u64", i = "f32", j = "f64", k = "bool"
))
uniffi_record(crate, "Point", c(x = "f64", y = "f64"))
uniffi_record(crate, "Person", c(
  name = "string", age = "u8", email = "option<string>",
  tags = "sequence<string>", home = "Point"
))
uniffi_enum(crate, "Color", c("Red", "Green", "Blue"))
uniffi_enum(crate, "Shape", list(
  Circle = c(radius = "f64"), Rect = c(w = "f64", h = "f64"), Empty = NULL
))
uniffi_custom(crate, "Celsius", "f64")
uniffi_error(crate, "MathError", list(DivideByZero = NULL, Overflow = c(a = "i32", b = "i32")))
uniffi_error(crate, "ParseError", c("Empty", "Invalid"), flat = TRUE)
uniffi_object(crate, "Counter",
  clone = paste0("uniffi_", ns, "_fn_clone_counter"),
  free = paste0("uniffi_", ns, "_fn_free_counter")
)
uniffi_record(crate, "Holder", c(name = "string", counter = "Counter"))

# Scalars
for (t in c("i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "f32", "f64", "bool")) {
  assign(paste0("echo_", t), fn(paste0("echo_", t), c(x = t), t))
}
scalars_text <- fn("scalars_text", c(
  a = "i8", b = "u8", c = "i16", d = "u16", e = "i32", f = "u32", g = "i64",
  h = "u64", i = "f32", j = "f64", k = "bool"
), "string")
echo_scalars <- fn("echo_scalars", c(x = "Scalars"), "Scalars")
scalars_record_text <- fn("scalars_record_text", c(x = "Scalars"), "string")
make_scalars <- fn("make_scalars", c(max = "bool"), "Scalars")

# Strings and bytes
echo_string <- fn("echo_string", c(s = "string"), "string")
string_bytes <- fn("string_bytes", c(s = "string"), "bytes")
make_string <- fn("make_string", ret = "string")
nul_string <- fn("nul_string", ret = "string")
echo_bytes <- fn("echo_bytes", c(b = "bytes"), "bytes")
bytes_hex <- fn("bytes_hex", c(b = "bytes"), "string")
borrowed_hex <- fn("borrowed_hex", c(b = "borrowed_bytes"), "string")

# Option, Vec, HashMap
echo_opt_i32 <- fn("echo_opt_i32", c(x = "option<i32>"), "option<i32>")
echo_opt_string <- fn("echo_opt_string", c(x = "option<string>"), "option<string>")
opt_text <- fn("opt_text", c(x = "option<string>"), "string")
echo_vec_i32 <- fn("echo_vec_i32", c(x = "sequence<i32>"), "sequence<i32>")
echo_vec_u64 <- fn("echo_vec_u64", c(x = "sequence<u64>"), "sequence<u64>")
echo_vec_f64 <- fn("echo_vec_f64", c(x = "sequence<f64>"), "sequence<f64>")
echo_vec_bool <- fn("echo_vec_bool", c(x = "sequence<bool>"), "sequence<bool>")
echo_vec_string <- fn("echo_vec_string", c(x = "sequence<string>"), "sequence<string>")
vec_text <- fn("vec_text", c(x = "sequence<string>"), "string")
sum_i32 <- fn("sum_i32", c(x = "sequence<i32>"), "i64")
echo_nested <- fn("echo_nested", c(x = "sequence<sequence<i32>>"), "sequence<sequence<i32>>")
nested_text <- fn("nested_text", c(x = "sequence<sequence<i32>>"), "string")
echo_vec_opt <- fn("echo_vec_opt", c(x = "sequence<option<i32>>"), "sequence<option<i32>>")
vec_opt_text <- fn("vec_opt_text", c(x = "sequence<option<i32>>"), "string")
map_text <- fn("map_text", c(x = "map<string, i32>"), "string")
echo_map <- fn("echo_map", c(x = "map<string, i32>"), "map<string, i32>")
make_map <- fn("make_map", ret = "map<string, i32>")
echo_map_points <- fn("echo_map_points", c(x = "map<string, Point>"), "map<string, Point>")

# Records and enums
echo_person <- fn("echo_person", c(p = "Person"), "Person")
person_text <- fn("person_text", c(p = "Person"), "string")
make_person <- fn("make_person", ret = "Person")
echo_color <- fn("echo_color", c(c = "Color"), "Color")
color_text <- fn("color_text", c(c = "Color"), "string")
echo_shape <- fn("echo_shape", c(s = "Shape"), "Shape")
shape_text <- fn("shape_text", c(s = "Shape"), "string")
make_shapes <- fn("make_shapes", ret = "sequence<Shape>")
warmer <- fn("warmer", c(t = "Celsius", by = "f64"), "Celsius")

# Errors and panics
checked_div <- fn("checked_div", c(a = "i32", b = "i32"), "i32", error = "MathError")
parse_u8 <- fn("parse_u8", c(s = "string"), "u8", error = "ParseError")
panics <- fn("panics", c(msg = "string"), "i32")

# Objects
Counter_new <- uniffi_fn(crate, paste0("uniffi_", ns, "_fn_constructor_counter_new"),
  c(start = "i64"), "Counter", name = "Counter_new"
)
Counter_parse <- uniffi_fn(crate, paste0("uniffi_", ns, "_fn_constructor_counter_parse"),
  c(s = "string"), "Counter", error = "MathError", name = "Counter_parse"
)
method <- function(m, ...) {
  uniffi_method(crate, "Counter", m, paste0("uniffi_", ns, "_fn_method_counter_", m), ...)
}
method("increment", c(by = "i64"), "i64")
method("get", ret = "i64")
method("strong_count", ret = "u64")
method("split", ret = "Counter")
method("add_from", c(other = "Counter"), "i64")
live_counters <- fn("live_counters", ret = "i64")
counter_sum <- fn("counter_sum", c(cs = "sequence<Counter>"), "i64")
make_counters <- fn("make_counters", c(n = "u32"), "sequence<Counter>")
maybe_counter <- fn("maybe_counter", c(make = "bool"), "option<Counter>")
make_holder <- fn("make_holder", c(name = "string", start = "i64"), "Holder")
holder_value <- fn("holder_value", c(h = "Holder"), "i64")

rm(t, fn, method)
