/* Registration: the shared object's only export (design §4.8). Symbols are
   found through registration only. */
#include "zuffi.h"

#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

SEXP zuffi_dlopen(SEXP, SEXP);
SEXP zuffi_dlsym(SEXP, SEXP);
SEXP zuffi_dlclose(SEXP);
SEXP zuffi_lib_is_open(SEXP);
SEXP zuffi_ptr_address(SEXP);
SEXP zuffi_type_table(void);
SEXP zuffi_declare(SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_decl_reason(SEXP);
SEXP zuffi_call(SEXP, SEXP);
SEXP zuffi_call_var(SEXP, SEXP, SEXP);
SEXP zuffi_errno(void);
SEXP zuffi_last_error(void);
SEXP zuffi_native_info(void);
SEXP zuffi_has_target(void);
SEXP zuffi_test_xor(SEXP, SEXP, SEXP);
SEXP zuffi_test_xor128(SEXP, SEXP, SEXP);
SEXP zuffi_test_mix(SEXP, SEXP, SEXP);
SEXP zuffi_test_bool_xor(SEXP, SEXP);
SEXP zuffi_test_bool_not(SEXP);
SEXP zuffi_test_hash(SEXP);
SEXP zuffi_test_string(SEXP);
SEXP zuffi_test_layout(void);

#define CALL(name, n) {#name, (DL_FUNC)&name, n}
static const R_CallMethodDef calls[] = {
    CALL(zuffi_dlopen, 2),
    CALL(zuffi_dlsym, 2),
    CALL(zuffi_dlclose, 1),
    CALL(zuffi_lib_is_open, 1),
    CALL(zuffi_ptr_address, 1),
    CALL(zuffi_type_table, 0),
    CALL(zuffi_declare, 8),
    CALL(zuffi_decl_reason, 1),
    CALL(zuffi_call, 2),
    CALL(zuffi_call_var, 3),
    CALL(zuffi_errno, 0),
    CALL(zuffi_last_error, 0),
    CALL(zuffi_native_info, 0),
    CALL(zuffi_has_target, 0),
    CALL(zuffi_test_xor, 3),
    CALL(zuffi_test_xor128, 3),
    CALL(zuffi_test_mix, 3),
    CALL(zuffi_test_bool_xor, 2),
    CALL(zuffi_test_bool_not, 1),
    CALL(zuffi_test_hash, 1),
    CALL(zuffi_test_string, 1),
    CALL(zuffi_test_layout, 0),
    {NULL, NULL, 0}};
#undef CALL

void attribute_visible R_init_zuffi(DllInfo *dll) {
  zuffi_lib_tag = Rf_install("zuffi_lib");
  R_registerRoutines(dll, NULL, calls, NULL, NULL);
  R_useDynamicSymbols(dll, FALSE);
  R_forceSymbols(dll, TRUE);
}
