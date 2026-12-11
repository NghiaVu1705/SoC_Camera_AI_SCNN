"""fixes.py - minimal textual fixes, one group per recorded deviation (data only).

icd_selftest.py applies a group's edits to a throw-away copy of the pristine as-built tree and
checks that exactly the IDs of that group turn from FAIL to PASS (and that applying every group
leaves zero FAIL).  The edits are *checker fixtures*: they make the source say the right thing so
the corresponding check can pass; they are not proposed RTL/firmware changes and the copies are
never compiled into anything.

Edit operations:
  ("sub", old, new)          replace exactly one occurrence of old
  ("sub2", old, new)         replace exactly two occurrences
  ("write", content)         replace the whole file (or create it)
Paths are relative to the package root.
"""

CSR = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_csr.v"
DRAIN = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_output_drain.v"
ENGTOP = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_engine_top_full.v"
ARB = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_arb.v"
LOADER = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_record_loader.v"
TOPP10 = "SoC_Camera_AI_FPGA/src/rtl_soc/eits_soc_top_p10.v"
FWS = "SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/"
FWT = "SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tools/"
FWTESTS = "SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/tests/"

MEM_C_WORDWISE = """/* mem.c - word-wise primitives (checker fixture) */
#include <stddef.h>
#include <stdint.h>
void *memset(void *dst, int c, size_t n);
void *memcpy(void *dst, const void *src, size_t n);
void *memmove(void *dst, const void *src, size_t n);
int   memcmp(const void *a, const void *b, size_t n);
void *memset(void *dst, int c, size_t n)
{
    uint32_t *d = (uint32_t *)dst;
    uint32_t w = (uint32_t)(uint8_t)c * 0x01010101u;
    for (size_t i = 0; i < n / 4u; i++)
        d[i] = w;
    return dst;
}
void *memcpy(void *dst, const void *src, size_t n)
{
    uint32_t *d = (uint32_t *)dst;
    const uint32_t *s = (const uint32_t *)src;
    for (size_t i = 0; i < n / 4u; i++)
        d[i] = s[i];
    return dst;
}
void *memmove(void *dst, const void *src, size_t n)
{
    return memcpy(dst, src, n);
}
int memcmp(const void *a, const void *b, size_t n)
{
    const uint32_t *x = (const uint32_t *)a;
    const uint32_t *y = (const uint32_t *)b;
    for (size_t i = 0; i < n / 4u; i++)
        if (x[i] != y[i])
            return x[i] < y[i] ? -1 : 1;
    return 0;
}
"""

