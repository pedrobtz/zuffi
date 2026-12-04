/* The fixture's types, in plain C with no macro and no #include, so that
   this compiler (through zuffi_fixture.h) and zuffi's ffi_cdef() read the
   same text (tests/testthat/helper-fixture.R). The layout table in
   zuffi_fixture.c is the compiler's answer for each (design §8). */

/* Padding, nesting, arrays, packed, #pragma pack, aligned and unions
   (Stage 3, test-layout.R). */
typedef struct fx_pt { int x, y; } fx_pt;
typedef struct fx_padded { char c; double d; short s; } fx_padded;
typedef struct fx_nested { char c; fx_padded p; int a[3]; } fx_nested;
typedef struct __attribute__((packed)) fx_packed { char c; int i; double d; } fx_packed;
#pragma pack(push, 2)
typedef struct fx_pack2 { char c; int i; double d; } fx_pack2;
#pragma pack(pop)
typedef struct __attribute__((aligned(16))) fx_aligned { int x; } fx_aligned;
typedef struct fx_has_aligned { char c; fx_aligned a; char d; } fx_has_aligned;
typedef union fx_union { char c; double d; int a[3]; } fx_union;
typedef struct fx_with_union { short s; fx_union u; char tail; } fx_with_union;
typedef struct fx_misc { bool b; long double ld; char *p; const char *s; } fx_misc;
typedef struct fx_bytes7 { uint8_t bytes[7]; } fx_bytes7;
typedef struct fx_pt_array { fx_pt pts[3]; long long n; } fx_pt_array;
typedef struct fx_obj fx_obj; /* opaque */

/* What only the parser declares (Stage 4, test-cdef-layout.R): members
   aligned, packed and capped by #pragma pack; _Alignas; an aligned
   typedef; a flexible array; anonymous members; enums of each size;
   function pointers; two-dimensional arrays; an anonymous struct named by
   a typedef. */
struct fx_member_aligned { char c; int x __attribute__((aligned(8))); char d; };
struct __attribute__((packed)) fx_packed_aligned { char c; int x __attribute__((aligned(4))); char d; };
#pragma pack(push, 2)
struct fx_pack_capped { char c; int x __attribute__((aligned(8))); };
#pragma pack(pop)
#pragma pack(4)
struct fx_pack4 { char c; double d; long long ll; };
#pragma pack()
struct fx_alignas { char c; _Alignas(16) int x; };
typedef int fx_aligned_int __attribute__((aligned(8)));
struct fx_with_aligned_int { char c; fx_aligned_int x; };
struct fx_flex { char n; double data[]; };
struct fx_anon {
  int tag;
  union { int i; double d; };
  struct { char a, b; } pair;
  struct { short s1, s2; };
};
enum fx_color { FX_RED, FX_GREEN = 4, FX_BLUE };
enum fx_flags { FX_F_A = 1, FX_F_B = 2, FX_F_C = 4, FX_F_AB = FX_F_A | FX_F_B };
enum __attribute__((packed)) fx_small { FX_S_A = 1, FX_S_B = 300 };
enum fx_neg { FX_NEG = -1, FX_BIG = 0x7fffffff };
struct fx_with_enum { char c; enum fx_small s; enum fx_color col; };
struct fx_fnptr { int (*cb)(int, void *); void *ctx; char c; };
struct fx_arr2d { short m[2][3]; char tail; };
typedef struct { unsigned char r, g, b; } fx_rgb;
struct fx_rgb_line { fx_rgb px[3]; int (*filter[2])(fx_rgb); };
struct fx_bits { int a : 3; int b : 5; };
/* Typedefs with an alignment of their own (#33), which C's _Alignof
   counts and sizeof does not: raised on a struct by aligned(32) and by a
   bare __aligned__, lowered on a typedef by aligned(2) (GCC's rule for
   typedefs), and an array of one whose size is a multiple of it. */
typedef struct fx_named_s { double d; } fx_named_al __attribute__((aligned(32)));
typedef struct { void *p[13]; } fx_bare_al __attribute__((__aligned__));
typedef double fx_low_al __attribute__((aligned(2)));
typedef struct fx_big_s { double d[4]; } fx_big_al __attribute__((aligned(32)));
typedef fx_big_al fx_big_al_arr[3];
struct fx_holds_al { char c; fx_named_al n; char c2; fx_bare_al u; fx_big_al b[2]; char c3; fx_low_al l; };
enum fx_sizes {
  FX_SZ_PADDED = sizeof(fx_padded),
  FX_SZ_NESTED = sizeof(struct fx_nested) * 2 + 1,
  FX_AL_ALIGNED = _Alignof(fx_aligned),
  FX_SZ_FLEX = sizeof(struct fx_flex),
  FX_SZ_CAST = (unsigned char)300 + (int)(sizeof(long) << 2)
};
