/* A mock UniFFI 0.33 scaffolding, namespace `zmock` (design §8, "UniFFI
   runtime, on CRAN"). It has the functions a UniFFI library exports and
   keeps what it is given, so the tests can compare the bytes zuffi's
   runtime sent with bytes written by hand from UniFFI's format, and hand it
   bytes written the same way to lift. It counts the buffers and object
   references it hands out, so the tests see each released once. Included
   by zuffi_fixture.c into the fixture library only; no R. */

typedef struct {
  uint64_t capacity;
  uint64_t len;
  uint8_t *data;
} zm_buffer;

typedef struct {
  int32_t len;
  const uint8_t *data;
} zm_bytes;

typedef struct {
  int8_t code;
  zm_buffer error_buf;
} zm_status;

static long zm_live_buffers = 0; /* allocated by the mock, not yet freed */
static long zm_freed_buffers = 0;
static uint32_t zm_contract = 33;
static uint16_t zm_checksum = 4242;
static int zm_fail_alloc_in = 0; /* the nth allocation from now fails */
static int zm_fail_clone_in = 0;

/* What the last function was given: its argument's bytes (only the first
   and last 8 of a large one) and their total length. */
#define ZM_KEEP ((uint64_t)1 << 20)
static uint8_t zm_seen_bytes[ZM_KEEP];
static uint64_t zm_seen_total = 0;
static uint64_t zm_seen_kept = 0;

/* What the next function returns, with the status code it sets: bytes
   for the result when the code is 0, for the error buffer otherwise. */
static uint8_t *zm_next = NULL;
static uint64_t zm_next_len = 0;
static int8_t zm_next_code = 0;

static zm_buffer zm_new(const uint8_t *src, uint64_t len) {
  zm_buffer b = {0, 0, NULL};
  b.data = (uint8_t *)malloc(len ? (size_t)len : 1);
  if (!b.data)
    return b;
  if (len && src)
    memcpy(b.data, src, (size_t)len);
  else if (len)
    memset(b.data, 0, (size_t)len);
  b.len = b.capacity = len;
  zm_live_buffers++;
  return b;
}

static void zm_drop(zm_buffer b) {
  if (!b.data)
    return;
  free(b.data);
  zm_live_buffers--;
  zm_freed_buffers++;
}

static void zm_panic(zm_status *st, const char *msg) {
  st->code = 2;
  st->error_buf = zm_new((const uint8_t *)msg, strlen(msg));
}

static void zm_record(const uint8_t *p, uint64_t len) {
  zm_seen_total = len;
  if (len <= ZM_KEEP) {
    zm_seen_kept = len;
    if (len)
      memcpy(zm_seen_bytes, p, (size_t)len);
  } else {
    zm_seen_kept = 16;
    memcpy(zm_seen_bytes, p, 8);
    memcpy(zm_seen_bytes + 8, p + len - 8, 8);
  }
}

/* The status and result the next call gives back. */
static zm_buffer zm_respond(zm_status *st) {
  zm_buffer none = {0, 0, NULL};
  if (zm_next_code == 0)
    return zm_new(zm_next, zm_next_len);
  st->code = zm_next_code;
  if (zm_next_len || zm_next_code == 1)
    st->error_buf = zm_new(zm_next, zm_next_len);
  zm_next_code = 0;
  return none;
}

/* The scaffolding's own functions. */
FX_API uint32_t ffi_zmock_uniffi_contract_version(void) { return zm_contract; }

FX_API zm_buffer ffi_zmock_rustbuffer_alloc(uint64_t size, zm_status *st) {
  zm_buffer none = {0, 0, NULL};
  if (zm_fail_alloc_in > 0 && --zm_fail_alloc_in == 0) {
    zm_panic(st, "the mock refuses this allocation");
    return none;
  }
  zm_buffer b = zm_new(NULL, size);
  if (!b.data)
    zm_panic(st, "out of memory");
  return b;
}

/* A function rustbuffer_free() calls after freeing, as a library's free
   function may call back into its host (#71); NULL for none. */
static int (*zm_free_hook)(int) = NULL;
static int zm_free_hook_last = INT_MIN;

