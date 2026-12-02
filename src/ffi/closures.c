/* Compiles libffi's src/closures.c where it belongs: every target.
   zuffi_target.h says whether libffi has a target here at all (design
   §4.8), so one OBJECTS list serves every platform. */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI
#include "../vendor/libffi/src/closures.c"
#else
typedef int zuffi_empty_translation_unit;
#endif
