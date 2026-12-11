/*
 * t_roi.c - verification of src/eits_p10_roi.c (F6-11: helmet argmax, plate corners + PRE_HOMO homography, OCR greedy CTC)
 * against roi_ref.txt written by fw3_oracle.py (golden heads, synthetic heads, exact rational homography solver).
 * Usage: t_roi <vector dir>.  Built plain and with -DT_BUS -DEITS_DECODE_BUS_MODEL (tensor behind the AHB64 model).
 */
#include <math.h>

#include "fw3_check.h"
#ifdef T_BUS
#include "fw3_bus.h"
#endif

#include "eits_p10_roi.h"

#ifdef T_BUS
#define TBASE 0x10000000u
static int32_t *place(const void *data, size_t bytes)
{
    bus_unmap_all();
    uint8_t *m = bus_map(TBASE, (bytes + 4095u) & ~4095u, "tensor");
    memcpy(m, data, bytes);
    bus_clear_counters();
    return (int32_t *)(uintptr_t)TBASE;
}
static void release(int32_t *p) { (void)p; }
#else
static int32_t *place(const void *data, size_t bytes)
{
    int32_t *p = (int32_t *)malloc(bytes + 8u);
    memcpy(p, data, bytes);
    return p;
}
static void release(int32_t *p) { free(p); }
#endif

static unsigned long g_helmet, g_ocr, g_plate, g_homo, g_bad_homo;
static double g_max_corner_lsb, g_max_homo_lsb, g_max_map_err, g_max_bias, g_max_excess = -1e9;

static int32_t *tensor_file(const char *dir, const char *name, size_t *bytes)
{
    char p[600];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    uint8_t *b = fw3_slurp(p, bytes);
    int32_t *t = place(b, *bytes);
    free(b);
    return t;
}

static void test_helmet_line(const char *name, int32_t l0, int32_t l1, int32_t l2, int cls, int tie, uint32_t margin)
{
    int32_t l[3] = { l0, l1, l2 };
    int32_t *p = place(l, sizeof l);
    EitsP10HelmetResult r;
    memset(&r, 0xAB, sizeof r);
    int rc = eits_p10_roi_helmet(p, &r);
    CHECK(rc == 0, "helmet %s: rc %d", name, rc);
    if (rc == 0) {
        CHECK(r.cls == cls, "helmet %s [%d %d %d]: class %u want %d", name, l0, l1, l2, r.cls, cls);
        CHECK(r.tie == tie, "helmet %s: tie %u want %d", name, r.tie, tie);
        CHECK(r.margin == margin, "helmet %s [%d %d %d]: margin %u want %u", name, l0, l1, l2, r.margin, margin);
    }
#ifdef T_BUS
    CHECK(g_bus.err == 0 && g_bus.rd >= 3 && g_bus.rd <= 12, "helmet %s: %lu bridge reads, %lu errors", name, g_bus.rd, g_bus.err);
#endif
    release(p);
    g_helmet++;
}

static void test_ocr_line(const char *dir, const char *name, const char *file, const char *text, int length, int tie, uint32_t min_margin,
                          const int *sym)
{
    size_t n;
    int32_t *p = tensor_file(dir, file, &n);
    EitsP10OcrResult r;
    memset(&r, 0xAB, sizeof r);
    int rc = eits_p10_roi_ocr(p, &r);
    CHECK(rc == 0, "ocr %s: rc %d", name, rc);
    if (rc == 0) {
        CHECK(strcmp(r.text, text) == 0, "ocr %s: text '%s' want '%s'", name, r.text, text);
        CHECK(r.length == length && strlen(r.text) == (size_t)length, "ocr %s: length %u want %d", name, r.length, length);
        CHECK(((r.flags & EITS_P10_OCR_FLAG_TIE) != 0) == (tie != 0), "ocr %s: tie flag %02x want %d", name, r.flags, tie);
        CHECK(((r.flags & EITS_P10_OCR_FLAG_EMPTY) != 0) == (length == 0), "ocr %s: empty flag %02x", name, r.flags);
        CHECK(((r.flags & EITS_P10_OCR_FLAG_FITS_EVENT) != 0) == (length <= 23), "ocr %s: fits-event flag %02x for %d characters", name,
              r.flags, length);
        CHECK(r.min_margin == min_margin, "ocr %s: min_margin %u want %u", name, r.min_margin, min_margin);
        for (int s = 0; s < 40; s++)
            CHECK(r.symbols[s] == sym[s], "ocr %s: symbol[%d] %u want %d", name, s, r.symbols[s], sym[s]);
        CHECK(r.text[length] == '\0', "ocr %s: NUL terminated", name);
    }
#ifdef T_BUS
    CHECK(g_bus.err == 0 && g_bus.rd <= 36ul * 40ul + 16ul, "ocr %s: %lu bridge reads, %lu errors (a tensor is 1,440 words)", name, g_bus.rd,
          g_bus.err);
#endif
    release(p);
    g_ocr++;
}

