/*
 * eits_cam.c - V1-lite camera front-end driver and image helpers, see eits_cam.h.
 * Everything here exists only with -DEITS_V1_CAMERA=1.
 *
 * ---- Filter bank (12 filters = the 12 PEs of the engine, 4x4 kernels, row-major) ----------
 * Input of the engine block: the 16 pixels of a 4x4 window, S8 = gray - 128. Each kernel is a
 * small integer pattern multiplied by an integer scale so that its largest weight is 63..64
 * (an S8 weight). Bias is 0 (inputs are centred, edge kernels are zero-mean). Requant
 * RQ8 = clamp(RNE(acc * M / 2^SH)) with M / 2^SH ~ 1 / (L1 * 0.4): a pattern that matches the
 * kernel with +-40 gray levels of amplitude gives about +-100 (edge kernels) or the mean
 * brightness itself (blurs: gain = 1 / sum of the weights, so the output is mean(gray) - 128).
 *
 *   #  name             base pattern (r, c = 0..3)                      scale  M  SH
 *   0  sobel_x          [1 2 2 1] (rows) x [-1 -1 1 1] (cols)             32    1   8
 *   1  sobel_y          [-1 -1 1 1] (rows) x [1 2 2 1] (cols)             32    1   8
 *   2  laplacian        [0 -1 -1 0; -1 2 2 -1; -1 2 2 -1; 0 -1 -1 0]      32    5  10
 *   3  box_blur         all 1                                             64    1  10
 *   4  diag_45          r - c                                             21    3   9
 *   5  diag_135         r + c - 3                                         21    3   9
 *   6  prewitt_x        [-1 -1 1 1] (cols), every row                     64    5  11
 *   7  prewitt_y        [-1 -1 1 1] (rows), every column                  64    5  11
 *   8  center_surround  3 in the centre 2x2, -1 on the ring               21    5  10
 *   9  gauss_blur       [1 2 2 1] (rows) x [1 2 2 1] (cols)               16   57  15
 *  10  ridge_h          [-1 1 1 -1] (rows), every column                  64    5  11
 *  11  ridge_v          [-1 1 1 -1] (cols), every row                     64    5  11
 * tools/check_cam.py re-derives every kernel from this table and checks the S8 range, the
 * zero sums, and that a matched +-40 pattern lands in 32..127.
 */
#include "eits_cam.h"

#if EITS_WITH_CAMERA

#include "ae350_soc.h"
#include "uart.h"

#define CYCLES_PER_MS (AE350_CPU_CLK_HZ / 1000u)

_Static_assert(CAM_N_FILTERS == EITS_N_PE, "one filter per engine PE");
_Static_assert(CAM_WIN * CAM_WIN == EITS_VEC_LEN, "a 4x4 window is exactly one 16-channel engine block");
_Static_assert(CAM_WIN_X0 + CAM_WIN * EITS_PIX_MAX <= EITS_CAM_W, "8 adjacent windows fit in the image width");
_Static_assert(CAM_WIN_Y0 + CAM_WIN <= EITS_CAM_H, "the window rows fit in the image height");

static uint8_t g_gray[EITS_CAM_PIXELS];

static uint32_t cam_rd(uint32_t off)
{
    return mmio_rd32(EITS_CAM_BASE + off);
}

static void cam_wr(uint32_t off, uint32_t v)
{
    mmio_wr32(EITS_CAM_BASE + off, v);
}

const char *cam_err_name(int rc)
{
    switch (rc) {
    case CAM_OK:            return "ok";
    case CAM_E_ID:          return "bad-id";
    case CAM_E_CFG_ERROR:   return "cfg_error";
    case CAM_E_CFG_TIMEOUT: return "cfg_timeout";
    case CAM_E_NO_PCLK:     return "no_pclk";
    case CAM_E_ARM:         return "arm-ignored";
    case CAM_E_CAP_TIMEOUT: return "capture-timeout";
    case CAM_E_ABORT:       return "capture-aborted";
    default:                return "?";
    }
}

int cam_present(void)
{
    return (mmio_rd32(EITS_SYS_BASE + EITS_SYS_FEATURES) & EITS_SYS_FEATURES_CAMERA) != 0u;
}

/* ------------------------------------------------------------------ bring-up ---- */

