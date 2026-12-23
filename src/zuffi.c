/* Registration: the shared object's only export (design §4.8). Symbols are
   found through registration only. */
#include "zuffi.h"

#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

SEXP zuffi_dlopen(SEXP, SEXP);
SEXP zuffi_dlsym(SEXP, SEXP, SEXP);
SEXP zuffi_dlclose(SEXP, SEXP);
SEXP zuffi_lib_loaded(SEXP);
SEXP zuffi_lib_is_open(SEXP);
SEXP zuffi_lib_live(SEXP);
SEXP zuffi_lib_active(SEXP);
SEXP zuffi_ptr_info(SEXP);
SEXP zuffi_ptr_addr_num(SEXP);
SEXP zuffi_ptr_new(SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_derive(SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_cast(SEXP, SEXP);
SEXP zuffi_ptr_read(SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_write(SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_read_ptr(SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_write_ptr(SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_copy(SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_ptr_own(SEXP, SEXP);
SEXP zuffi_ptr_free(SEXP);
SEXP zuffi_ptr_bytes_at(SEXP, SEXP);
SEXP zuffi_bytes_string(SEXP, SEXP);
SEXP zuffi_live_finalisers(void);
SEXP zuffi_type_table(void);
SEXP zuffi_declare(SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_decl_reason(SEXP);
SEXP zuffi_call(SEXP, SEXP);
SEXP zuffi_call_var(SEXP, SEXP, SEXP);
SEXP zuffi_errno(void);
SEXP zuffi_last_error(void);
SEXP zuffi_native_info(void);
SEXP zuffi_has_target(void);
SEXP zuffi_cdef_new(void);
SEXP zuffi_cdef_parse(SEXP, SEXP);
SEXP zuffi_cdef_constants(SEXP, SEXP);
SEXP zuffi_cdef_typename(SEXP, SEXP);
SEXP zuffi_cdef_fntype(SEXP, SEXP);
SEXP zuffi_callback_new(SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP, SEXP);
SEXP zuffi_callback_tie(SEXP, SEXP);
SEXP zuffi_callback_info(SEXP);
SEXP zuffi_closures_ok(void);
SEXP zuffi_cdef_print(SEXP, SEXP);
SEXP zuffi_decl_signature(SEXP);
SEXP zuffi_uniffi_call(SEXP, SEXP, SEXP);
SEXP zuffi_uniffi_free(SEXP);
SEXP zuffi_uniffi_object_info(SEXP);
SEXP zuffi_uniffi_contracts(void);
void zuffi_uniffi_init(void);
SEXP zuffi_test_xor(SEXP, SEXP, SEXP);
SEXP zuffi_test_xor128(SEXP, SEXP, SEXP);
SEXP zuffi_test_mix(SEXP, SEXP, SEXP);
SEXP zuffi_test_bool_xor(SEXP, SEXP);
SEXP zuffi_test_bool_not(SEXP);
SEXP zuffi_test_hash(SEXP);
SEXP zuffi_test_string(SEXP);
SEXP zuffi_test_layout(void);
SEXP zuffi_test_cet(void);
SEXP zuffi_test_offsets(void);
SEXP zuffi_test_addr(SEXP);
SEXP zuffi_test_fill(SEXP, SEXP);
SEXP zuffi_test_structs(SEXP, SEXP);
SEXP zuffi_test_abi(SEXP);
SEXP zuffi_test_abi_255(void);
SEXP zuffi_test_abi_ret(SEXP, SEXP, SEXP);
SEXP zuffi_test_closure_fail(SEXP);
SEXP zuffi_test_mapped(SEXP);

#define CALL(name, n) {#name, (DL_FUNC)&name, n}
static const R_CallMethodDef calls[] = {
    CALL(zuffi_dlopen, 2),
    CALL(zuffi_dlsym, 3),
    CALL(zuffi_dlclose, 2),
    CALL(zuffi_lib_loaded, 1),
    CALL(zuffi_lib_is_open, 1),
    CALL(zuffi_lib_live, 1),
    CALL(zuffi_lib_active, 1),
    CALL(zuffi_ptr_info, 1),
    CALL(zuffi_ptr_addr_num, 1),
    CALL(zuffi_ptr_new, 4),
    CALL(zuffi_ptr_derive, 4),
    CALL(zuffi_ptr_cast, 2),
    CALL(zuffi_ptr_read, 5),
    CALL(zuffi_ptr_write, 5),
    CALL(zuffi_ptr_read_ptr, 4),
    CALL(zuffi_ptr_write_ptr, 5),
    CALL(zuffi_ptr_copy, 5),
    CALL(zuffi_ptr_own, 2),
    CALL(zuffi_ptr_free, 1),
    CALL(zuffi_ptr_bytes_at, 2),
    CALL(zuffi_bytes_string, 2),
    CALL(zuffi_live_finalisers, 0),
    CALL(zuffi_type_table, 0),
    CALL(zuffi_declare, 11),
    CALL(zuffi_decl_reason, 1),
    CALL(zuffi_call, 2),
    CALL(zuffi_call_var, 3),
    CALL(zuffi_errno, 0),
    CALL(zuffi_last_error, 0),
    CALL(zuffi_native_info, 0),
    CALL(zuffi_has_target, 0),
    CALL(zuffi_cdef_new, 0),
    CALL(zuffi_cdef_parse, 2),
    CALL(zuffi_cdef_constants, 2),
    CALL(zuffi_cdef_typename, 2),
    CALL(zuffi_cdef_fntype, 2),
    CALL(zuffi_callback_new, 8),
    CALL(zuffi_callback_tie, 2),
    CALL(zuffi_callback_info, 1),
    CALL(zuffi_closures_ok, 0),
    CALL(zuffi_cdef_print, 2),
    CALL(zuffi_decl_signature, 1),
    CALL(zuffi_uniffi_call, 3),
    CALL(zuffi_uniffi_free, 1),
    CALL(zuffi_uniffi_object_info, 1),
    CALL(zuffi_uniffi_contracts, 0),
    CALL(zuffi_test_xor, 3),
    CALL(zuffi_test_xor128, 3),
    CALL(zuffi_test_mix, 3),
    CALL(zuffi_test_bool_xor, 2),
    CALL(zuffi_test_bool_not, 1),
    CALL(zuffi_test_hash, 1),
    CALL(zuffi_test_string, 1),
    CALL(zuffi_test_layout, 0),
    CALL(zuffi_test_cet, 0),
    CALL(zuffi_test_offsets, 0),
    CALL(zuffi_test_addr, 1),
    CALL(zuffi_test_fill, 2),
    CALL(zuffi_test_structs, 2),
    CALL(zuffi_test_abi, 1),
    CALL(zuffi_test_abi_255, 0),
    CALL(zuffi_test_abi_ret, 3),
    CALL(zuffi_test_closure_fail, 1),
    CALL(zuffi_test_mapped, 1),
    {NULL, NULL, 0}};
#undef CALL

void attribute_visible R_init_zuffi(DllInfo *dll) {
  zuffi_lib_tag = Rf_install("zuffi_lib");
  zuffi_ptr_tag = Rf_install("zuffi_ptr");
  zuffi_uniffi_init();
  zuffi_callback_init();
  R_registerRoutines(dll, NULL, calls, NULL, NULL);
  R_useDynamicSymbols(dll, FALSE);
  R_forceSymbols(dll, TRUE);
}
