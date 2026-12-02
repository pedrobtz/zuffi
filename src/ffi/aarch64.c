/* Compiles libffi's src/aarch64/ffi.c where it belongs: aarch64.
   zuffi_target.h says whether libffi has a target here at all (design
   §4.8), so one OBJECTS list serves every platform. */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__aarch64__)
#include "../vendor/libffi/src/aarch64/ffi.c"
#else
typedef int zuffi_empty_translation_unit;
#endif
