typedef struct named_s { double d; } named_t __attribute__((aligned(32)));
typedef struct { void *p[13]; } ub_t __attribute__((__aligned__));
typedef double low_t __attribute__((aligned(2)));
typedef struct big_s { double d[4]; } big_t __attribute__((aligned(32)));
typedef big_t big_arr[3];
typedef low_t low_arr[5];
struct holds { char c; named_t n; ub_t u; big_t b[2]; low_t l; };
enum { AL = _Alignof(named_t), SZ = sizeof(named_t) };
named_t bad[2];
