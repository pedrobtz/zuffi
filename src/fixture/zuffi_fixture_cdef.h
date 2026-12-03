/* The fixture's functions, in plain C that ffi_cdef() reads: the
   declarations of zuffi_fixture.h without its macros. zuffi_test.c
   includes this file after zuffi_fixture.h, so this compiler checks that
   every declaration here is the same function as the fixture's. The types
   come from zuffi_fixture_types.h and zuffi_abi_types.h. */
int8_t fx_int8_t_xor(int8_t a, int8_t b);
int16_t fx_int16_t_xor(int16_t a, int16_t b);
int32_t fx_int32_t_xor(int32_t a, int32_t b);
int64_t fx_int64_t_xor(int64_t a, int64_t b);
uint8_t fx_uint8_t_xor(uint8_t a, uint8_t b);
uint16_t fx_uint16_t_xor(uint16_t a, uint16_t b);
uint32_t fx_uint32_t_xor(uint32_t a, uint32_t b);
uint64_t fx_uint64_t_xor(uint64_t a, uint64_t b);
char fx_char_xor(char a, char b);
signed char fx_schar_xor(signed char a, signed char b);
unsigned char fx_uchar_xor(unsigned char a, unsigned char b);
short fx_short_xor(short a, short b);
unsigned short fx_ushort_xor(unsigned short a, unsigned short b);
int fx_int_xor(int a, int b);
unsigned int fx_uint_xor(unsigned int a, unsigned int b);
long fx_long_xor(long a, long b);
unsigned long fx_ulong_xor(unsigned long a, unsigned long b);
long long fx_llong_xor(long long a, long long b);
unsigned long long fx_ullong_xor(unsigned long long a, unsigned long long b);
size_t fx_size_t_xor(size_t a, size_t b);
ptrdiff_t fx_ptrdiff_t_xor(ptrdiff_t a, ptrdiff_t b);
intptr_t fx_intptr_t_xor(intptr_t a, intptr_t b);
uintptr_t fx_uintptr_t_xor(uintptr_t a, uintptr_t b);
__extension__ __int128 fx_int128_xor(__int128 a, __int128 b);
__extension__ unsigned __int128 fx_uint128_xor(unsigned __int128 a, unsigned __int128 b);

int fx_call_count(void);
float fx_float_mix(float a, float b);
double fx_double_mix(double a, double b);
bool fx_bool_xor(bool a, bool b);
bool fx_bool_not(bool a);
double fx_twice(double x);
void fx_remember(int x);
int fx_remembered(void);
int fx_sum3(int a, int b, int c);
const char *fx_string(int which);
uint32_t fx_hash(const char *s);
const char *fx_format(const char *fmt, ...);
int fx_set_errno(int value);
int fx_set_last_error(unsigned int value); /* Windows only */

uintptr_t fx_addr(const void *p);
double fx_sum_double(const double *x, size_t n);
double fx_sum_int(const int *x, size_t n);
int64_t fx_sum_int64(const int64_t *x, size_t n);
size_t fx_sum_bytes(const uint8_t *x, size_t n);
void fx_fill_int(int *out, int n);
void fx_fill_double(double *out, int n);
size_t fx_fill_bytes(void *out, size_t n);
void fx_scale(double *x, size_t n, double k);
int fx_pt_sum(fx_pt p);
fx_pt fx_pt_make(int x, int y);
int fx_pt_sum_ptr(const fx_pt *p);
void fx_pt_move(fx_pt *p, int dx, int dy);
double fx_padded_sum(fx_padded p);
double fx_union_d(fx_union u);
int fx_packed_i(fx_packed p);
int fx_misc_bool(fx_misc m);
int fx_pt_array_sum(const fx_pt_array *a);
char *fx_bytes(int which);

void *fx_alloc(size_t n);
void fx_free(void *p);
int fx_live(void);
int fx_freed(void);
fx_obj *fx_obj_new(int v);
int fx_obj_value(const fx_obj *o);
void fx_obj_free(fx_obj *o);
fx_obj *fx_obj_new_fill(int v, int *out, int n);
int fx_two_args(void *a, void *b);
void fx_mark_path(const char *path);
void fx_free_marked(void *p);

enum fx_flags fx_flags_or(enum fx_flags a, enum fx_flags b);
enum fx_color fx_color_next(enum fx_color c);
enum fx_small fx_small_twice(enum fx_small s);
int fx_anon_sum(const struct fx_anon *a);
double fx_flex_sum(const struct fx_flex *f);