static void test_plate_line(const char *dir, const char *name, const char *file, int cell, int objraw, double score, int readable,
                            int valid, const double *corner)
{
    size_t n;
    int32_t *p = tensor_file(dir, file, &n);
    EitsP10PlateResult r;
    memset(&r, 0xAB, sizeof r);
    int rc = eits_p10_roi_plate(p, &r);
    CHECK(rc == 0, "plate %s: rc %d", name, rc);
    if (rc == 0) {
        CHECK(r.cell == cell, "plate %s: cell %u want %d", name, r.cell, cell);
        CHECK(r.objectness_raw == objraw, "plate %s: objectness %d want %d", name, r.objectness_raw, objraw);
        CHECK(abs(r.score_q16 - (int)floor(score * 65536.0 + 0.5)) <= 8, "plate %s: score %d vs real %.6f", name, r.score_q16, score);
        CHECK(r.readable == readable, "plate %s: readable %u want %d", name, r.readable, readable);
        CHECK(r.valid == valid, "plate %s: valid %u want %d", name, r.valid, valid);
        for (int k = 0; k < 4; k++)
            for (int c = 0; c < 2; c++) {
                double want = corner[2 * k + c] * 65536.0;
                double d = fabs((double)r.corner_q16[k][c] - want);
                if (d > g_max_corner_lsb)
                    g_max_corner_lsb = d;
                CHECK(d <= 16.0, "plate %s: corner %d.%c = %d (%.3f) vs exact %.3f (%.2f LSB off)", name, k, c ? 'y' : 'x', r.corner_q16[k][c],
                      r.corner_q16[k][c] / 65536.0, want / 65536.0, d);
            }
    }
#ifdef T_BUS
    CHECK(g_bus.err == 0 && g_bus.rd <= 16ul * 24ul + 20ul, "plate %s: %lu bridge reads, %lu errors", name, g_bus.rd, g_bus.err);
#endif
    release(p);
    g_plate++;
}

/* PRE_HOMO oracle: Verification/oracle/preprocess_ref.py homography_q16_16 (div_rne) in integer arithmetic */
static int64_t div_rne(int64_t a, int64_t b)
{
    int neg = (a < 0) != (b < 0);
    uint64_t A = (uint64_t)(a < 0 ? -a : a), B = (uint64_t)(b < 0 ? -b : b);
    uint64_t q = A / B, r = A % B;
    if (2u * r >= B)
        q++;
    return neg ? -(int64_t)q : (int64_t)q;
}

static int pixel_map(const int32_t *h, int x, int y, int *hx, int *hy)
{
    int64_t den = (int64_t)h[6] * x + (int64_t)h[7] * y + 65536;
    if (den == 0)
        return -1;
    int64_t xn = (int64_t)h[0] * x + (int64_t)h[1] * y + h[2];
    int64_t yn = (int64_t)h[3] * x + (int64_t)h[4] * y + h[5];
    *hx = (int)div_rne(xn, den);
    *hy = (int)div_rne(yn, den);
    return 0;
}

