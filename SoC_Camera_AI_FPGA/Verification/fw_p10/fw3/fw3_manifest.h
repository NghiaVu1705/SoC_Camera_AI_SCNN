/*
 * fw3_manifest.h - reader of the stream manifests written by fw3_gen.py (format "fw3 stream manifest v1"):
 *   STREAM name frame model nheads nrecs binfile verdict consumed [code]
 *   HEAD node C H W tensorfile|-
 *   REC off len model flags frame node group C H W byte_len tile_y tile_x crc chk_ok frag_ok crc_ok lanes pixels cols rows
 *   END
 * verdict: ok | reject | incomplete (what the reference acceptor of fw3_oracle.py says about the whole stream), consumed =
 * records accepted before the first error.  chk_ok / frag_ok / crc_ok are the per-record API expectations (see rec_expect()).
 */
#ifndef FW3_MANIFEST_H
#define FW3_MANIFEST_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint32_t off, len;
    uint32_t model, flags, frame, node, group, C, H, W, byte_len, ty, tx, crc;
    int chk_ok, frag_ok, crc_ok, lanes, pixels, cols, rows;
} MRec;

typedef struct {
    uint32_t node, C, H, W;
    char tfile[160];
} MHead;

typedef struct {
    char name[128];
    uint32_t frame, model;
    unsigned nheads, nrecs;
    char bin[64];
    char verdict[16];
    unsigned consumed;
    char code[16];              /* expected error name of a rejected stream ('-' = not pinned) */
    MHead head[4];
    MRec *rec;
} MStream;

typedef struct {
    MStream *s;
    unsigned n;
} MSet;

static MSet manifest_load(const char *path)
{
    MSet set = { NULL, 0 };
    FILE *f = fopen(path, "r");
    if (!f) {
        printf("FW3: cannot open manifest %s\n", path);
        exit(3);
    }
    char line[512];
    unsigned cap = 0;
    MStream *cur = NULL;
    unsigned hi = 0, ri = 0;
    while (fgets(line, sizeof line, f)) {
        if (line[0] == '#' || line[0] == '\n')
            continue;
        if (strncmp(line, "STREAM ", 7) == 0) {
            if (set.n == cap) {
                cap = cap ? cap * 2u : 256u;
                set.s = (MStream *)realloc(set.s, cap * sizeof(MStream));
            }
            cur = &set.s[set.n++];
            memset(cur, 0, sizeof *cur);
            unsigned nh, nr, consumed;
            strcpy(cur->code, "-");
            if (sscanf(line, "STREAM %127s %u %u %u %u %63s %15s %u %15s", cur->name, &cur->frame, &cur->model, &nh, &nr, cur->bin,
                       cur->verdict, &consumed, cur->code) < 8 || nh > 4u) {
                printf("FW3: bad STREAM line: %s", line);
                exit(3);
            }
            cur->nheads = nh;
            cur->nrecs = nr;
            cur->consumed = consumed;
            cur->rec = (MRec *)calloc(nr ? nr : 1u, sizeof(MRec));
            hi = ri = 0;
        } else if (strncmp(line, "HEAD ", 5) == 0 && cur && hi < 4u) {
            MHead *h = &cur->head[hi++];
            if (sscanf(line, "HEAD %u %u %u %u %159s", &h->node, &h->C, &h->H, &h->W, h->tfile) != 5) {
                printf("FW3: bad HEAD line: %s", line);
                exit(3);
            }
        } else if (strncmp(line, "REC ", 4) == 0 && cur && ri < cur->nrecs) {
            MRec *r = &cur->rec[ri++];
            if (sscanf(line, "REC %u %u %u %u %u %u %u %u %u %u %u %u %u %u %d %d %d %d %d %d %d", &r->off, &r->len, &r->model,
                       &r->flags, &r->frame, &r->node, &r->group, &r->C, &r->H, &r->W, &r->byte_len, &r->ty, &r->tx, &r->crc,
                       &r->chk_ok, &r->frag_ok, &r->crc_ok, &r->lanes, &r->pixels, &r->cols, &r->rows) != 21) {
                printf("FW3: bad REC line: %s", line);
                exit(3);
            }
        }
    }
    fclose(f);
    return set;
}

#endif /* FW3_MANIFEST_H */
