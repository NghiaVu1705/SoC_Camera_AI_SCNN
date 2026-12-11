/*
 * t_consts.c - the macros of src/eits_decode_consts.h as the C compiler sees them, against the values the oracle derived from
 * the contract meta.json files (consts_expect.txt) and against the macro list of consts_table.inc (one row per expected macro:
 * a missing or mistyped macro is a compile error).  Usage: t_consts <vector dir>
 */
#include <math.h>

#include "fw3_check.h"
#include "eits_decode_consts.h"

typedef struct {
    const char *name;
    int is_int;
    int64_t v;
    const char *s;
} ConstRow;

#include "consts_table.inc"

static const uint32_t veh_units[] = EITS_DECODE_VEH_UNIT_Q32;
static const uint32_t rid_units[] = EITS_DECODE_RID_UNIT_Q32;
static const uint32_t plate_units[] = EITS_DECODE_PLATE_UNIT_Q32;
static const char *const helmet_names[] = EITS_DECODE_HELMET_CLASS_NAMES;
static const char *const class_names[] = EITS_DECODE_CLASS_NAMES;

static const ConstRow *find(const char *n)
{
    for (unsigned i = 0; i < sizeof g_rows / sizeof g_rows[0]; i++)
        if (strcmp(g_rows[i].name, n) == 0)
            return &g_rows[i];
    return NULL;
}

int main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    char p[600];
    snprintf(p, sizeof p, "%s/consts_expect.txt", argv[1]);
    FILE *f = fopen(p, "r");
    if (!f) {
        printf("FW3: cannot open %s\n", p);
        return 3;
    }
    char line[1024];
    unsigned seen = 0;
    while (fgets(line, sizeof line, f)) {
        char kind = line[0], name[96];
        char *rest = line + 2;
        int adv = 0;
        if (kind == 'N') {
            char a[40], b[40], c[40];
            sscanf(rest, "%*s %39s %39s %39s", a, b, c);
            CHECK(strcmp(helmet_names[0], a) == 0 && strcmp(helmet_names[1], b) == 0 && strcmp(helmet_names[2], c) == 0,
                  "helmet class order %s %s %s", helmet_names[0], helmet_names[1], helmet_names[2]);
            continue;
        }
        sscanf(rest, "%95s%n", name, &adv);
        rest += adv;
        if (kind == 'A') {
            const uint32_t *arr = strcmp(name, "EITS_DECODE_VEH_UNIT_Q32") == 0 ? veh_units
                                  : strcmp(name, "EITS_DECODE_RID_UNIT_Q32") == 0 ? rid_units : plate_units;
            unsigned n = strcmp(name, "EITS_DECODE_VEH_UNIT_Q32") == 0 ? (unsigned)(sizeof veh_units / 4)
                         : strcmp(name, "EITS_DECODE_RID_UNIT_Q32") == 0 ? (unsigned)(sizeof rid_units / 4)
                                                                         : (unsigned)(sizeof plate_units / 4);
            unsigned k = 0;
            double real;
            while (sscanf(rest, "%lf%n", &real, &adv) == 1) {
                rest += adv;
                CHECK(k < n, "%s: more units in the contract than in the header", name);
                if (k < n) {
                    double want = real * 4294967296.0;
                    CHECK(fabs((double)arr[k] - want) <= 0.5 + 1e-6, "%s[%u] = %u, contract %.4f", name, k, arr[k], want);
                }
                k++;
            }
            CHECK(k == n, "%s has %u units, the contract %u", name, n, k);
            seen++;
            continue;
        }
        const ConstRow *r = find(name);
        CHECK(r != NULL, "%s missing from the table", name);
        if (!r)
            continue;
        seen++;
        if (kind == 'I') {
            long long want = atoll(rest);
            CHECK(r->v == want, "%s = %lld, contract says %lld", name, (long long)r->v, want);
        } else if (kind == 'Q') {
            double real = atof(rest);
            CHECK(fabs((double)r->v - real * 4294967296.0) <= 0.5 + 1e-6, "%s = %lld, contract %.4f", name, (long long)r->v,
                  real * 4294967296.0);
        } else if (kind == 'S') {
            while (*rest == ' ')
                rest++;
            size_t l = strlen(rest);
            while (l && (rest[l - 1] == '\n' || rest[l - 1] == '\r'))
                rest[--l] = '\0';
            CHECK(r->s && strcmp(r->s, rest) == 0, "%s = '%s', contract says '%s'", name, r->s ? r->s : "(null)", rest);
        }
    }
    fclose(f);
    CHECK(seen >= 60, "macro coverage: %u", seen);
    /* class ids of the firmware (names are channel / head names of the contract) */
    CHECK(EITS_DECODE_CLASS_VEHICLE == 0u && EITS_DECODE_CLASS_MOTORCYCLE == 1u && EITS_DECODE_CLASS_RIDER == 2u &&
              EITS_DECODE_CLASS_HEAD == 3u && EITS_DECODE_CLASS_PLATE == 4u && EITS_DECODE_CLASS_COUNT == 5u,
          "detection class ids");
    CHECK(strcmp(class_names[0], "vehicle") == 0 && strcmp(class_names[1], "motorcycle") == 0 && strcmp(class_names[2], "rider") == 0 &&
              strcmp(class_names[3], "head") == 0 && strcmp(class_names[4], "plate") == 0, "class names");
    CHECK(EITS_DECODE_PEAK_RADIUS == 1u, "3x3 peak");
    /* policy values: documented as not coming from the contract; sanity only */
    CHECK(EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16 == 32768, "policy threshold 1/2");
    CHECK(EITS_DECODE_POLICY_TOPK_VEHICLE >= 1u && EITS_DECODE_POLICY_TOPK_RIDER >= 1u && EITS_DECODE_POLICY_TOPK_HEAD >= 1u &&
              EITS_DECODE_POLICY_TOPK_PLATE >= 1u && EITS_DECODE_POLICY_TOPK_VEHICLE <= 64u, "policy top-k within the 64 tracks");
    printf("t_consts: %u macros / tables checked\n", seen);
    return fw3_verdict("FW3-T-CONSTS");
}
