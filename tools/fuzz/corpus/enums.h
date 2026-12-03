enum e { A = 1 << 3, B = A | 2, C = (int)sizeof(long) * 2, D = -1, E = 0x7fffffff };
enum __attribute__((packed)) p { P = 200 };
#define K (A + 3)
#define S "a\tb\x01"
#define F 1.5e3
#define H 0x1.8p1
#define CH 'z'
#define T1 (1 ? 2 : 3)
#define T2 (0 ? 1u : -1)
#define T3 (2 > 1 ? 1.5 : 2)
enum tern { TA = sizeof(int) == 4 ? 7 : 8, TB = (TA > 5) ? TA << 1 : 0 };