int cam_bringup(cam_up_t *u)
{
    u->status = 0u;
    u->frame_cnt = 0u;
    u->pclk_khz = 0u;
    u->cfg_ms = 0u;
    u->pclk_ms = 0u;
    u->waited_ms = 0u;
    u->cfg_error_seen = 0u;
    u->cfg_done_seen = 0u;
    u->alive_seen = 0u;
    u->id = cam_rd(EITS_CAM_ID);
    if (u->id != EITS_CAM_ID_VALUE)
        return CAM_E_ID;

    const uint32_t t0 = cpu_cycles();
    uint32_t st = 0u;
    int cfg_ok = 0, alive = 0;

    /* poll once per ms, bounded: both by the ms counter and (inside cpu_wait_cycles) by mcycle passes */
    for (uint32_t ms = 0; ms <= EITS_CAM_CFG_TIMEOUT_MS; ms++) {
        st = cam_rd(EITS_CAM_STATUS);
        uint32_t el = (uint32_t)(cpu_cycles() - t0) / CYCLES_PER_MS;
        if (st & EITS_CAM_STATUS_CFG_ERROR)
            u->cfg_error_seen = 1u;
        cfg_ok = ((st & EITS_CAM_STATUS_CFG_DONE) != 0u) && ((st & EITS_CAM_STATUS_CFG_ERROR) == 0u);
        alive = (st & EITS_CAM_STATUS_PCLK_ALIVE) != 0u;
        if (cfg_ok && !u->cfg_done_seen) {
            u->cfg_done_seen = 1u;
            u->cfg_ms = el;
        }
        if (alive && !u->alive_seen) {
            u->alive_seen = 1u;
            u->pclk_ms = el;
        }
        if (cfg_ok && alive)
            break;
        cpu_wait_cycles(CYCLES_PER_MS);
    }
    u->status = st;
    u->waited_ms = (uint32_t)(cpu_cycles() - t0) / CYCLES_PER_MS;
    u->frame_cnt = cam_rd(EITS_CAM_FRAME_CNT);
    u->pclk_khz = cam_rd(EITS_CAM_PCLK_KHZ);

    if (cfg_ok && alive)
        return CAM_OK;
    if (u->cfg_error_seen)
        return CAM_E_CFG_ERROR;
    if (!(st & EITS_CAM_STATUS_CFG_DONE))
        return CAM_E_CFG_TIMEOUT;
    return CAM_E_NO_PCLK;
}

/* ------------------------------------------------------------------- capture ---- */

int cam_capture(cam_cap_t *c)
{
    c->arm_status = 0u;
    c->status = 0u;
    c->cap_ms = 0u;
    c->meas = c->count = c->dim = c->sum_hw = c->frame_cnt = c->sum_fw = 0u;

    const uint32_t fc0 = cam_rd(EITS_CAM_FRAME_CNT);
    const uint32_t t0 = cpu_cycles();

    cam_wr(EITS_CAM_CTRL, EITS_CAM_CTRL_CAPTURE);       /* CAM_EN | ARM in ONE write */
    uint32_t st = cam_rd(EITS_CAM_STATUS);
    c->arm_status = st;
    if (!(st & EITS_CAM_STATUS_CAP_BUSY)) {
        /* not busy right after the write: either ARM was ignored, or (very fast sensor) the frame is
         * already stored; a stale CAP_DONE of an earlier capture is told apart by FRAME_CNT */
        uint32_t fc1 = cam_rd(EITS_CAM_FRAME_CNT);
        if (!((st & EITS_CAM_STATUS_CAP_DONE) && (uint32_t)(fc1 - fc0) >= 2u)) {
            c->status = st;
            c->frame_cnt = fc1;
            return CAM_E_ARM;
        }
    }

    int done = 0;
    for (uint32_t ms = 0; ms <= EITS_CAM_CAP_TIMEOUT_MS; ms++) {
        st = cam_rd(EITS_CAM_STATUS);
        if (st & EITS_CAM_STATUS_CAP_DONE) {
            done = 1;
            break;
        }
        if (!(st & EITS_CAM_STATUS_CAP_BUSY)) {         /* neither busy nor done: the camera left RUN */
            c->status = st;
            return CAM_E_ABORT;
        }
        cpu_wait_cycles(CYCLES_PER_MS);
    }
    c->status = st;
    c->cap_ms = (uint32_t)(cpu_cycles() - t0) / CYCLES_PER_MS;
    c->frame_cnt = cam_rd(EITS_CAM_FRAME_CNT);
    if (!done)
        return CAM_E_CAP_TIMEOUT;

    c->meas = cam_rd(EITS_CAM_MEAS);
    c->count = cam_rd(EITS_CAM_CAP_COUNT);
    c->sum_hw = cam_rd(EITS_CAM_CAP_SUM);
    c->dim = cam_rd(EITS_CAM_CAP_DIM);
    return CAM_OK;
}

