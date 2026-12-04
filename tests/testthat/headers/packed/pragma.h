/* #pragma pack, which c2mir drops (design §4.3): laid out as packed by cc. */
#pragma pack(push, 1)
struct zp_pragma1 { char c; int i; double d; };
#pragma pack(push, 2)
struct zp_pragma2 { char c; int i; long long ll; short s; };
#pragma pack(pop)
struct zp_pragma1b { short s; double d; char c; };
#pragma pack(pop)
struct zp_natural { char c; int i; double d; };
