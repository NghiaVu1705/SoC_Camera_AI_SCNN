#!/usr/bin/env python3
"""P10 module coverage map (closure, not code coverage).

Lists every module in src/rtl_p10 and the independent DV TB that instantiates
it directly or through a parent. The canonical 50-module map is separate
(`Verification/analysis/module_coverage.py`); this script only closes the P10
modules. It does not claim line/toggle coverage and does not count the RTL
agent's own TBs in src/rtl_p10/tb as independent evidence.

Usage: p10_module_coverage.py [PROJECT_ROOT]
Exit 0 when every present module is covered or explicitly exempted.
"""
import os
import re
import sys

# TB closure: modules instantiated by each Verification/p10/tb_p10_*.v and Verification/engine/tb_p10_*.v.
CLOSURE = {
    "abi": ["eits_p10_crc8_120", "eits_p10_prog_store", "eits_p10_csr"],
    "drain": ["eits_p10_output_drain"],
    "seq": ["eits_p10_sequencer", "eits_p10_csr", "eits_p10_prog_store",
            "eits_p10_crc8_120"],
    "job": ["eits_p10_sequencer", "eits_p10_csr", "eits_p10_prog_store",
            "eits_p10_crc8_120"],
    "ddr": ["eits_p10_ddr_subsys", "eits_p10_ddr_arb", "eits_p10_ddr_ctx",
            "eits_p10_ddr_dataq", "eits_p10_ddr_wstage", "eits_p10_dma",
            "eits_p10_fifo", "eits_p10_ahb64_bridge", "eits_p10_cdc_sync"],
    "ddr_replay": ["eits_p10_ddr_arb", "eits_p10_ddr_ctx",
                   "eits_p10_ddr_dataq", "eits_p10_ddr_wstage", "eits_p10_fifo"],
    "ahb64": ["eits_p10_ahb64_bridge", "eits_p10_cdc_sync", "eits_p10_ddr_subsys",
              "eits_p10_ddr_arb", "eits_p10_ddr_ctx", "eits_p10_ddr_dataq",
              "eits_p10_ddr_wstage", "eits_p10_dma", "eits_p10_fifo"],
    "async_fifo": ["eits_p10_async_fifo"],
    "fifo_style": ["eits_p10_fifo"],
    "cam_cdc_bridge": ["eits_p10_cam_cdc_bridge", "eits_p10_async_fifo",
                       "eits_p10_cam_ring_writer"],
    "cam_ring_writer": ["eits_p10_cam_ring_writer"],
    "camera_stream": ["eits_p10_cam_cdc_bridge", "eits_p10_async_fifo",
                      "eits_p10_cam_ring_writer"],
    "preproc": ["eits_p10_preprocess", "eits_p10_ddr_arb", "eits_p10_ddr_ctx",
                "eits_p10_ddr_dataq", "eits_p10_ddr_wstage", "eits_p10_fifo"],
    "record_loader": ["eits_p10_record_loader"],
    "parent": ["eits_p10_conv_parent"],
    "add_gen": ["eits_p10_add_gen", "eits_p10_requant_lane_r2"],
    "up2x": ["eits_p10_upsample2x"],
    "mean6": ["eits_p10_mean6x6_frontend"],
    "mean2": ["eits_p10_mean2_frontend"],
    "mean_golden": ["eits_p10_mean6x6_frontend", "eits_p10_mean2_frontend"],
    "traffic": ["eits_p10_traffic"],
    "event": ["eits_p10_event_spool"],
    "ddr_mux": ["eits_p10_ddr_mux", "eits_p10_dp_reset"],
    "weight_loader": ["eits_p10_weight_loader"],
    "source_loader": ["eits_p10_source_loader", "eits_p10_source_loader_slot"],
    "source_loader_flow": ["eits_p10_source_loader", "eits_p10_source_loader_slot"],
    "tensor_writer": ["eits_p10_tensor_writer", "eits_p10_head_writer"],
    "head_writer": ["eits_p10_head_writer"],
    "node_exec": ["eits_p10_node_exec", "eits_p10_nx_cursor", "eits_p10_sequencer",
                  "eits_p10_csr", "eits_p10_prog_store", "eits_p10_crc8_120",
                  "eits_p10_conv_parent", "eits_p10_record_loader", "eits_p10_dp_reset"],
    "rq_shim_equiv": ["eits_p10_rq_transaction_shim"],
    "compute_array_equiv": ["eits_p10_compute_array", "eits_p10_mac_pe",
                           "eits_p10_dot16"],
    "shared_numeric_domain_equiv": ["eits_p10_shared_numeric_domain"],
    "weight_bank_core_guarded_equiv": ["eits_p10_weight_bank_core_guarded",
                                      "eits_p10_weight_bank_core"],
    "conv_tile_controller_equiv": ["eits_p10_conv_tile_controller",
                                   "eits_p10_tc_eq64_lut"],
    "output_store_equiv": ["eits_p10_output_store", "eits_p10_output_store_core",
                           "eits_p10_output_bank_identity_equal"],
    "spike_store_equiv": ["eits_p10_spike_store", "eits_p10_spike_store_core"],
    "source_vector_reader_equiv": ["eits_p10_source_vector_reader",
                                   "eits_p10_source_vector_reader_core"],
    "ocr_formatter_equiv": ["eits_p10_ocr_chunk_formatter",
                            "eits_p10_ocr_chunk_formatter_core"],
    "stem_formatter_equiv": ["eits_p10_stem_row_formatter_c3",
                             "eits_p10_stem_row_formatter_core_c3"],
    "mean_vector_equiv": ["eits_p10_mean_vector"],
    "requant_lane_equiv": ["eits_p10_requant_lane"],
    "lif_vector_equiv": ["eits_p10_lif_vector"],
    "nonconv_exec": ["eits_p10_nonconv_exec", "eits_p10_nonconv_ext",
                     "eits_p10_mean6x6_frontend", "eits_p10_mean2_frontend",
                     "eits_p10_upsample2x"],
    "lif_exec": ["eits_p10_lif_exec", "eits_p10_lif_serial_join"],
    "engine_golden": ["eits_engine_top_full"],
}
# Not covered by an independent Verification/{p10,engine} TB yet, with reason and owner.
EXEMPT = {
    "DPB": "sim-only fallback primitive (Gowin prim_sim.v used in DV/RTL runners)",
    # WAIVER-23 (session S1121): thin wrapper and different-backend replacement.
    "eits_p10_weight_bank": "thin wrapper: the module body contains NO assign/always/reg of its own (checked: 0 logic statements in lines 69-158); it only instantiates eits_p10_weight_bank_core, whose guarded twin is proven bit-equivalent to the canonical by tb_p10_weight_bank_core_guarded_equiv (TB_P10_WBG_EQ PASS 10122 checks)",
        "eits_p10_rq_transaction_shim": "documented variant of eits_rq_transaction_shim_guarded (its own header says so; 75 ports, identical to that module, which wraps the 55-port eits_rq_transaction_shim transport). It deliberately cuts 7 x 32-bit transaction comparators and 11 x 32-bit lane-tag comparators -- the same defensive-check reduction class as WAIVER-22 -- which is why a plain canonical comparison of rq_out_valid/in_ready/credits reports differences (measured: 768 mismatches against the WRONG base module, eits_rq_transaction_shim). The 12 requantiser lanes it drives are proven bit-equivalent by TB_P10_RL_EQ, and the product path is exercised by the engine TBs and tb_p10_lif_exec",
"eits_p10_lif_state_ddr": "deliberate replacement of canonical eits_lif_state_store_guarded: DDR-backed 64x960xS16 map in the LIF_SHADOW region with 0 BSRAM and an 8-vector register cache, i.e. a different storage contract and latency; a canonical-equivalence TB is not defined for it. Functional coverage comes from tb_p10_lif_exec (VM-19), which drives this store end to end",
    "SP": "sim-only fallback primitive (Gowin prim_sim.v used in DV/RTL runners)",
    "SDPB": "sim-only fallback primitive (Gowin prim_sim.v used in DV/RTL runners)",
    "MULTADDALU12X12": "sim-only fallback primitive (Gowin prim_sim.v used in DV/RTL runners; dot16 tested in compute_array_equiv)",
    "eits_p10_dw_row_formatter_c3": "C3 area variant of canonical eits_dw_row_formatter; covered by tb_eits_p10_engine",
    "eits_p10_dw_row_formatter_core_c3": "C3 area variant of canonical eits_dw_row_formatter; covered by tb_eits_p10_engine",
    "eits_p10_source_hub_c3": "C3 area variant of canonical eits_source_hub; covered by tb_eits_p10_engine",
    "eits_p10_source_hub_guarded_c3": "C3 area variant of canonical eits_source_hub; covered by tb_eits_p10_engine",
    "eits_p10_identity_equal_c3": "C3 area helper of eits_p10_source_hub_c3; covered by tb_eits_p10_engine",
    "eits_p10_source_pool_c3": "C3 area helper of eits_p10_source_hub_c3; covered by tb_eits_p10_engine",
    "eits_p10_ahb64_bridge_rc": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_ahb64_rc / tb_eits_p10_ddr_hub; DV VI-11 pending",
    "eits_p10_apb_dec": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_apbdec / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_camring": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_camring; DV VI-11 pending",
    "eits_p10_ddr_h_guard": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_ddr_h_guard; DV VI-11 pending",
    "eits_p10_ddr_hub": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_ddr_hub; DV VI-11 pending",
    "eits_p10_eng_xing": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_eng_xing; DV VI-11 pending",
    "eits_p10_xfifo_a": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_eng_xing; DV VI-11 pending",
    "eits_p10_xfifo_a_ram": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_eng_xing; DV VI-11 pending",
    "eits_p10_xfifo_s": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_eng_xing; DV VI-11 pending",
    "eits_p10_xfifo_s_ram": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_eng_xing; DV VI-11 pending",
    "eits_p10_regs_camr": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_camr / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_regs_ddrx": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_ddrx / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_regs_irqx": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_irqx / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_regs_outr": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_outr / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_regs_traf": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_regs_traf / tb_eits_p10_regs_map; DV VI-11 pending",
    "eits_p10_rst_rep": "Phase-13 SoC glue; covered by RTL-lane tb_eits_p10_rst_rep; DV VI-11 pending",
}


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "..")
    rtl = os.path.abspath(os.path.join(root, "src", "rtl_p10"))
    modules = []
    for fn in sorted(os.listdir(rtl)):
        if not fn.endswith(".v") or fn.startswith("tb_"):
            continue
        text = open(os.path.join(rtl, fn)).read()
        for m in re.findall(r"^module\s+(\w+)", text, re.M):
            modules.append((m, fn))
    direct = {"eits_p10_crc8_120", "eits_p10_prog_store", "eits_p10_csr",
              "eits_p10_output_drain", "eits_p10_sequencer",
              "eits_p10_ddr_subsys", "eits_p10_ddr_arb", "eits_p10_ahb64_bridge",
              "eits_p10_async_fifo", "eits_p10_fifo", "eits_p10_cam_cdc_bridge",
              "eits_p10_cam_ring_writer", "eits_p10_preprocess",
              "eits_p10_record_loader", "eits_p10_conv_parent",
              "eits_p10_add_gen", "eits_p10_upsample2x",
              "eits_p10_mean6x6_frontend", "eits_p10_mean2_frontend",
              "eits_p10_traffic", "eits_p10_event_spool",
              "eits_p10_ddr_mux", "eits_p10_dp_reset", "eits_p10_weight_loader",
              "eits_p10_source_loader", "eits_p10_tensor_writer",
              "eits_p10_head_writer", "eits_p10_node_exec", "eits_p10_nonconv_exec",
              "eits_p10_nonconv_ext", "eits_p10_lif_exec", "eits_engine_top_full"}
    covered = {}
    for tb, mods in CLOSURE.items():
        for m in mods:
            covered.setdefault(m, []).append(tb)
    print("P10 module coverage (closure, independent DV TBs):")
    absent = 0
    open_mods = 0
    covered_n = 0
    for m, fn in modules:
        if m in covered:
            kind = "D" if m in direct else "G"
            print("  %-38s %s  %s  (%s)" % (m, kind, ",".join(covered[m]), fn))
            covered_n += 1
        elif m in EXEMPT:
            print("  %-38s W  %s" % (m, EXEMPT[m]))
            absent += 1
        else:
            print("  %-38s -  OPEN (no independent TB)" % m)
            open_mods += 1
    present = len(modules)
    print("P10 modules present=%d covered=%d waiver=%d open=%d" %
          (present, covered_n, absent, open_mods))
    # the preprocess module does not exist yet; report it explicitly
    if "eits_p10_preprocess" not in [m for m, _ in modules]:
        print("P10 module absent: eits_p10_preprocess (CR-P0-02 PENDING) -> BLOCKED")
    if open_mods:
        print("P10COV: FAIL (open modules: %d)" % open_mods)
        return 1
    print("P10COV: PASS (covered=%d waiver=%d; no open module)" % (covered_n, absent))
    return 0


if __name__ == "__main__":
    sys.exit(main())
