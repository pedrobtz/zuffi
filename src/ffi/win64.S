/* Assembles libffi's src/x86/win64.S where it belongs: every x86-64 target. Here, not at the top of
   src/, because R CMD check warns about .S files there (design §4.8). */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__)
#include "../vendor/libffi/src/x86/win64.S"
#elif defined(__linux__) && defined(__ELF__)
/* An empty object would otherwise ask for an executable stack. */
.section .note.GNU-stack,"",%progbits
#endif
