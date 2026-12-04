/* `packed` behind __GNUC__, which c2mir does not define unless asked
   (design §4.3, Q7). */
#ifdef __GNUC__
#define ZP_PACKED __attribute__((packed))
#else
#define ZP_PACKED
#endif
struct ZP_PACKED zp_packed { char c; int i; double d; };
struct zp_packed_member { char c; struct zp_packed p; short s; };
typedef struct ZP_PACKED { unsigned char tag; long long v; } zp_packed_t;
