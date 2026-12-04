/* Apple's headers: block pointers, which make what holds them incomplete
   (D12), and enums with a fixed underlying type (C23). */
int scandir_b(const char *dir, int (^select)(const char *), int (^compar)(const char **, const char **));
typedef void (^handler_t)(int code);
struct holder { int tag; void (^cb)(void); };
typedef enum : unsigned char { SMALL_A, SMALL_B = 200 } small_t;
enum wide : long long { WIDE_A = -1, WIDE_B = 4294967296LL };
enum later : unsigned int;
struct uses { small_t s; enum wide w; };
