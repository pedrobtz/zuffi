/* Compiles libffi's src/closures.c where it belongs: every target.
   zuffi_target.h says whether libffi has a target here at all (design
   §4.8), so one OBJECTS list serves every platform. */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI
/* dlmalloc's malloc_stats() prints to stderr. Nothing calls it, and an
   optimising compiler drops it, but gcc at -O0 (pkgload's debug build)
   keeps the unused static function and so links fprintf and stderr, which
   CRAN's compiled-code check refuses. */
#define NO_MALLOC_STATS 1
#include "../vendor/libffi/src/closures.c"
#else
typedef int zuffi_empty_translation_unit;
#endif