FX_API void ffi_zmock_rustbuffer_free(zm_buffer b, zm_status *st) {
  (void)st;
  zm_drop(b);
  if (zm_free_hook)
    zm_free_hook_last = zm_free_hook(9);
}

FX_API uint16_t uniffi_zmock_checksum_func_take(void) { return zm_checksum; }
FX_API uint16_t uniffi_zmock_checksum_func_give(void) { return 1111; }

/* Takes one buffer, keeps its bytes, frees it as Rust would, and answers
   as zmock_set_next() said. */
FX_API zm_buffer uniffi_zmock_fn_func_take(zm_buffer x, zm_status *st) {
  zm_record(x.data, x.len);
  zm_drop(x);
  return zm_respond(st);
}

/* Two buffers, kept one after the other. */
FX_API zm_buffer uniffi_zmock_fn_func_take2(zm_buffer x, zm_buffer y, zm_status *st) {
  uint64_t n = x.len + y.len;
  uint8_t *both = (uint8_t *)malloc(n ? (size_t)n : 1);
  if (both) {
    if (x.len)
      memcpy(both, x.data, (size_t)x.len);
    if (y.len)
      memcpy(both + x.len, y.data, (size_t)y.len);
    zm_record(both, n);
    free(both);
  }
  zm_drop(x);
  zm_drop(y);
  return zm_respond(st);
}

/* Returns what zmock_set_next() gave it. */
FX_API zm_buffer uniffi_zmock_fn_func_give(zm_status *st) { return zm_respond(st); }

/* Void: takes a buffer and returns nothing (or the next status). */
FX_API void uniffi_zmock_fn_func_take_void(zm_buffer x, zm_status *st) {
  zm_buffer r = uniffi_zmock_fn_func_take(x, st);
  zm_drop(r);
}

/* Borrowed bytes: the pointer and length, read in place. */
FX_API uint64_t uniffi_zmock_fn_func_borrow(zm_bytes b, zm_status *st) {
  if (b.len < 0 || (b.len > 0 && !b.data)) {
    zm_panic(st, "bad ForeignBytes");
    return 0;
  }
  zm_record(b.data, (uint64_t)b.len);
  return (uint64_t)b.len;
}

/* Each scalar FFI type, kept as its bytes in host order, and returned. */
#define ZM_SCALAR(id, type)                                                    \
  FX_API type uniffi_zmock_fn_func_scalar_##id(type x, zm_status *st) {        \
    zm_record((const uint8_t *)&x, sizeof x);                                  \
    if (zm_next_code) {                                                        \
      zm_buffer r = zm_respond(st);                                            \
      zm_drop(r);                                                              \
    }                                                                          \
    return x;                                                                  \
  }
ZM_SCALAR(i8, int8_t)
ZM_SCALAR(u8, uint8_t)
ZM_SCALAR(i16, int16_t)
ZM_SCALAR(u16, uint16_t)
ZM_SCALAR(i32, int32_t)
ZM_SCALAR(u32, uint32_t)
ZM_SCALAR(i64, int64_t)
ZM_SCALAR(u64, uint64_t)
ZM_SCALAR(f32, float)
ZM_SCALAR(f64, double)
#undef ZM_SCALAR

/* A scalar result whose bits the test set: the first bytes of the next
   buffer, in host order. */
#define ZM_GIVE(id, type)                                                      \
  FX_API type uniffi_zmock_fn_func_give_##id(zm_status *st) {                  \
    type x;                                                                    \
    memset(&x, 0, sizeof x);                                                   \
    if (zm_next && zm_next_len >= sizeof x)                                    \
      memcpy(&x, zm_next, sizeof x);                                           \
    (void)st;                                                                  \
    return x;                                                                  \
  }
ZM_GIVE(i8, int8_t)
ZM_GIVE(u8, uint8_t)
ZM_GIVE(i16, int16_t)
ZM_GIVE(u16, uint16_t)
ZM_GIVE(i32, int32_t)
ZM_GIVE(u32, uint32_t)
ZM_GIVE(i64, int64_t)
ZM_GIVE(u64, uint64_t)
ZM_GIVE(f32, float)
ZM_GIVE(f64, double)
#undef ZM_GIVE

/* Objects: `thing`s in 16 slots, each with a reference count. Handles are
   above 2^53, so a handle held as a double would come back wrong. */
