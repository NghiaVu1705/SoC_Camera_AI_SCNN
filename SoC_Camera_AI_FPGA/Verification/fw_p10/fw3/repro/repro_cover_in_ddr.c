/* repro: a coverage bitmap placed in the DDR window (misuse: eits_p10_headasm.h says local memory).  eits_p10_headasm_expect()
 * accepts it, the first record then makes cell_set()/cell_get() touch DDR with byte accesses: SIGSEGV on the host, an AHB ERROR on the
 * target.  Expected output of a hardened reader: expect rc = -1 (E_ARG).  Exit status 139 = the crash. */
#include "fw3_check.h"
#include "fw3_bus.h"
#include "eits_p10_headasm.h"
static uint32_t av(void *c){ (void)c; return 64; }
static void ack(void *c, uint32_t n){ (void)c; (void)n; }
int main(void){
    bus_install();
    uint8_t *ring = bus_map(0x10300000u, 8192, "ring");
    bus_map(0x10100000u, 4096, "cover");
    /* a valid 1-record helmet head: 32 B head + 32 B padded payload */
    uint8_t rec[64] = {0x52,0x44,0x48,0x45, 2, 1, 1, 3, 5,0,0,0, 59, 0, 3,0, 1,0, 1,0, 12,0,0,0, 0,0, 0,0, 0,0,0,0};
    int32_t v[3] = {1,2,3}; memcpy(rec+32, v, 12);
    uint32_t crc = 0xFFFFFFFFu;
    for (int i = 0; i < 32; i++) { crc ^= rec[32 + i]; for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ ((crc & 1u) ? 0xEDB88320u : 0u); }
    crc = ~crc;
    rec[28]=(uint8_t)crc; rec[29]=(uint8_t)(crc>>8); rec[30]=(uint8_t)(crc>>16); rec[31]=(uint8_t)(crc>>24);
    memcpy(ring, rec, 64);
    EitsHeadRing ops = { av, ack, NULL };
    static EitsHeadAsm a;
    int32_t dst[3];
    eits_p10_headasm_init(&a, 0x10300000u, 8192, &ops);
    eits_p10_headasm_begin(&a, 5, 1);
    EitsHeadExpect e; memset(&e, 0, sizeof e);
    e.node_id = 59; e.C = 3; e.H = 1; e.W = 1; e.dst = dst; e.dst_bytes = 12;
    e.cover = (uint8_t *)(uintptr_t)0x10100000u; e.cover_bytes = eits_p10_headasm_cover_bytes(3,1,1);
    int rc = eits_p10_headasm_expect(&a, &e);
    printf("expect with a coverage bitmap at a DDR address: rc=%d (0 = accepted)\n", rc);
    fflush(stdout);
    int n = eits_p10_headasm_poll(&a);
    printf("poll returned %d\n", n);
    return 0;
}