# DDR-safe primitives in the shape of the P10 firmware: DDR operands go to word-granular helpers,
# the byte loops live in static helpers that DDR operands never reach; the V0/V1/V2 byte loops stay
# in the other branch of the EITS_P10_FW conditional.
MEM_C_HEAD = """/* mem.c - DDR-safe primitives (checker fixture) */
#include <stddef.h>
void *memset(void *dst, int c, size_t n);
void *memcpy(void *dst, const void *src, size_t n);
void *memmove(void *dst, const void *src, size_t n);
int   memcmp(const void *a, const void *b, size_t n);
"""
MEM_C_P10 = """#include <stdint.h>
#include "eits_p10_mem.h"
#ifndef EITS_MEM_IS_DDR
#define EITS_MEM_IS_DDR(p)  ((uintptr_t)(p) < EITS_P10_DDR_WINDOW_END)
#endif
static void local_fill(void *dst, int c, size_t n)
{
    unsigned char *d = (unsigned char *)dst;
    while (n--)
        *d++ = (unsigned char)c;
}
static void local_copy_fwd(void *dst, const void *src, size_t n)
{
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    while (n--)
        *d++ = *s++;
}
static void local_copy_bwd(void *dst, const void *src, size_t n)
{
    unsigned char *d = (unsigned char *)dst + n;
    const unsigned char *s = (const unsigned char *)src + n;
    while (n--)
        *--d = *--s;
}
static int local_compare(const void *a, const void *b, size_t n)
{
    const unsigned char *x = (const unsigned char *)a;
    const unsigned char *y = (const unsigned char *)b;
    while (n--) {
        if (*x != *y)
            return (int)*x - (int)*y;
        x++;
        y++;
    }
    return 0;
}
void *memset(void *dst, int c, size_t n)
{
    if (n == 0u)
        return dst;
    if (EITS_MEM_IS_DDR(dst))
        eits_p10_ddr_fill(dst, c, n);
    else
        local_fill(dst, c, n);
    return dst;
}
void *memcpy(void *dst, const void *src, size_t n)
{
    if (n == 0u)
        return dst;
    if (EITS_MEM_IS_DDR(dst)) {
        if (EITS_MEM_IS_DDR(src))
            eits_p10_ddr_copy(dst, src, n);
        else
            eits_p10_ddr_write(dst, src, n);
    } else if (EITS_MEM_IS_DDR(src)) {
        eits_p10_ddr_read(dst, src, n);
    } else {
        local_copy_fwd(dst, src, n);
    }
    return dst;
}
void *memmove(void *dst, const void *src, size_t n)
{
    if (n == 0u)
        return dst;
    if (EITS_MEM_IS_DDR(dst)) {
        if (EITS_MEM_IS_DDR(src))
            eits_p10_ddr_copy(dst, src, n);
        else
            eits_p10_ddr_write(dst, src, n);
    } else if (EITS_MEM_IS_DDR(src)) {
        eits_p10_ddr_read(dst, src, n);
    } else if ((uintptr_t)dst < (uintptr_t)src) {
        local_copy_fwd(dst, src, n);
    } else {
        local_copy_bwd(dst, src, n);
    }
    return dst;
}
int memcmp(const void *a, const void *b, size_t n)
{
    if (n == 0u)
        return 0;
    if (EITS_MEM_IS_DDR(a)) {
        if (EITS_MEM_IS_DDR(b))
            return eits_p10_ddr_compare_ddr(a, b, n);
        return eits_p10_ddr_compare(a, b, n);
    }
    if (EITS_MEM_IS_DDR(b))
        return -eits_p10_ddr_compare(b, a, n);
    return local_compare(a, b, n);
}
"""
MEM_C_FROZEN = """void *memset(void *dst, int c, size_t n)
{
    unsigned char *d = (unsigned char *)dst;
    while (n--)
        *d++ = (unsigned char)c;
    return dst;
}
void *memcpy(void *dst, const void *src, size_t n)
{
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    while (n--)
        *d++ = *s++;
    return dst;
}
void *memmove(void *dst, const void *src, size_t n)
{
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    if (d < s) {
        while (n--)
            *d++ = *s++;
    } else {
        d += n;
        s += n;
        while (n--)
            *--d = *--s;
    }
    return dst;
}
int memcmp(const void *a, const void *b, size_t n)
{
    const unsigned char *x = (const unsigned char *)a;
    const unsigned char *y = (const unsigned char *)b;
    while (n--) {
        if (*x != *y)
            return (int)*x - (int)*y;
        x++;
        y++;
    }
    return 0;
}
"""
MEM_C_DISPATCH = MEM_C_HEAD + "#ifdef EITS_P10_FW\n" + MEM_C_P10 + "#else /* V0 / V1 / V2: frozen byte loops */\n" + MEM_C_FROZEN + "#endif\n"
MEM_C_DISPATCH_IFNDEF = MEM_C_HEAD + "#ifndef EITS_P10_FW\n" + MEM_C_FROZEN + "#else\n" + MEM_C_P10 + "#endif\n"

TOP_STUB = """// eits_soc_top_p10 stub (checker fixture): the event spool block is not instantiated (CR-P0-13).
module eits_soc_top_p10 (input wire clk, input wire rst_n);
    eits_p10_crc8_120 u_crc (.clk(clk), .rst_n(rst_n));
endmodule
"""

