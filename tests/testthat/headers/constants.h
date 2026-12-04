/* Constants for test-include-constants.R: every form of object-like macro
   the probe of design §4.3 meets, evaluable or not. */
#include <limits.h>
#include "constants_inner.h"

struct zc_s { char c; double d; };
enum zc_e { ZC_E1 = 3, ZC_E2 };

#define ZC_INT 42
#define ZC_NEG (-7)
#define ZC_HEX 0x7fffffff
#define ZC_UHEX 0xffffffffu
#define ZC_OCT 0755
#define ZC_BIG 9007199254740993LL
#define ZC_UMAX 18446744073709551615ULL
#define ZC_SHIFT (1u << 31)
#define ZC_EXPR ((ZC_INT * 3 + 1) % 5)
#define ZC_CHAR 'A'
#define ZC_CHARESC '\n'
#define ZC_DBL 0.1
#define ZC_FLT 0.1f
#define ZC_HEXFLT 0x1.8p3
#define ZC_EXP 1e-300
#define ZC_STR "zuffi"
#define ZC_CAT "a" "b" "c"
#define ZC_UTF8 "caf\xc3\xa9"
#define ZC_NUL "a\0b"
#define ZC_SIZEOF sizeof(int)
#define ZC_SIZEOF_T sizeof(struct zc_s)
#define ZC_CAST ((unsigned char)300)
#define ZC_TERN (ZC_INT > 40 ? 1 : 2)
#define ZC_ENUM_REF (ZC_E2 + 1)
#define ZC_TWICE(x) ((x) * 2)
#define ZC_VIA_FN ZC_TWICE(21)
#define ZC_INNER_REF (ZC_INNER * 2)
#define ZC_TYPE unsigned int
#define ZC_EMPTY
#define ZC_CALL zc_fn(1)
#define ZC_DIV0 (1 / 0)
#define ZC_PTR ((void *)0)
#define ZC_UNDEFD 1
#undef ZC_UNDEFD
#ifdef ZC_NOT_DEFINED
#define ZC_INACTIVE 5
#endif
#define ZC_SELF ZC_SELF
#define ZC_LOOP (ZC_LOOP + 1)
#define ZC_FNLIKE ZC_TWICE
#define ZC_GLUE(a, b) a##b
#define ZC_PASTE_BAD ZC_GLUE(/, /)
#define ZC_AFTER_PASTE 5
int zc_fn(int);