uint8_t cam_rgb565_to_gray(uint16_t px)
{
    uint32_t r5 = ((uint32_t)px >> 11) & 31u;
    uint32_t g6 = ((uint32_t)px >> 5) & 63u;
    uint32_t b5 = (uint32_t)px & 31u;
    uint32_t r = (r5 << 3) | (r5 >> 2);                 /* replicate the top bits: 0..255 */
    uint32_t g = (g6 << 2) | (g6 >> 4);
    uint32_t b = (b5 << 3) | (b5 >> 2);

    return (uint8_t)((77u * r + 150u * g + 29u * b + 128u) >> 8);   /* 77 + 150 + 29 = 256 */
}

void cam_read_frame(cam_cap_t *c)
{
    uint32_t sum = 0u;

    for (uint32_t k = 0; k < EITS_CAM_BUF_WORDS; k++) {
        uint32_t w = cam_rd(EITS_CAM_BUF(k));           /* {pixel 2k+1, pixel 2k} */
        uint32_t lo = w & 0xFFFFu;
        uint32_t hi = w >> 16;

        sum += lo + hi;                                 /* 32-bit sum of the 16-bit words, like CAP_SUM */
        g_gray[2u * k] = cam_rgb565_to_gray((uint16_t)lo);
        g_gray[2u * k + 1u] = cam_rgb565_to_gray((uint16_t)hi);
    }
    c->sum_fw = sum;
}

const uint8_t *cam_gray(void)
{
    return g_gray;
}

void cam_gray_stats(const uint8_t *g, uint32_t *mn, uint32_t *mx, uint32_t *mean)
{
    uint32_t lo = 255u, hi = 0u, sum = 0u;

    for (uint32_t i = 0; i < EITS_CAM_PIXELS; i++) {
        uint32_t v = g[i];
        if (v < lo) lo = v;
        if (v > hi) hi = v;
        sum += v;
    }
    *mn = lo;
    *mx = hi;
    *mean = (sum + EITS_CAM_PIXELS / 2u) / EITS_CAM_PIXELS;     /* rounded */
}

char cam_ramp_char(uint8_t gray)
{
    static const char ramp[] = CAM_ART_RAMP;

    return ramp[((uint32_t)gray * 10u) >> 8];                   /* 0..9 */
}

/* 160x90 -> 40x22: cell (cx, cy) = mean of x in [4cx, 4cx+4), y in [90cy/22, 90(cy+1)/22) */
void cam_ascii_row(const uint8_t *g, unsigned row, char *out)
{
    const uint32_t y0 = ((uint32_t)row * EITS_CAM_H) / CAM_ART_H;
    const uint32_t y1 = (((uint32_t)row + 1u) * EITS_CAM_H) / CAM_ART_H;

    for (uint32_t cx = 0; cx < CAM_ART_W; cx++) {
        uint32_t sum = 0u, n = 0u;
        for (uint32_t y = y0; y < y1; y++)
            for (uint32_t x = cx * 4u; x < cx * 4u + 4u; x++) {
                sum += g[y * EITS_CAM_W + x];
                n++;
            }
        out[cx] = cam_ramp_char((uint8_t)((sum + n / 2u) / n));
    }
    out[CAM_ART_W] = '\0';
}

void cam_pgm_dump(const uint8_t *g)
{
    static const char hdr[] = "P5\n160 90\n255\n";

    for (uint32_t i = 0; hdr[i] != '\0'; i++)
        uart_putc(hdr[i]);                                      /* raw: no "\n" -> "\r\n" translation */
    for (uint32_t i = 0; i < EITS_CAM_PIXELS; i++)
        uart_putc((char)g[i]);
}

