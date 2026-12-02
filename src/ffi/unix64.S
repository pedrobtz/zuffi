/* Assembles libffi's src/x86/unix64.S where it belongs: x86-64 System V. Here, not at the top of
   src/, because R CMD check warns about .S files there (design §4.8). */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__) && !defined(_WIN64)
#include "../vendor/libffi/src/x86/unix64.S"
#elif defined(__linux__) && defined(__ELF__)
/* An empty object would otherwise ask for an executable stack. */
.section .note.GNU-stack,"",%progbits
#endif
