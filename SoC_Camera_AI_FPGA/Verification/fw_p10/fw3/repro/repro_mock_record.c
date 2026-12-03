/* repro: the head record the host mock of the engine (tests/mock_p10_top.c make_head()) writes is not a head record v2 fragment.
 * It builds ONE record per head with byte_len = 4*C*H*W (798,720 B for the rider head), flags = 0, group 0, tile 0/0, packed
 * with eits_head_pack(): eits_head_validate() (no size / geometry / flag rule) accepts it, eits_head_check_fragment() and the
 * fragment reader refuse it.  So no host test can drive eits_p10_headasm.c through the mock. */
#include <stdio.h>
#include <string.h>
#include "eits_head.h"
int main(void)
{
    static uint8_t payload[798720];
    uint8_t wire[32];
    EitsHeadRecord r;
    memset(&r, 0, sizeof r);
    r.model = 0; r.dtype = EITS_HEAD_DTYPE_S32; r.frame_id = 7; r.node_id = 46; r.C = 13; r.H = 96; r.W = 160;      /* as the mock fills it */
    int pr = eits_head_pack(&r, payload, sizeof payload, wire, sizeof wire);
    EitsHeadRecord p;
    eits_head_parse(wire, 32, &p);
    EitsHeadGeometry g;
    printf("mock-style record: pack rc=%d byte_len=%u flags=0x%02X group=%u\n", pr, p.byte_len, p.flags, p.group);
    printf("  eits_head_validate()        -> %d\n", eits_head_validate(&p, payload, sizeof payload));
    printf("  eits_head_check_fragment()  -> %d (E_SIZE = %d, the writer limit is %u B)\n", eits_head_check_fragment(&p, &g), EITS_HEAD_E_SIZE, EITS_HEAD_MAX_PAYLOAD);
    return 0;
}