static void test_homo_line(const char *name, int dw, int dh, const int *cq, const double *exact_h, double ideal_err, double ideal_bias,
                           double ideal_corner)
{
    EitsP10PlateResult pr;
    memset(&pr, 0, sizeof pr);
    for (int k = 0; k < 4; k++) {
        pr.corner_q16[k][0] = cq[2 * k];
        pr.corner_q16[k][1] = cq[2 * k + 1];
    }
    pr.objectness_raw = 100;
    EitsP10Homography h;
    memset(&h, 0xAB, sizeof h);
    int rc = eits_p10_roi_plate_homography(&pr, (uint32_t)dw, (uint32_t)dh, &h);
    CHECK(rc == 0, "homography %s: rc %d", name, rc);
    g_homo++;
    if (rc != 0)
        return;
    double worst = 0;
    for (int i = 0; i < 8; i++) {
        double d = fabs((double)h.h[i] - exact_h[i]);
        if (d > worst)
            worst = d;
        /* the perspective terms h6/h7 are multiplied by x*hx, i.e. by up to ~36,000 in pixel space: they get 1 LSB (the ideal
         * rounding is 0.5), the affine terms 8 LSB (their weight is at most 192) */
        CHECK(d <= (i >= 6 ? 1.0 : 8.0), "homography %s: h%d = %d, exact %.3f (%.2f LSB away)", name, i, h.h[i], exact_h[i], d);
    }
    if (worst > g_max_homo_lsb)
        g_max_homo_lsb = worst;
    /* the firmware's coefficient set applied in real arithmetic against the exact projective map: this measures the
     * coefficient error alone (the preprocess block rounds the result to an integer pixel afterwards, which adds at most 0.5) */
    double sx = 0, sy = 0, mx = 0;
    unsigned cnt = 0;
    for (int y = 0; y < dh; y += 5)
        for (int x = 0; x < dw; x += 7) {
            double fden = h.h[6] / 65536.0 * x + h.h[7] / 65536.0 * y + 1.0;
            double fx = (h.h[0] / 65536.0 * x + h.h[1] / 65536.0 * y + h.h[2] / 65536.0) / fden;
            double fy = (h.h[3] / 65536.0 * x + h.h[4] / 65536.0 * y + h.h[5] / 65536.0) / fden;
            double den = exact_h[6] / 65536.0 * x + exact_h[7] / 65536.0 * y + 1.0;
            double ex = (exact_h[0] / 65536.0 * x + exact_h[1] / 65536.0 * y + exact_h[2] / 65536.0) / den;
            double ey = (exact_h[3] / 65536.0 * x + exact_h[4] / 65536.0 * y + exact_h[5] / 65536.0) / den;
            double dx = fx - ex, dy = fy - ey;
            sx += dx;
            sy += dy;
            if (fabs(dx) > mx) mx = fabs(dx);
            if (fabs(dy) > mx) mx = fabs(dy);
            cnt++;
            /* and the integer pixel the preprocess block would fetch (div_rne) is the real map rounded */
            int hx, hy;
            if (pixel_map(h.h, x, y, &hx, &hy)) {
                CHECK(0, "homography %s: zero denominator at (%d,%d)", name, x, y);
            } else {
                CHECK(fabs(hx - fx) <= 0.5 + 1e-3 && fabs(hy - fy) <= 0.5 + 1e-3, "homography %s: integer map (%d,%d) vs real (%.3f,%.3f) at (%d,%d)",
                      name, hx, hy, fx, fy, x, y);
            }
        }
    double bias = fmax(fabs(sx / cnt), fabs(sy / cnt));
    if (mx - ideal_err > g_max_excess) g_max_excess = mx - ideal_err;
    if (mx > g_max_map_err) g_max_map_err = mx;
    if (bias > g_max_bias) g_max_bias = bias;
    CHECK(mx <= ideal_err + 0.3, "homography %s: coefficients map a pixel %.3f px away from the exact projective map (ideal rounding of the exact coefficients to Q16.16: %.3f)", name, mx, ideal_err);
    CHECK(bias <= ideal_bias + 0.2, "homography %s: systematic offset %.3f px (ideal rounding %.3f; a half-pixel convention error is 0.5)", name, bias, ideal_bias);
    /* the four corners of the output rectangle (continuous coordinates) land on the plate corners */
    double cx[4] = { 0, (double)dw, (double)dw, 0 }, cy[4] = { 0, 0, (double)dh, (double)dh };
    for (int k = 0; k < 4; k++) {
        double u = cx[k] - 0.5, v = cy[k] - 0.5;      /* pixel index coordinates of the rectangle corner */
        double den = h.h[6] / 65536.0 * u + h.h[7] / 65536.0 * v + 1.0;
        double px = (h.h[0] / 65536.0 * u + h.h[1] / 65536.0 * v + h.h[2] / 65536.0) / den + 0.5;
        double py = (h.h[3] / 65536.0 * u + h.h[4] / 65536.0 * v + h.h[5] / 65536.0) / den + 0.5;
        CHECK(fabs(px - cq[2 * k] / 65536.0) <= ideal_corner + 0.3 && fabs(py - cq[2 * k + 1] / 65536.0) <= ideal_corner + 0.3,
              "homography %s: rectangle corner %d maps to (%.3f, %.3f), plate corner (%.3f, %.3f) (ideal rounding misses by %.3f)", name, k, px, py,
              cq[2 * k] / 65536.0, cq[2 * k + 1] / 65536.0, ideal_corner);
    }
}

