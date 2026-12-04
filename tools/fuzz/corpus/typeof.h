/* typeof: of a type, that type; of an expression, incomplete (D12), as
   gcc 15's <stddef.h> declares nullptr_t. */
typedef __typeof__(nullptr) nullptr_t;
typedef typeof(int *) intp;
typedef __typeof(struct tq { int a; } *) tqp;
struct uses_nullptr { int a; nullptr_t n; };
int takes_intp(intp p, typeof_unqual(const long) x);
nullptr_t gives(void);
