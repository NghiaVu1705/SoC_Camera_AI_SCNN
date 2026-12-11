"""mutations.py - single wrong values planted in a copy of the as-built tree (data only).

icd_selftest.py applies each mutation to a throw-away copy and asserts that the listed checks, all of
which PASS on the fully fixed tree, now FAIL: the checks are sensitive to the fact they claim to verify
(no vacuous PASS).  The baseline is the as-built tree with every fix group of fixes.py applied (all checks PASS), so
checks that fail on the as-built tree can be mutated too.  Same edit operations as fixes.py; paths
are relative to the package root.
"""

CSR = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_csr.v"
CRC8 = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_crc8_120.v"
DMA = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_dma.v"
AHB = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ahb64_bridge.v"
EVT = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_event_spool.v"
DRAIN = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_output_drain.v"
TRAF = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_traffic.v"
PRE = "SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_preprocess.v"
FWS = "SoC_Camera_AI_FPGA/firmware/target/ae350_smoke/src/"
SPEC = "Documents/Specification/EITS_Specification_20261111.tex"
MEM = FWS + "mem.c"

TOP = "SoC_Camera_AI_FPGA/src/rtl_soc/eits_soc_top_p10.v"
TOP_WITH_SPOOL = """// checker fixture: a P10 top that still instantiates the RTL event spool block
module eits_soc_top_p10 (input wire clk, input wire rst_n);
    eits_p10_event_spool u_spool (.clk(clk), .rst_n(rst_n));
endmodule
"""

