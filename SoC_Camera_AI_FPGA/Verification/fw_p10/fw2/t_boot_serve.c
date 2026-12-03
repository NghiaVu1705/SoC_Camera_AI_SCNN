/*
 * t_boot_serve.c - the boot loader as a program for the independent pipe test (fw2v_pipe_test.py).
 *
 * stdin / stdout are the UART: the loader of src/eits_p10_boot.c runs on them (blocking byte reads, end of input = end of the
 * stream).  The DDR is the AHB64 bridge model of fw2v_ddr.c.  After the loader returned, the staged image is compared with the
 * bundles given on the command line and the verdict is written to a file:
 *      OK <frames_ok> <frames_bad> <frames_dup> <frames_gap> <restarts>            the image is right
 *      FAIL rc=<n> ...                                                             anything else
 * Exit status 0 only for OK.
 *
 * usage: t_boot_serve <program.bundle> <records.bundle> <verdict-file>
 */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "eits_p10.h"
#include "eits_p10_boot.h"
#include "fw2v_check.h"
#include "fw2v_ddr.h"

static int s_rx(void *ctx, uint8_t *c)
{
    (void)ctx;
    for (;;) {
        ssize_t n = read(0, c, 1);
        if (n == 1)
            return 1;
        if (n == 0)
            return -1;
        if (errno != EINTR)
            return -1;
    }
}

static void s_tx(void *ctx, const uint8_t *d, uint32_t n)
{
    (void)ctx;
    while (n) {
        ssize_t k = write(1, d, n);
        if (k < 0) {
            if (errno == EINTR)
                continue;
            return;
        }
        d += k;
        n -= (uint32_t)k;
    }
}

static int same(uint32_t addr, const uint8_t *exp, size_t n)
{
    uint8_t buf[4096];
    for (size_t done = 0; done < n;) {
        size_t k = n - done > sizeof buf ? sizeof buf : n - done;
        ddr_peek(addr + (uint32_t)done, buf, k);
        if (memcmp(buf, exp + done, k))
            return 0;
        done += k;
    }
    return 1;
}

int main(int argc, char **argv)
{
    if (argc < 4)
        return 2;
    size_t pn, rn;
    uint8_t *prog = v_read_file(argv[1], &pn);
    uint8_t *rec = v_read_file(argv[2], &rn);
    FILE *vf = fopen(argv[3], "w");
    if (!vf)
        return 2;
    ddr_init();
    static EitsP10Boot b;
    EitsP10BootIo io = { s_rx, s_tx, NULL, NULL };
    int rc = eits_p10_boot_receive(&b, &io, 0, 0);
    int ok = rc == 0 && b.loaded == 1;
    if (ok)
        ok = same(0x10200000u, prog + 3200, pn - 3200u) && same(0x10280000u, rec, rn) && same(EITS_P10_BOOT_HEADER_ADDR, prog, 512) &&
             same(EITS_P10_STAGE_DESC_ADDR, prog + 512, 1344) && same(EITS_P10_STAGE_PARAM_ADDR, prog + 1856, 1344) && !memcmp(b.prefix, prog, 3200) &&
             ddr_n_misaligned == 0;
    if (ok)
        fprintf(vf, "OK %u %u %u %u %u\n", b.frames_ok, b.frames_bad, b.frames_dup, b.frames_gap, b.restarts);
    else
        fprintf(vf, "FAIL rc=%d loaded=%u misaligned=%llu\n", rc, b.loaded, ddr_n_misaligned);
    fclose(vf);
    return ok ? 0 : 1;
}
