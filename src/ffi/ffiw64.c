/* Compiles libffi's src/x86/ffiw64.c where it belongs: every x86-64 target (System V uses its ms_abi calls too).
   zuffi_target.h says whether libffi has a target here at all (design
   §4.8), so one OBJECTS list serves every platform. */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__)
#include "../vendor/libffi/src/x86/ffiw64.c"
#else
typedef int zuffi_empty_translation_unit;
#endif
