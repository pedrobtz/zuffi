/* Assembles libffi's src/aarch64/sysv.S where it belongs: aarch64. Here, not at the top of
   src/, because R CMD check warns about .S files there (design §4.8). */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__aarch64__)
#include "../vendor/libffi/src/aarch64/sysv.S"
#elif defined(__linux__) && defined(__ELF__)
/* An empty object would otherwise ask for an executable stack. */
.section .note.GNU-stack,"",%progbits
#endif
