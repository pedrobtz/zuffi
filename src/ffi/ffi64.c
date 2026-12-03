/* Compiles libffi's src/x86/ffi64.c where it belongs: x86-64 System V.
   zuffi_target.h says whether libffi has a target here at all (design
   §4.8), so one OBJECTS list serves every platform. */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__) && !defined(_WIN64)
#include "../vendor/libffi/src/x86/ffi64.c"
#else
typedef int zuffi_empty_translation_unit;
#endif
