struct s { char c; int x __attribute__((aligned(8))); } __attribute__((packed));
#pragma pack(push, 4)
struct q { char c; double d; };
#pragma pack(pop)
typedef int ai __attribute__((aligned(16)));
struct r { char c; ai x; _Alignas(32) short s; };
