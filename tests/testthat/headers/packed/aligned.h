/* `aligned` behind __GNUC__ (design §4.3, Q7). */
#ifdef __GNUC__
#define ZP_ALIGNED(n) __attribute__((aligned(n)))
#else
#define ZP_ALIGNED(n)
#endif
struct ZP_ALIGNED(32) zp_aligned { char c; };
struct zp_aligned_member { char c; int i ZP_ALIGNED(16); char d; };
struct zp_holds_aligned { char c; struct zp_aligned a; };
/* an `aligned` typedef raises the typedef's alignment, not its struct's
   or its size (glibc's __pthread_unwind_buf_t, bare `__aligned__`) */
#ifdef __GNUC__
typedef struct { void *p[13]; } zp_unwind_t __attribute__((__aligned__));
typedef struct zp_eight { double d; } zp_eight_t __attribute__((aligned(32)));
#endif
/* a member a later macro renames, as <windows.h> does `SetPort` */
struct zp_renamed { char c; int SetThing; };
#define SetThing SetThingA
