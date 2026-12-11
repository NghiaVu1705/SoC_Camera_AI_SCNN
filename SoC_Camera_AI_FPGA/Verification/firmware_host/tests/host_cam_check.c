/*
 * host_cam_check.c - dumps the pure helpers of src/eits_cam.c for tools/check_cam.py (which
 * compares them with the independent Python model tools/cam_model.py):
 *
 *   G <rgb565> <gray>                 every one of the 65536 RGB565 words
 *   R <gray> <char code>              the ASCII ramp for every gray value
 *   F <i> <name> <bias> <m> <sh> w0..w15      the 12 filters of the bank
 *   T <min> <max> <mean>              statistics of the test image A (gray[i] = (7 i + i / 160) & 255)
 *   A <row> <40 chars>                its 40x22 ASCII preview
 *   P <bytes> <header-ok> <sum>       cam_pgm_dump(A): byte count, "P5\n160 90\n255\n" header, byte sum of the pixels
 *   J <n_pix> <k> <relu> <skip>       cam_build_job(A): geometry, then
 *   S <p> v0..v15                       the S8 inputs of window p (gray - 128)
 *   W <e> w0..w15 / B <e> <bias> <m> <sh>   the weights and the per-lane bias / M / SH
 * The hardware access functions are stubs: nothing here touches a bus.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "eits_cam.h"

/* ---- stubs for the HOST_TEST hooks of ae350_soc.h and the UART ---- */
uint32_t eits_mock_rd32(uint32_t addr) { (void)addr; return 0u; }
void     eits_mock_wr32(uint32_t addr, uint32_t val) { (void)addr; (void)val; }
uint32_t eits_mock_cycles(void) { return 0u; }
void     eits_mock_wait_until(uint32_t deadline) { (void)deadline; }

static unsigned char tx[20000];
static unsigned tx_n;
void uart_putc(char c)
{
    if (tx_n < sizeof tx)
        tx[tx_n++] = (unsigned char)c;
}

int main(void)
{
    static uint8_t img[EITS_CAM_PIXELS];
    static eits_job_t job;

    printf("# EITS-CAMCHK 1\n");
    for (uint32_t v = 0; v < 65536u; v++)
        printf("G %u %u\n", (unsigned)v, (unsigned)cam_rgb565_to_gray((uint16_t)v));
    for (unsigned g = 0; g < 256u; g++)
        printf("R %u %u\n", g, (unsigned)(unsigned char)cam_ramp_char((uint8_t)g));
    for (unsigned i = 0; i < CAM_N_FILTERS; i++) {
        const cam_filter_t *f = cam_filter(i);
        printf("F %u %s %d %u %u", i, f->name, (int)f->bias, (unsigned)f->m, (unsigned)f->sh);
        for (unsigned c = 0; c < 16u; c++)
            printf(" %d", (int)f->w[c]);
        printf("\n");
    }

    for (uint32_t i = 0; i < EITS_CAM_PIXELS; i++)
        img[i] = (uint8_t)((7u * i + i / 160u) & 255u);

    uint32_t mn, mx, mean;
    cam_gray_stats(img, &mn, &mx, &mean);
    printf("T %u %u %u\n", (unsigned)mn, (unsigned)mx, (unsigned)mean);
    for (unsigned row = 0; row < CAM_ART_H; row++) {
        char line[CAM_ART_W + 1u];
        cam_ascii_row(img, row, line);
        printf("A %u %s\n", row, line);
    }

    tx_n = 0;
    cam_pgm_dump(img);
    unsigned long sum = 0;
    for (unsigned i = 14; i < tx_n; i++)
        sum += tx[i];
    printf("P %u %d %lu\n", tx_n, tx_n >= 14 && memcmp(tx, "P5\n160 90\n255\n", 14) == 0, sum);

    cam_build_job(img, &job);
    printf("J %u %u %u %u\n", job.n_pix, job.k_blocks, job.relu_all, job.skip_rq);
    for (unsigned p = 0; p < job.n_pix; p++) {
        printf("S %u", p);
        for (unsigned c = 0; c < 16u; c++)
            printf(" %d", (int)job.src[p][0][c]);
        printf("\n");
    }
    for (unsigned e = 0; e < EITS_N_PE; e++) {
        printf("W %u", e);
        for (unsigned c = 0; c < 16u; c++)
            printf(" %d", (int)job.wgt[0][e][c]);
        printf("\nB %u %d %u %u\n", e, (int)job.bias[e], (unsigned)job.rq_m[e], (unsigned)job.rq_sh[e]);
    }
    return 0;
}
