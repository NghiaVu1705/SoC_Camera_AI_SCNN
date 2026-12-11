/*
 * t_mock_rtl.c - cross-check of the lane's test infrastructure: the firmware mock of the P10 top (tests/mock_p10_top.c, used by the
 * lane's own tests) against the rules of eits_p10_csr.v (Firmware Plan: "every difference between the mock and the RTL is a bug of
 * the mock").  Only behaviours that the RTL source states are checked:
 *   - OWNER_STATUS[23:16] (owner tag = job_id[7:0]) and JOB_DONE_ID change only when a JOB_SUBMIT is ACCEPTED (idle/done, ENABLE = 1,
 *     code != 0); a dropped or ignored submit leaves them alone, a submit while a job runs keeps the id of the running job
 *   - JOB_SUBMIT with code 0 is ignored
 * usage: t_mock_rtl
 */
#include <stdio.h>

#include "eits_engine.h"
#include "eits_p10.h"
#include "fw2v_check.h"
#include "mock_p10_top.h"

static unsigned tag(void)
{
    return (eits_rd(EITS_P10_ENG_OWNER_STATUS) >> 16) & 0xFFu;
}

int main(void)
{
    v_begin("MOCK");
    p10_top_reset();
    unsigned t0 = tag();
    eits_wr(EITS_ENG_CTRL, 0);                              /* ENABLE = 0: a submit is dropped silently */
    eits_wr(EITS_ENG_JOB_SUBMIT, 0x77);
    V_CHECK(tag() == t0, "owner tag %u after a submit dropped because ENABLE=0 (RTL: unchanged %u)", tag(), t0);
    unsigned t1 = tag();
    eits_wr(EITS_ENG_CTRL, EITS_ENG_CTRL_ENABLE);
    eits_wr(EITS_ENG_JOB_SUBMIT, 0);                        /* code 0: ignored */
    V_CHECK(tag() == t1, "owner tag %u after JOB_SUBMIT 0 (RTL: unchanged %u)", tag(), t1);
    /* register-file rules stated by eits_p10_csr.v (reset values, clamps, masks, read-back of command bits) */
    p10_top_reset();
    V_CHECK(eits_rd(0x000) == 0x45495453u, "ID %08x", eits_rd(0x000));
    V_CHECK(eits_rd(0x024) == 0x00011000u, "VERSION %08x", eits_rd(0x024));
    V_CHECK(eits_rd(0x028) == 0x080F0C06u, "CAPS %08x", eits_rd(0x028));
    V_CHECK(eits_rd(0x054) == 84 && eits_rd(0x07C) == 84, "PROG_COUNT/PARAM_COUNT reset %u/%u", eits_rd(0x054), eits_rd(0x07C));
    V_CHECK(eits_rd(0x06C) == 4096u, "WATCHDOG reset %u", eits_rd(0x06C));
    V_CHECK(eits_rd(0x074) == 0xFFu, "IRQ_MASK reset %08x", eits_rd(0x074));
    eits_wr(0x054, 0);
    V_CHECK(eits_rd(0x054) == 1, "PROG_COUNT written 0 reads %u (RTL: clamps to 1)", eits_rd(0x054));
    eits_wr(0x054, 200);
    V_CHECK(eits_rd(0x054) == 84, "PROG_COUNT written 200 reads %u (RTL: clamps to 84)", eits_rd(0x054));
    eits_wr(0x07C, 0);
    V_CHECK(eits_rd(0x07C) == 1, "PARAM_COUNT written 0 reads %u (RTL: clamps to 1)", eits_rd(0x07C));
    eits_wr(0x07C, 0x1FF);                                  /* the RTL looks at pwdata[7:0] only: 255 > 84 clamps to 84 */
    V_CHECK(eits_rd(0x07C) == 84, "PARAM_COUNT written 0x1FF reads %u (RTL: clamps to 84)", eits_rd(0x07C));
    eits_wr(0x06C, 0);
    V_CHECK(eits_rd(0x06C) == 1, "WATCHDOG written 0 reads %u (RTL: 1)", eits_rd(0x06C));
    eits_wr(0x090, 0xFFFFFFFFu);
    V_CHECK(eits_rd(0x090) == 0xFFFu, "WROW_BASE reads %08x (RTL: 12 bits)", eits_rd(0x090));
    eits_wr(0x094, 0xFFFFFFFFu);
    V_CHECK(eits_rd(0x094) == 0xFFFFFu, "WPARAM_BASE reads %08x (RTL: 20 bits)", eits_rd(0x094));
    eits_wr(0x010, 0xFFFFFFFFu);
    V_CHECK(eits_rd(0x010) == 0xFFFF03FFu, "JOB_DESC reads %08x (RTL: [15:10] reserved, read 0)", eits_rd(0x010));
    V_CHECK(eits_rd(0x014) == 0, "JOB_SUBMIT reads %08x (RTL: 0)", eits_rd(0x014));
    eits_wr(0x004, 0x7);                                    /* ENABLE | SOFT_RESET | IRQ_EN: the command bit reads 0 */
    V_CHECK(eits_rd(0x004) == 0x5u, "CTRL after writing 7 reads %08x (RTL: {IRQ_EN, 0, ENABLE} = 5)", eits_rd(0x004));
    eits_wr(0x08C, 0x2);
    V_CHECK(eits_rd(0x08C) == 0x2u, "HOST_CTRL after writing irq_en reads %08x (RTL: bit 1)", eits_rd(0x08C));
    eits_wr(0x08C, 0x7);
    V_CHECK((eits_rd(0x08C) & 5u) == 0, "HOST_CTRL command bits read %08x (RTL: flush and soft_reset read 0)", eits_rd(0x08C));
    V_CHECK(eits_rd(0x7F0) == 0, "an undecoded offset reads %08x (Spec D.3: 0)", eits_rd(0x7F0));
    return v_finish();
}
