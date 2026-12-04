/* Enums with a fixed underlying type (C23; Apple's headers use them
   through CF_ENUM and __options_decl). */
#include <stdint.h>
typedef enum : uint8_t { ZE_A, ZE_B = 200 } ze_small;
enum ze_wide : long long { ZE_W = -1 };
enum ze_u16 : unsigned short { ZE_S = 1 };
struct ze_uses { ze_small s; enum ze_wide w; enum ze_u16 u; char c; ze_small t; };