static void test_homo_bad(const char *name, int dw, int dh, const int *cq, const char *kind)
{
    EitsP10PlateResult pr;
    memset(&pr, 0, sizeof pr);
    for (int k = 0; k < 4; k++) {
        pr.corner_q16[k][0] = cq[2 * k];
        pr.corner_q16[k][1] = cq[2 * k + 1];
    }
    EitsP10Homography h;
    int rc = eits_p10_roi_plate_homography(&pr, (uint32_t)dw, (uint32_t)dh, &h);
    int want = strcmp(kind, "range") == 0 ? EITS_P10_HOMO_E_RANGE : EITS_P10_HOMO_E_DEGENERATE;
    CHECK(rc == want, "homography %s must be refused with %d, got %d", name, want, rc);
    g_bad_homo++;
}

static void test_argument_errors(void)
{
    int32_t t[3 * 16 * 24];
    memset(t, 0, sizeof t);
    int32_t *p = place(t, sizeof t);
    EitsP10HelmetResult hr;
    EitsP10PlateResult pr;
    EitsP10OcrResult orr;
    EitsP10Homography hh;
    CHECK(eits_p10_roi_helmet(NULL, &hr) == -1 && eits_p10_roi_helmet(p, NULL) == -1, "helmet NULL arguments");
    CHECK(eits_p10_roi_plate(NULL, &pr) == -1 && eits_p10_roi_plate(p, NULL) == -1, "plate NULL arguments");
    CHECK(eits_p10_roi_ocr(NULL, &orr) == -1 && eits_p10_roi_ocr(p, NULL) == -1, "ocr NULL arguments");
    memset(&pr, 0, sizeof pr);
    CHECK(eits_p10_roi_plate_homography(NULL, 192, 128, &hh) == EITS_P10_HOMO_E_ARG, "homography NULL plate");
    CHECK(eits_p10_roi_plate_homography(&pr, 192, 128, NULL) == EITS_P10_HOMO_E_ARG, "homography NULL output");
    CHECK(eits_p10_roi_plate_homography(&pr, 0, 128, &hh) == EITS_P10_HOMO_E_ARG, "homography width 0");
    CHECK(eits_p10_roi_plate_homography(&pr, 192, 0, &hh) == EITS_P10_HOMO_E_ARG, "homography height 0");
    const char *hn[] = { "helmet", "no_helmet", "unverifiable" };
    for (unsigned k = 0; k < 3; k++)
        CHECK(strcmp(eits_p10_roi_helmet_name(k), hn[k]) == 0, "helmet name %u", k);
    CHECK(strcmp(eits_p10_roi_helmet_name(3), "?") == 0 && strcmp(eits_p10_roi_helmet_name(255), "?") == 0, "helmet name outside the table");
    CHECK(EITS_P10_OCR_BLANK == 35 && EITS_P10_OCR_STEPS == 40 && EITS_P10_OCR_CLASSES == 36, "OCR geometry 36 classes x 40 steps, blank 35");
    release(p);
}

