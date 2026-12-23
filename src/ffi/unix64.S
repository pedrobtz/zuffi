/* Assembles libffi's src/x86/unix64.S where it belongs: x86-64 System V. Here, not at the top of
   src/, because R CMD check warns about .S files there (design §4.8). */
#include "zuffi_target.h"
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__) && !defined(_WIN64)
/* The C compiler's __CET__, written by src/Makevars: ffi64.c sizes the
   static trampolines from it, and this file must lay them out the same
   way (#68). */
#undef __CET__
#include "zuffi_cet.h"
#include "../vendor/libffi/src/x86/unix64.S"

/* The __CET__ this file was assembled with, for test-callback.R to
   compare with the C side's (zuffi_test_cet() in zuffi_test.c). ELF
   only: Mach-O spells sections and hidden symbols differently. */
#if defined(__ELF__)
	.section .rodata
	.balign 4
	.globl zuffi_asm_cet
	.hidden zuffi_asm_cet
zuffi_asm_cet:
#ifdef __CET__
	.long __CET__
#else
	.long 0
#endif
#endif
#elif defined(__linux__) && defined(__ELF__)
/* An empty object would otherwise ask for an executable stack. */
.section .note.GNU-stack,"",%progbits
#endif