# (name, [(path, [edits])], [check numbers that must FAIL])
MUTATIONS = [
    ("rtl csr: PROG_COUNT read-back moved to 0x0F4",
     [(CSR, [("sub", "12'h054: prdata = {24'd0, prog_count_r};", "12'h0F4: prdata = {24'd0, prog_count_r};")])], [26]),
    ("rtl csr: STATUS BUSY and QUIESCENT swapped",
     [(CSR, [("sub", "owner_active, quiescent_now, busy_now};", "owner_active, busy_now, quiescent_now};")])], [55]),
    ("rtl csr: CAPS loses DMA_SEQ",
     [(CSR, [("sub", "32'h080F_0C06", "32'h080F_0C04")])], [47, 53, 400]),
    ("rtl csr: WATCHDOG reset 2048",
     [(CSR, [("sub", "watchdog_r     <= 32'd4096;", "watchdog_r     <= 32'd2048;")])], [51, 400]),
    ("rtl csr: descriptor field C sliced from [62:55]",
     [(CSR, [("sub", "d_c          = desc_latched[63:56];", "d_c          = desc_latched[62:55];")])], [112]),
    ("rtl csr: IRQ_STATUS CAM_FRAME set on bit 5",
     [(CSR, [("sub", "if (evt_cam_frame) irq_status_r[4] <= 1'b1;", "if (evt_cam_frame) irq_status_r[5] <= 1'b1;")])], [60, 144]),
    ("rtl crc8: polynomial 0x09",
     [(CRC8, [("sub", "8'h07 : 8'h00", "8'h09 : 8'h00")])], [124, 125, 403]),
    ("rtl dma: len sliced from [46:31]",
     [(DMA, [("sub", "q_len   = desc_q[47:32];", "q_len   = desc_q[46:31];")])], [190]),
    ("rtl ahb64: halfword accepted",
     [(AHB, [("sub", "((hsize == 3'b010) && (haddr[1:0] == 2'b00))", "((hsize == 3'b001) && (haddr[0:0] == 1'b0))")])], [195]),
    ("rtl event spool: CRC-16 polynomial 0x8005",
     [(EVT, [("sub", "16'h1021", "16'h8005")])], [310]),
    ("rtl event spool: site/track swapped",
     [(EVT, [("sub", "{crc_r[15:0], flags_r, track_r, site_r,", "{crc_r[15:0], flags_r, site_r, track_r,")])], [316]),
    ("rtl drain: head magic changed",
     [(DRAIN, [("sub", "32'h4548_4452                          // word0 'EHDR'", "32'h4548_4453                          // word0 'EHDR'")])], [260]),
    ("rtl traffic: green and red lamp codes exchanged",
     [(TRAF, [("sub", "wire [2:0] RED   = 3'b100;", "wire [2:0] RED   = 3'b001;"),
              ("sub", "wire [2:0] GRN   = 3'b001;", "wire [2:0] GRN   = 3'b100;")])], [340, 342]),
    ("rtl preprocess: PRE_STATUS DONE and ERROR swapped",
     [(PRE, [("sub", "dst_fault_r, src_fault_r, error_r, done_r, busy_r};", "dst_fault_r, src_fault_r, done_r, error_r, busy_r};")])], [172]),
    ("fw header: SPOOL interrupt bit moved to 6",
     [(FWS + "eits_p10.h", [("sub", "#define EITS_P10_IRQ_STATUS_SPOOL        (1u << 7)", "#define EITS_P10_IRQ_STATUS_SPOOL        (1u << 6)")])], [60]),
    ("fw header: FAULT_DMA code 0x0C",
     [(FWS + "eits_p10.h", [("sub", "#define EITS_P10_FAULT_DMA            0x07u", "#define EITS_P10_FAULT_DMA            0x0Cu")])], [140]),
    ("fw header: SCOREBOARD2 offset 0x068",
     [(FWS + "eits_p10.h", [("sub", "#define EITS_P10_ENG_SCOREBOARD2     0x064u", "#define EITS_P10_ENG_SCOREBOARD2     0x068u")])], [30]),
    ("fw event: seq stored at offset 0x0C",
     [(FWS + "eits_event.c", [("sub", "put_u32(p + 0x08u, header->seq);", "put_u32(p + 0x0Cu, header->seq);")])], [303]),
    ("fw dma: len shift 31",
     [(FWS + "eits_dma.h", [("sub", "#define EITS_DMA_LEN_SHIFT       32u", "#define EITS_DMA_LEN_SHIFT       31u")])], [190]),
    ("fw crc16: wrong initial value",
     [(FWS + "eits_crc.c", [("sub", "uint16_t crc = 0xFFFFu;", "uint16_t crc = 0x0000u;")])], [310]),
    ("fw ddr map: event spool base 0x40000000",
     [(FWS + "eits_p10.h", [("sub", "#define EITS_P10_DDR_EVENT_BASE       0x30000000u", "#define EITS_P10_DDR_EVENT_BASE       0x40000000u")])], [237, 240]),
    ("rtl top: event spool instantiated below eits_soc_top_p10",
     [(TOP, [("write", TOP_WITH_SPOOL)])], [313, 314, 315]),
    ("rtl csr: HOST_CTRL.irq_en reads back at bit 2 again (simulation sees the RMW reset)",
     [(CSR, [("sub", "12'h08C: prdata = {30'd0, host_irq_en_r, 1'b0};", "12'h08C: prdata = {29'd0, host_irq_en_r, 2'b00};")])], [69, 401]),
    ("rtl csr: SCOREBOARD2 busy_any/fault_any back at [20]/[21]",
     [(CSR, [("sub", "12'h064: prdata = {2'd0, fault_any, busy_any, busy_count, score_done_r[83:64]};",
              "12'h064: prdata = {8'd0, 2'd0, fault_any, busy_any, score_done_r[83:64]};")])], [64, 65, 402]),
    ("rtl arbiter: command encoding inverted again",
     [("SoC_Camera_AI_FPGA/src/rtl_p10/eits_p10_ddr_arb.v", [("sub", "mi_cmd    <= {2'b00, ~sel_write};", "mi_cmd    <= {2'b00, sel_write};")])], [199]),
    ("spec: HOST_IDX offset 0x0C0",
     [(SPEC, [("sub", "0x080 & HOST\\_IDX &", "0x0C0 & HOST\\_IDX &")])], [37]),
    ("spec: lamp bit order red/yellow/green",
     [(SPEC, [("sub", "Mã lamp: bit0 xanh, bit1 vàng, bit2 đỏ", "Mã lamp: bit0 đỏ, bit1 vàng, bit2 xanh")])], [340, 342]),
    ("spec: event header CRC covers bytes 0..31",
     [(SPEC, [("sub", "trên byte 0..29\\\\\n0x20.. & payload", "trên byte 0..31\\\\\n0x20.. & payload")])], [311]),
    # ---- DDR access (ICD-197/242): the primitives of the fixed mem.c reach the byte helpers only for non-DDR operands
    ("fw mem.c: memset reaches the byte helper for DDR operands",
     [(MEM, [("sub", "    if (EITS_MEM_IS_DDR(dst))\n        eits_p10_ddr_fill(dst, c, n);\n    else\n        local_fill(dst, c, n);\n",
              "    local_fill(dst, c, n);\n")])], [197]),
    ("fw mem.c: memset DDR test polarity inverted",
     [(MEM, [("sub", "    if (EITS_MEM_IS_DDR(dst))\n        eits_p10_ddr_fill(dst, c, n);\n    else\n        local_fill(dst, c, n);\n",
              "    if (!EITS_MEM_IS_DDR(dst))\n        eits_p10_ddr_fill(dst, c, n);\n    else\n        local_fill(dst, c, n);\n")])], [197]),
    ("fw mem.c: memcpy never tests the source operand",
     [(MEM, [("sub", "    } else if (EITS_MEM_IS_DDR(src)) {\n        eits_p10_ddr_read(dst, src, n);\n    } else {\n        local_copy_fwd(dst, src, n);\n    }",
              "    } else {\n        local_copy_fwd(dst, src, n);\n    }")])], [197]),
    ("fw mem.c: memcmp never tests the second operand",
     [(MEM, [("sub", "    if (EITS_MEM_IS_DDR(b))\n        return -eits_p10_ddr_compare(b, a, n);\n", "")])], [197]),
    ("fw mem.c: byte pointer inside memcpy",
     [(MEM, [("sub", "void *memcpy(void *dst, const void *src, size_t n)\n{\n    if (n == 0u)\n        return dst;\n",
              "void *memcpy(void *dst, const void *src, size_t n)\n{\n    const unsigned char *probe = (const unsigned char *)src;\n    (void)probe;\n    if (n == 0u)\n        return dst;\n")])], [197]),
    ("fw mem.c: DDR predicate bound 0x10000000",
     [(MEM, [("sub", "#define EITS_MEM_IS_DDR(p)  ((uintptr_t)(p) < EITS_P10_DDR_WINDOW_END)",
              "#define EITS_MEM_IS_DDR(p)  ((uintptr_t)(p) < 0x10000000u)")])], [242]),
    ("fw eits_p10.h: EITS_P10_DDR_WINDOW_END 0x20000000",
     [(FWS + "eits_p10.h", [("sub", "#define EITS_P10_DDR_WINDOW_END       0x40000000u\n",
                             "#define EITS_P10_DDR_WINDOW_END       0x20000000u\n")])], [242]),
]
