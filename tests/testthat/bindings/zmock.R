# Bindings for the mock scaffolding in the fixture library (namespace
# `zmock`, src/fixture/zuffi_uniffi_mock.c), written by hand in the form
# uniffi-bindgen-r generates, for test-uniffi-load.R: uniffi_load() is then
# tested on every leg, without cargo. Evaluated by uniffi_load() in an
# environment enclosed by zuffi's namespace, with the library in `.lib`.

ffi_cdef(.lib, uniffi_core_types)
ffi_cdef(.lib, "
  int32_t uniffi_zmock_fn_func_scalar_i32(int32_t x, RustCallStatus *out_status);
")

.crate <- uniffi_crate(.lib, "zmock", contract = 33L, checksums = c(
  func_take = 4242L,
  func_give = 1111L
))

scalar_i32 <- uniffi_fn(
  .crate, "uniffi_zmock_fn_func_scalar_i32",
  args = c(x = "i32"), ret = "i32", name = "scalar_i32"
)
