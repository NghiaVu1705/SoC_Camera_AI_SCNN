/*
 * fw3_memshim.c - src/mem.c of the P10 profile as THE memset/memcpy/memmove/memcmp of a host test program: an operand the
 * AHB64 model owns goes through the word-granular helpers, everything else stays plain.  Build the test with -fno-builtin
 * -D_FORTIFY_SOURCE=0 so that the calls stay calls.  (Own copy of the idea of tests/p10_mem_interpose.c.)
 */
#include <stddef.h>
#include <stdint.h>

#define EITS_P10_FW 1

#include "eits_p10_mem.h"
#define EITS_MEM_IS_DDR(p) eits_p10_host_bus_owns((const void *)(p))

#include "mem.c"
