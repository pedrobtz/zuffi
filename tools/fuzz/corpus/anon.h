struct u { union { int i; float f; }; struct { char a, b; }; int tail; };
typedef struct { int x; } anon_t;
typedef enum { NA, NB } anon_e;
enum { LONE = 7 };
_Static_assert(sizeof(struct u) == 12, "u");
extern int var;
static const int k = 3;
int s __asm__("_real_s")(void);
int real(void) __asm__("_real");
