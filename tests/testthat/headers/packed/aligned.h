/* `aligned` behind __GNUC__ (design §4.3, Q7). */
#ifdef __GNUC__
#define ZP_ALIGNED(n) __attribute__((aligned(n)))
#else
#define ZP_ALIGNED(n)
#endif
struct ZP_ALIGNED(32) zp_aligned { char c; };
struct zp_aligned_member { char c; int i ZP_ALIGNED(16); char d; };
struct zp_holds_aligned { char c; struct zp_aligned a; };