/* all-equal OCR/helmet inputs and the extreme values: ties go to the lowest index, margins do not overflow */
static void test_ocr_corner_cases(void)
{
    static int32_t raw[36 * 40];
    const char *alpha = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ";
    /* A, blank, A, A, blank, B -> "AAB" (repeat collapses unless a blank separates; the blank updates 'previous') */
    for (int i = 0; i < 36 * 40; i++)
        raw[i] = -1000;
    int seq[40] = { 10, 35, 10, 10, 35, 11, 11, 35, 35, 12 };
    for (int s = 10; s < 40; s++)
        seq[s] = 35;
    for (int s = 0; s < 40; s++)
        raw[seq[s] * 40 + s] = 5000;
    int32_t *p = place(raw, sizeof raw);
    EitsP10OcrResult r;
    CHECK(eits_p10_roi_ocr(p, &r) == 0, "ocr corner 1");
    CHECK(strcmp(r.text, "AABC") == 0, "blank separates repeats: '%s' want 'AABC'", r.text);
    CHECK(r.min_margin == 6000u, "min margin %u want 6000", r.min_margin);
    CHECK((r.flags & EITS_P10_OCR_FLAG_TIE) == 0 && (r.flags & EITS_P10_OCR_FLAG_FITS_EVENT) != 0, "flags %02x", r.flags);
    release(p);
    /* all classes equal at every step: class 0 wins every step ('0' collapses to one character), tie flag, margin 0 */
    for (int i = 0; i < 36 * 40; i++)
        raw[i] = 7;
    p = place(raw, sizeof raw);
    CHECK(eits_p10_roi_ocr(p, &r) == 0, "ocr corner 2");
    CHECK(strcmp(r.text, "0") == 0 && r.length == 1 && (r.flags & EITS_P10_OCR_FLAG_TIE) && r.min_margin == 0u,
          "all equal: text '%s' flags %02x margin %u", r.text, r.flags, r.min_margin);
    release(p);
    /* all steps blank: empty */
    for (int i = 0; i < 36 * 40; i++)
        raw[i] = 0;
    for (int s = 0; s < 40; s++)
        raw[35 * 40 + s] = 1;
    p = place(raw, sizeof raw);
    CHECK(eits_p10_roi_ocr(p, &r) == 0 && r.length == 0 && r.text[0] == '\0' && (r.flags & EITS_P10_OCR_FLAG_EMPTY), "empty text");
    release(p);
    /* full-length text: 40 distinct characters is impossible with 35 non-blank classes only when repeated; alternate 0/1 */
    for (int i = 0; i < 36 * 40; i++)
        raw[i] = INT32_MIN;
    for (int s = 0; s < 40; s++)
        raw[(s % 2) * 40 + s] = INT32_MAX;
    p = place(raw, sizeof raw);
    CHECK(eits_p10_roi_ocr(p, &r) == 0 && r.length == 40 && strlen(r.text) == 40 && !(r.flags & EITS_P10_OCR_FLAG_FITS_EVENT),
          "40 characters do not fit the event field (length %u flags %02x)", r.length, r.flags);
    CHECK(r.min_margin == 0xFFFFFFFFu, "margin INT32_MAX - INT32_MIN = 0xFFFFFFFF (got %u)", r.min_margin);
    CHECK(r.text[0] == alpha[0] && r.text[1] == alpha[1], "alternating characters");
    release(p);
    /* 23 characters fit the 23-byte plate field of the event packet, 24 do not */
    for (int fit = 23; fit <= 24; fit++) {
        for (int i = 0; i < 36 * 40; i++)
            raw[i] = -5;
        for (int s = 0; s < 40; s++)
            raw[35 * 40 + s] = 9;
        for (int k = 0; k < fit; k++)
            raw[(k % 2) * 40 + k] = 100;                  /* classes 0,1,0,1,... on consecutive steps, then blanks */
        p = place(raw, sizeof raw);
        CHECK(eits_p10_roi_ocr(p, &r) == 0 && r.length == fit, "length %u want %d", r.length, fit);
        CHECK(((r.flags & EITS_P10_OCR_FLAG_FITS_EVENT) != 0) == (fit <= 23), "%d characters: fits flag %02x", fit, r.flags);
        release(p);
    }
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        printf("usage: t_roi <vector dir>\n");
        return 2;
    }
#ifdef T_BUS
    if (bus_install() != 0) {
        printf("FW3: cannot install the bridge model\n");
        return 3;
    }