#define ZM_SLOTS 16
#define ZM_BASE UINT64_C(0xF00D000000000000)
static int zm_refs[ZM_SLOTS];
static long zm_clones = 0;
static long zm_frees = 0;

static int zm_slot(uint64_t h) {
  if ((h & ~UINT64_C(0xFF0)) != ZM_BASE)
    return -1;
  int s = (int)((h >> 4) & 0xFF);
  return s < ZM_SLOTS && zm_refs[s] > 0 ? s : -1;
}

static uint64_t zmock_handle(int32_t slot) { return ZM_BASE | ((uint64_t)slot << 4); }

FX_API uint64_t uniffi_zmock_fn_constructor_thing_new(int32_t slot, zm_status *st) {
  if (slot < 0 || slot >= ZM_SLOTS || zm_refs[slot] > 0) {
    zm_panic(st, "no free slot");
    return 0;
  }
  zm_refs[slot] = 1;
  return zmock_handle(slot);
}

FX_API uint64_t uniffi_zmock_fn_clone_thing(uint64_t h, zm_status *st) {
  int s = zm_slot(h);
  if (s < 0 || (zm_fail_clone_in > 0 && --zm_fail_clone_in == 0)) {
    zm_panic(st, s < 0 ? "clone of a bad handle" : "the mock refuses this clone");
    return 0;
  }
  zm_refs[s]++;
  zm_clones++;
  return h;
}

FX_API void uniffi_zmock_fn_free_thing(uint64_t h, zm_status *st) {
  int s = zm_slot(h);
  if (s < 0) {
    zm_panic(st, "free of a bad handle");
    return;
  }
  zm_refs[s]--;
  zm_frees++;
}

/* A method: consumes the clone it is given, as Rust does. */
FX_API int32_t uniffi_zmock_fn_method_thing_slot(uint64_t h, zm_status *st) {
  int s = zm_slot(h);
  if (s < 0) {
    zm_panic(st, "method on a bad handle");
    return -1;
  }
  zm_refs[s]--;
  return s;
}

/* Test controls, called through ffi_cdef() as plain C. */
FX_API void zmock_set_next(const uint8_t *data, int32_t len, int8_t code) {
  free(zm_next);
  zm_next = NULL;
  zm_next_len = 0;
  if (len > 0) {
    zm_next = (uint8_t *)malloc((size_t)len);
    if (zm_next) {
      memcpy(zm_next, data, (size_t)len);
      zm_next_len = (uint64_t)len;
    }
  }
  zm_next_code = code;
}

FX_API double zmock_seen_total(void) { return (double)zm_seen_total; }
FX_API int32_t zmock_seen_kept(void) { return (int32_t)zm_seen_kept; }
FX_API void zmock_seen(uint8_t *out) { memcpy(out, zm_seen_bytes, (size_t)zm_seen_kept); }
FX_API int32_t zmock_live_buffers(void) { return (int32_t)zm_live_buffers; }
FX_API int32_t zmock_freed_buffers(void) { return (int32_t)zm_freed_buffers; }
FX_API void zmock_set_contract(uint32_t v) { zm_contract = v; }
FX_API void zmock_set_checksum(uint16_t v) { zm_checksum = v; }
FX_API void zmock_fail_alloc(int32_t n) { zm_fail_alloc_in = n; }
FX_API void zmock_fail_clone(int32_t n) { zm_fail_clone_in = n; }
FX_API void zmock_set_free_hook(int (*f)(int)) { zm_free_hook = f; }
FX_API int32_t zmock_free_hook_last(void) { return zm_free_hook_last; }
FX_API int32_t zmock_refs(int32_t slot) { return slot >= 0 && slot < ZM_SLOTS ? zm_refs[slot] : -1; }
FX_API int32_t zmock_clones(void) { return (int32_t)zm_clones; }
FX_API int32_t zmock_frees(void) { return (int32_t)zm_frees; }
/* A reference to a thing made outside a call, for bytes that carry its
   handle, F0 0D 00 00 00 00 0s s0 for slot s. */
FX_API void zmock_make(int32_t slot) {
  if (slot >= 0 && slot < ZM_SLOTS)
    zm_refs[slot]++;
}
