# The declaration parser's C test (cdef_test.c), with no R.
#
#   make -C tools/ctest check            build and run it
#   make -C tools/ctest cdef_test CC=... build it (mutation.yaml: CC="$MULL_CC")
#
# Each source compiles in a command of its own and links apart, with
# absolute paths, as Mull needs to compile a file again from its recorded
# command line.
CC ?= cc
CFLAGS ?= -O1 -g
ROOT := $(abspath $(CURDIR)/../..)
SRC := $(ROOT)/src
DEFS := -DZUFFI_ROOT='"$(ROOT)"'
OBJ := cdef_test.o zuffi_cdef.o zuffi_fixture.o harness.o

cdef_test: $(OBJ)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(OBJ)

cdef_test.o: $(CURDIR)/cdef_test.c $(SRC)/zuffi_cdef.h
	$(CC) $(CFLAGS) $(DEFS) -I$(SRC) -I$(SRC)/fixture -c $(CURDIR)/cdef_test.c -o $@

zuffi_cdef.o: $(SRC)/zuffi_cdef.c $(SRC)/zuffi_cdef.h
	$(CC) $(CFLAGS) -I$(SRC) -c $(SRC)/zuffi_cdef.c -o $@

zuffi_fixture.o: $(SRC)/fixture/zuffi_fixture.c
	$(CC) $(CFLAGS) -I$(SRC)/fixture -c $(SRC)/fixture/zuffi_fixture.c -o $@

harness.o: $(ROOT)/tools/fuzz/harness.c $(SRC)/zuffi_cdef.h
	$(CC) $(CFLAGS) -I$(SRC) -c $(ROOT)/tools/fuzz/harness.c -o $@

check: cdef_test
	./cdef_test

clean:
	rm -f cdef_test $(OBJ)

.PHONY: check clean
