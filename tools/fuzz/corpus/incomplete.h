struct a { int n; double d[]; };
struct b { int x : 3; };
typedef _Complex double cd;
struct c { cd z; };
int vf(cd z);
typedef float v4 __attribute__((vector_size(16)));
struct o;
void take(struct o *);
struct o by(void);
int body(int x) { return x; }