#endif
    char path[600];
    snprintf(path, sizeof path, "%s/roi_ref.txt", argv[1]);
    FILE *f = fopen(path, "r");
    if (!f) {
        printf("FW3: cannot open %s\n", path);
        return 3;
    }
    test_argument_errors();
    test_ocr_corner_cases();
    char line[2048];
    char hn[3][40] = { "", "", "" };
    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#' || line[0] == '\n')
            continue;
        if (strncmp(line, "HELMET_NAMES", 12) == 0) {
            sscanf(line, "HELMET_NAMES %39s %39s %39s", hn[0], hn[1], hn[2]);
            for (unsigned k = 0; k < 3; k++)
                CHECK(strcmp(eits_p10_roi_helmet_name(k), hn[k]) == 0, "helmet class %u is '%s' in the contract, firmware says '%s'", k, hn[k],
                      eits_p10_roi_helmet_name(k));
        } else if (strncmp(line, "HELMET ", 7) == 0) {
            char name[64];
            int l0, l1, l2, cls, tie;
            unsigned margin;
            if (sscanf(line, "HELMET %63s %d %d %d %d %d %u", name, &l0, &l1, &l2, &cls, &tie, &margin) != 7) {
                printf("bad line %s", line);
                return 3;
            }
            test_helmet_line(name, l0, l1, l2, cls, tie, margin);
        } else if (strncmp(line, "OCR ", 4) == 0) {
            char name[64], file[128], text[64];
            int length, tie, sym[40];
            unsigned margin;
            char *p = line + 4;
            int adv;
            sscanf(p, "%63s %127s %63s %d %d %u%n", name, file, text, &length, &tie, &margin, &adv);
            p += adv;
            for (int s = 0; s < 40; s++) {
                sscanf(p, "%d%n", &sym[s], &adv);
                p += adv;
            }
            if (strcmp(text, "-") == 0)
                text[0] = '\0';
            test_ocr_line(argv[1], name, file, text, length, tie, margin, sym);
        } else if (strncmp(line, "PLATE ", 6) == 0) {
            char name[64], file[128];
            int cell, row, col, objraw, readable, valid;
            double score, corner[8];
            if (sscanf(line, "PLATE %63s %127s %d %d %d %d %lf %d %d %lf %lf %lf %lf %lf %lf %lf %lf", name, file, &cell, &row, &col, &objraw,
                       &score, &readable, &valid, &corner[0], &corner[1], &corner[2], &corner[3], &corner[4], &corner[5], &corner[6],
                       &corner[7]) != 17) {
                printf("bad line %s", line);
                return 3;
            }
            test_plate_line(argv[1], name, file, cell, objraw, score, readable, valid, corner);
        } else if (strncmp(line, "HOMOFAR ", 8) == 0) {
            /* eits_p10_roi.h documents E_RANGE as 'a corner is outside +-4096 pixels'; a corner at 700 px is inside that */
            char name[64];
            int dw, dh, cq[8];
            if (sscanf(line, "HOMOFAR %63s %d %d %d %d %d %d %d %d %d %d", name, &dw, &dh, &cq[0], &cq[1], &cq[2], &cq[3], &cq[4], &cq[5], &cq[6],
                       &cq[7]) != 11) {
                printf("bad line %s", line);
                return 3;
            }
            EitsP10PlateResult pr;
            memset(&pr, 0, sizeof pr);
            for (int k = 0; k < 4; k++) {
                pr.corner_q16[k][0] = cq[2 * k];
                pr.corner_q16[k][1] = cq[2 * k + 1];
            }
            EitsP10Homography hh;
            int rc = eits_p10_roi_plate_homography(&pr, (uint32_t)dw, (uint32_t)dh, &hh);
            OBSERVE(rc == 0, "homography of a quad at x = 600..700 px returns %d (E_RANGE = %d): eits_p10_roi.h documents the range as +-4096 px, the code refuses |coordinate| >= 512 px", rc,
                    EITS_P10_HOMO_E_RANGE);
        } else if (strncmp(line, "HOMOBAD ", 8) == 0) {
            char name[64], kind[32];
            int dw, dh, cq[8];
            if (sscanf(line, "HOMOBAD %63s %d %d %d %d %d %d %d %d %d %d %31s", name, &dw, &dh, &cq[0], &cq[1], &cq[2], &cq[3], &cq[4], &cq[5],
                       &cq[6], &cq[7], kind) != 12) {
                printf("bad line %s", line);
                return 3;
            }
            test_homo_bad(name, dw, dh, cq, kind);
        } else if (strncmp(line, "HOMO ", 5) == 0) {
            char name[64];
            int dw, dh, cq[8];
            double h[8], ie, ib, ic;
            if (sscanf(line, "HOMO %63s %d %d %d %d %d %d %d %d %d %d %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf", name, &dw, &dh, &cq[0], &cq[1], &cq[2],
                       &cq[3], &cq[4], &cq[5], &cq[6], &cq[7], &h[0], &h[1], &h[2], &h[3], &h[4], &h[5], &h[6], &h[7], &ie, &ib, &ic) != 22) {
                printf("bad line %s", line);
                return 3;
            }
            test_homo_line(name, dw, dh, cq, h, ie, ib, ic);
        }
    }
    fclose(f);
    printf("t_roi: helmet=%lu ocr=%lu plate=%lu homography=%lu refused=%lu | max corner error %.2f LSB, max homography coefficient error %.2f LSB, "
           "max pixel-map error %.3f px (largest excess over the ideal rounding %.3f px), max bias %.4f px\n", g_helmet, g_ocr, g_plate, g_homo, g_bad_homo, g_max_corner_lsb, g_max_homo_lsb,
           g_max_map_err, g_max_excess, g_max_bias);
    CHECK(g_helmet >= 400 && g_ocr >= 60 && g_plate >= 20 && g_homo >= 40 && g_bad_homo >= 8, "coverage of the reference file");
    return fw3_verdict(
#ifdef T_BUS
        "FW3-T-ROI-BUS"
#else
        "FW3-T-ROI"
#endif
    );
}