GROUPS = {
    "KD:SCOREBOARD2": [
        (CSR, [("sub", "12'h064: prdata = {8'd0, 2'd0, fault_any, busy_any, score_done_r[83:64]};",
                "12'h064: prdata = {2'd0, fault_any, busy_any, busy_count, score_done_r[83:64]};"),
               ("sub", "    wire busy_any  = |score_busy_r;\n",
                "    wire busy_any  = |score_busy_r;\n    wire [7:0] busy_count = 8'd0;\n")]),
    ],
    "KD:HOST_CTRL_READBACK": [
        (CSR, [("sub", "12'h08C: prdata = {29'd0, host_irq_en_r, 2'b00};",
                "12'h08C: prdata = {30'd0, host_irq_en_r, 1'b0};")]),
    ],
    "KD:EVENT_CRC16": [
        (FWS + "eits_event.c", [("sub", "    tmp[30] = 0u;\n    tmp[31] = 0u;\n    return eits_crc16_ccitt(tmp, sizeof(tmp));",
                                 "    return eits_crc16_ccitt(tmp, 30u);")]),
    ],
    "KD:LAMP_CODES": [
        (FWS + "eits_traffic.h", [("sub", "#define EITS_LAMP_RED    0x1u", "#define EITS_LAMP_RED    0x4u"),
                                  ("sub", "#define EITS_LAMP_GREEN  0x4u", "#define EITS_LAMP_GREEN  0x1u")]),
    ],
    "KD:TRAFFIC_STATE": [
        (FWS + "eits_traffic.h", [("sub", "    EITS_TRAFFIC_ALL_RED_EW,\n    EITS_TRAFFIC_FAULT\n} EitsTrafficState;",
                                   "    EITS_TRAFFIC_ALL_RED_EW,\n    EITS_TRAFFIC_REQ,\n    EITS_TRAFFIC_FAULT\n} EitsTrafficState;")]),
    ],
    "KD:SPOOL_FORMAT": [
        (TOPP10, [("write", TOP_STUB)]),
    ],
    "KD:HEAD_V2": [
        (DRAIN, [("sub", """    wire [255:0] head_beat = {
        32'hFFFF_FFFF ^ crc_r,                 // word7 crc32
        ring_base + head_addr + 32'd32,        // word6 absolute payload address
        byte_len_r,                            // word5
        {w_r, h_r},                            // word4
        {c_r, 8'h00, node_r},                  // word3
        frame_r,                               // word2
        {flags_r, dtype_r, model_r, 8'h01},    // word1
        32'h4548_4452                          // word0 'EHDR'
    };""", """    reg [7:0]  group_r;
    reg [15:0] tile_y_r, tile_x_r;
    wire [255:0] head_beat = {
        32'hFFFF_FFFF ^ crc_r,                 // word7 crc32
        {tile_x_r, tile_y_r},                  // word6 tile_y / tile_x
        byte_len_r,                            // word5
        {w_r, h_r},                            // word4
        {c_r, group_r, node_r},                // word3
        frame_r,                               // word2
        {flags_r, dtype_r, model_r, 8'h02},    // word1
        32'h4548_4452                          // word0 'EHDR'
    };"""),
                 ("sub", "if ((head_byte_len == 32'd0) || (head_byte_len > 32'd6144) ||\n                            (head_byte_len[4:0] != 5'd0)) begin",
                  "if ((head_byte_len == 32'd0) || (head_byte_len > 32'd6144)) begin")]),
        (ENGTOP, [("sub", "od_head_h <= tile_h;", "od_head_h <= tensor_h;"),
                  ("sub", "od_head_w <= tile_w;", "od_head_w <= tensor_w;")]),
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_HEAD_VERSION         1u", "#define EITS_P10_HEAD_VERSION         2u"),
                              ("sub", "#define EITS_P10_HEAD_FLAG_CRC_OK     (1u << 1)", "#define EITS_P10_HEAD_FLAG_FIRST      (1u << 1)")]),
        (FWS + "eits_head.c", [("sub", """    wr16(p + 0x0Cu, record->node_id);
    wr16(p + 0x0Eu, record->C);
    wr16(p + 0x10u, record->H);
    wr16(p + 0x12u, record->W);
    wr32(p + 0x14u, record->byte_len);
    wr32(p + 0x18u, record->ddr_offset);""", """    p[0x0Cu] = record->node_id;
    p[0x0Du] = record->group;
    wr16(p + 0x0Eu, record->C);
    wr16(p + 0x10u, record->H);
    wr16(p + 0x12u, record->W);
    wr32(p + 0x14u, record->byte_len);
    wr16(p + 0x18u, record->tile_y);
    wr16(p + 0x1Au, record->tile_x);"""),
                               ("sub", "    if (r->byte_len != payload_bytes || payload_bytes != (uint32_t)r->C * r->H * r->W * 4u)\n        return -4;",
                                "    if (r->byte_len != payload_bytes)\n        return -4;")]),
    ],
    "KD:DDR_ACCESS": [
        (FWS + "mem.c", [("write", MEM_C_DISPATCH)]),
        (FWS + "eits_p10_mem.h", [("sub", "    uint16_t version;\n    uint16_t state;", "    uint32_t version;\n    uint32_t state;")]),
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_DDR_EVENT_BYTES      0x01000000u   /* 16 MiB */\n",
                               "#define EITS_P10_DDR_EVENT_BYTES      0x01000000u   /* 16 MiB */\n#define EITS_P10_DDR_WINDOW_BASE      0x00000000u\n#define EITS_P10_DDR_WINDOW_END       0x40000000u\n")]),
    ],
    "AD:WROW_WPARAM": [
        (CSR, [("sub", "    reg  [7:0]  cur_node_r;\n", "    reg  [7:0]  cur_node_r;\n    reg  [11:0] wrow_base_r;\n    reg  [19:0] wparam_base_r;\n"),
               ("sub", "            12'h08C: prdata = {29'd0, host_irq_en_r, 2'b00};\n",
                "            12'h08C: prdata = {29'd0, host_irq_en_r, 2'b00};\n            12'h090: prdata = {20'd0, wrow_base_r};\n            12'h094: prdata = {12'd0, wparam_base_r};\n"),
               ("sub", "                    default: ;\n                endcase\n            end\n\n            // ---------------- external IRQ events",
                "                    12'h090: wrow_base_r <= pwdata[11:0];\n                    12'h094: wparam_base_r <= pwdata[19:0];\n                    default: ;\n                endcase\n            end\n\n            // ---------------- external IRQ events")]),
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_ENG_HOST_CTRL       0x08Cu   /* RW: flush/irq_en/soft_reset */\n",
                               "#define EITS_P10_ENG_HOST_CTRL       0x08Cu   /* RW: flush/irq_en/soft_reset */\n#define EITS_P10_ENG_WROW_BASE       0x090u\n#define EITS_P10_ENG_WPARAM_BASE     0x094u\n")]),
    ],
    "AD:JOB_DESC_START_NODE": [
        (CSR, [("sub2", "cur_node_r    <= 8'd0;", "cur_node_r    <= job_desc_r[7:0];")]),
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_HOST_ENTRIES         168u    /* 84 descriptor + 84 parameter */\n",
                               "#define EITS_P10_HOST_ENTRIES         168u    /* 84 descriptor + 84 parameter */\n#define EITS_P10_JOB_DESC_START_NODE_MASK 0x000000FFu\n#define EITS_P10_JOB_DESC_MODEL_MASK      0x00000300u\n#define EITS_P10_JOB_DESC_FRAME_ID_MASK   0xFFFF0000u\n")]),
    ],
    "AD:PARAM_W3_CR06_CR08": [
        (FWT + "gen_p10_program.py", [
            ("sub", '                "src_rows": SRC_ROWS[name], "src_halo": 1 if kernel and kernel[0] == 3 else 0,\n                "src_cols": int(in_shape[2]),\n            })',
             '                "src_rows": SRC_ROWS[name], "src_halo": 1 if kernel and kernel[0] == 3 else 0,\n                "src_cols": int(in_shape[2]),\n                "dst_page": (global_id * 3 + 1) & 0x3FF,\n            })'),
            ("sub", '            p3 = (d["src_rows"] & 0x3FF) | ((d["src_halo"] & 0x3) << 10) | \\\n                 ((d["src_cols"] & 0x3FF) << 12)',
             '            p3 = (d["dst_page"] & 0x3FF) << 22')]),
    ],
    "AD:ADD_PARAMS_CR14": [
        (FWT + "gen_p10_program.py", [
            ("sub", '            local.append({\n                "id": global_id,',
             '            add_words = None\n            if op == 1:\n                ins2 = n.get("inputs", [])\n                legs = n["quant"]["legs"]\n'
             '                la = [l for l in legs.values() if l.get("input") == ins2[0]][0]\n'
             '                lb = [l for l in legs.values() if l.get("input") == ins2[1]][0]\n'
             '                add_words = ((int(la["shift"]["constant"]) << 24) | int(la["multiplier"]["constant"]),\n'
             '                             (int(lb["shift"]["constant"]) << 24) | int(lb["multiplier"]["constant"]))\n'
             '            local.append({\n                "add_words": add_words,\n                "id": global_id,'),
            ("sub", '            param_rows.append(struct.pack("<IIII", p0 & 0xFFFFFFFF',
             '            if d["op"] == 1:\n                p0, p1 = d["add_words"]\n            param_rows.append(struct.pack("<IIII", p0 & 0xFFFFFFFF')]),
    ],
    "AD:DEP_FAULT_0x05": [
        (CSR, [("sub", "                            if (dep_ok_r) state <= S_OWNER;\n                            else          state <= S_DEP;\n",
                "                            if (dep_ok_r) state <= S_OWNER;\n                            else begin\n                                fault_info_r <= {2'd1, cur_node_r[2:0], 2'd2, 8'h05};\n                                irq_status_r[1] <= 1'b1;\n                                state <= S_FAULT;\n                            end\n")]),
    ],
    "AD:DMA_FAULT_0x07": [
        (LOADER, [("sub", "assign fault_code   = 8'h09;", "assign fault_code   = 8'h07;")]),
    ],
    "AD:NATIVE_UI_CR12": [
        (ARB, [("sub", "mi_cmd    <= {2'b00, sel_write};", "mi_cmd    <= {2'b00, ~sel_write};"),
               ("sub", "mi_addr   <= {cur_addr[28:5], 5'b0};", "mi_addr   <= {cur_addr[30:5], 3'b0};"),
               ("sub", "mi_wr_data_mask <= c_wmask[sel];", "mi_wr_data_mask <= ~c_wmask[sel];")]),
    ],
    "AD:RECORD_BASE_FW": [
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_DDR_OUTPUT_BASE      0x10300000u\n",
                               "#define EITS_P10_DDR_RECORD_BASE      0x10280000u\n#define EITS_P10_DDR_OUTPUT_BASE      0x10300000u\n")]),
    ],
    "AD:PRE_FW_OFFSETS": [
        (FWS + "eits_p10.h", [("sub", "#define EITS_P10_HOST_ENTRIES         168u    /* 84 descriptor + 84 parameter */\n",
                               "#define EITS_P10_HOST_ENTRIES         168u    /* 84 descriptor + 84 parameter */\n"
                               "#define EITS_P10_PRE_CTRL     0x100u\n#define EITS_P10_PRE_SRC      0x104u\n#define EITS_P10_PRE_DST      0x108u\n"
                               "#define EITS_P10_PRE_SHAPE    0x10Cu\n#define EITS_P10_PRE_CROP_XY  0x110u\n#define EITS_P10_PRE_CROP_WH  0x114u\n"
                               "#define EITS_P10_PRE_SCALE    0x118u\n#define EITS_P10_PRE_HOMO0    0x120u\n#define EITS_P10_PRE_STATUS   0x140u\n"
                               "#define EITS_P10_PRE_DONE     0x144u\n")]),
    ],
    "AD:HEAD_FRAME_ID": [
        (ENGTOP, [("sub", "od_head_frame <= 32'd0;", "od_head_frame <= {16'd0, job_desc_frame};")]),
    ],
    "AD:MOCK_JOB_SCOPE": [
        (FWTESTS + "mock_p10_top.c", [
            ("sub", "    memset(g_score_done, 0, sizeof(g_score_done));\n    free_heads();", "    free_heads();"),
            ("sub", "    for (uint32_t i = 0; i < EITS_P10_PROG_COUNT; i++) {\n        uint8_t raw[EITS_P10_DESC_BYTES];",
             "    for (uint32_t i = g_job_desc & 0xFFu; i != EITS_P10_NODE_NONE; i = next_node_of(i)) {\n        uint8_t raw[EITS_P10_DESC_BYTES];")]),
    ],
    "AD:DOC_INTERFACE": [
        ("SoC_Camera_AI_FPGA/src/rtl_p10/INTERFACE.md", [("sub", "| 0x07C | PARAM_COUNT | RW | reset 84, clamped 1..84 |\n",
            "| 0x07C | PARAM_COUNT | RW | reset 84, clamped 1..84 |\n| 0x080 | HOST_IDX | RW | see CR-P0-01 |\n| 0x084 | HOST_DATA | RW | see CR-P0-01 |\n"
            "| 0x088 | HOST_STAT | RO | see CR-P0-01 |\n| 0x08C | HOST_CTRL | RW | see CR-P0-01 |\n| 0x090 | WROW_BASE | RW | CR-P0-10 |\n| 0x094 | WPARAM_BASE | RW | CR-P0-10 |\n")]),
    ],
    "AD:HEAD_RING_FULL": [
        (DRAIN, [("sub", """                        end else if (free_bytes < (head_byte_len + 32'd32)) begin
                            fault <= 1'b1;
                            fault_code <= 8'h08;
                            state <= O_FAULT;
                        end else begin""", """                        end else if (free_bytes < (head_byte_len + 32'd32)) begin
                            // wait for the CPU ACK (backpressure)
                        end else begin""")]),
    ],
}


# (name, [(path, [edits])], [check numbers that must PASS]) - other acceptable shapes of the fixed tree,
# applied on top of the fully fixed copy.
MEM = FWS + "mem.c"
VARIANTS = [
    ("fw mem.c: word-wise primitives, no DDR window predicate",
     [(MEM, [("write", MEM_C_WORDWISE)])], [197, 242]),
    ("fw mem.c: P10 part written as #ifndef EITS_P10_FW ... #else",
     [(MEM, [("write", MEM_C_DISPATCH_IFNDEF)])], [197, 242]),
    ("fw mem.c: P10 part selected with #if defined(EITS_P10_FW)",
     [(MEM, [("sub", "#ifdef EITS_P10_FW\n", "#if defined(EITS_P10_FW)\n")])], [197, 242]),
    ("fw mem.c: DDR predicate with the literal bound 0x40000000",
     [(MEM, [("sub", "#define EITS_MEM_IS_DDR(p)  ((uintptr_t)(p) < EITS_P10_DDR_WINDOW_END)",
              "#define EITS_MEM_IS_DDR(p)  ((uintptr_t)(p) < 0x40000000u)")])], [197, 242]),
]