/* ------------------------------------------------------------ filter bank + job ---- */

static const cam_filter_t g_filters[CAM_N_FILTERS] = {
    { "sobel_x",
      {  -32,  -32,   32,   32,
         -64,  -64,   64,   64,
         -64,  -64,   64,   64,
         -32,  -32,   32,   32 },
      0, 1, 8 },
    { "sobel_y",
      {  -32,  -64,  -64,  -32,
         -32,  -64,  -64,  -32,
          32,   64,   64,   32,
          32,   64,   64,   32 },
      0, 1, 8 },
    { "laplacian",
      {    0,  -32,  -32,    0,
         -32,   64,   64,  -32,
         -32,   64,   64,  -32,
           0,  -32,  -32,    0 },
      0, 5, 10 },
    { "box_blur",
      {   64,   64,   64,   64,
          64,   64,   64,   64,
          64,   64,   64,   64,
          64,   64,   64,   64 },
      0, 1, 10 },
    { "diag_45",
      {    0,  -21,  -42,  -63,
          21,    0,  -21,  -42,
          42,   21,    0,  -21,
          63,   42,   21,    0 },
      0, 3, 9 },
    { "diag_135",
      {  -63,  -42,  -21,    0,
         -42,  -21,    0,   21,
         -21,    0,   21,   42,
           0,   21,   42,   63 },
      0, 3, 9 },
    { "prewitt_x",
      {  -64,  -64,   64,   64,
         -64,  -64,   64,   64,
         -64,  -64,   64,   64,
         -64,  -64,   64,   64 },
      0, 5, 11 },
    { "prewitt_y",
      {  -64,  -64,  -64,  -64,
         -64,  -64,  -64,  -64,
          64,   64,   64,   64,
          64,   64,   64,   64 },
      0, 5, 11 },
    { "center_surround",
      {  -21,  -21,  -21,  -21,
         -21,   63,   63,  -21,
         -21,   63,   63,  -21,
         -21,  -21,  -21,  -21 },
      0, 5, 10 },
    { "gauss_blur",
      {   16,   32,   32,   16,
          32,   64,   64,   32,
          32,   64,   64,   32,
          16,   32,   32,   16 },
      0, 57, 15 },
    { "ridge_h",
      {  -64,  -64,  -64,  -64,
          64,   64,   64,   64,
          64,   64,   64,   64,
         -64,  -64,  -64,  -64 },
      0, 5, 11 },
    { "ridge_v",
      {  -64,   64,   64,  -64,
         -64,   64,   64,  -64,
         -64,   64,   64,  -64,
         -64,   64,   64,  -64 },
      0, 5, 11 },
};

const cam_filter_t *cam_filter(unsigned i)
{
    return &g_filters[i < CAM_N_FILTERS ? i : 0u];
}

void cam_build_job(const uint8_t *gray, eits_job_t *job)
{
    uint8_t *raw = (uint8_t *)job;

    for (uintptr_t i = 0; i < sizeof *job; i++)
        raw[i] = 0u;
    job->n_pix = 8u;                    /* 8 adjacent windows */
    job->k_blocks = 1u;                 /* 16 channels = one 4x4 window */
    job->relu_all = 0u;                 /* signed outputs */
    job->skip_rq = 0u;

    for (uint32_t p = 0; p < EITS_PIX_MAX; p++)
        for (uint32_t r = 0; r < CAM_WIN; r++)
            for (uint32_t c = 0; c < CAM_WIN; c++) {
                uint32_t g = gray[(CAM_WIN_Y0 + r) * EITS_CAM_W + CAM_WIN_X0 + CAM_WIN * p + c];
                job->src[p][0][r * CAM_WIN + c] = (int8_t)((int32_t)g - 128);
            }

    for (uint32_t e = 0; e < EITS_N_PE; e++) {
        const cam_filter_t *f = &g_filters[e];
        for (uint32_t i = 0; i < CAM_WIN * CAM_WIN; i++)
            job->wgt[0][e][i] = f->w[i];
        job->bias[e] = f->bias;
        job->rq_m[e] = f->m;
        job->rq_sh[e] = f->sh;
    }
}

#endif /* EITS_WITH_CAMERA */
