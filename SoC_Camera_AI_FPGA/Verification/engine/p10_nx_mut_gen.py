#!/usr/bin/env python3
"""p10_nx_mut_gen.py - generator of the PORT-LEVEL mutation wrapper p10_nx_mut_wrap used to test the testbench
tb_p10_node_exec.v itself (block NX).

The wrapper has exactly the ports of eits_p10_node_exec (read from the port declaration of the DUT file: only the header
up to the closing parenthesis of the port list is parsed, never the body), instantiates the DUT and, selected by +MUT=<n>
(+MUTBIT, +MUTAT, +MUTSUB select the bit, the event index and the field), perturbs ONE aspect of the behaviour seen at the
ports: output fields flipped, pulses delayed / duplicated / suppressed, input handshakes delayed (so that the DUT itself is
late), X injected, ...  Every mutant has to be KILLED by the testbench (verdict FAIL); with +MUT=0 the wrapper is
transparent and the testbench must PASS (control run).  The DUT RTL is never modified.

usage: p10_nx_mut_gen.py --dut <eits_p10_node_exec.v> --out <p10_nx_mut_wrap.v>
"""
import argparse
import re
import sys

sys.dont_write_bytecode = True

# outputs / inputs that the template may override
MUT_OUT = ["par_setup_command", "par_setup_valid", "par_release_valid", "par_plane_words", "par_proof_valid", "disp_ready", "node_done",
           "output_retired", "engine_progress", "nx_guard_any", "nx_idle", "perf_valid", "perf_node", "perf_cycles", "wload_done", "node_fault",
           "node_fault_code", "rl_req_layer", "rl_req_node", "rl_bundle_ready", "rl_req_valid",
           "os_ctl_op", "os_ctl_target", "os_ctl_descriptor", "os_ctl_descriptor_tag", "os_ctl_backend_done", "os_ctl_backend_useful_bytes",
           "os_id_lease", "os_id_job", "os_id_corr", "os_write_target", "os_ctl_valid", "os_ctl_rsp_ready",
           "tw_fmt", "tw_region", "tw_pixels", "tw_th", "tw_tw", "tw_ty", "tw_tx", "tw_H", "tw_W", "tw_C", "tw_group", "tw_lane_mask", "tw_dst_base",
           "tw_claim_tag", "tw_drain_tag_base", "tw_id_lease", "tw_id_job", "tw_id_corr", "tw_model", "tw_frame_id", "tw_node", "tw_hflags", "tw_req_valid",
           "sl_layout", "sl_pool", "sl_gen", "sl_src_base", "sl_in_h", "sl_in_w", "sl_cbase", "sl_nchan", "sl_hp", "sl_wp", "sl_oy", "sl_ox",
           "sl_pool_free_pulse", "sl_req_valid", "sl_done_ready",
           "wl_req_op", "wl_req_row0", "wl_req_rows", "wl_req_owner", "wl_req_layer", "wl_req_paddr", "wl_req_valid", "wl_done_ready",
           "exec_sel", "wr_sel", "nc_start", "nc_node", "nc_op", "nc_profile", "nc_flags", "nc_c", "nc_h", "nc_w", "nc_cin", "nc_in_h", "nc_in_w",
           "nc_src_a_base", "nc_src_b_base", "nc_dst_base", "nc_param_w0", "nc_param_w1", "nc_param_w2", "nc_param_w3", "nc_model", "nc_frame_id",
           "nc_frame_cfg", "nc_state_valid", "nc_done_ready", "nx_weight_lease", "nx_ref_valid", "nx_ref_avail", "nx_ref_bundle"]
MUT_IN = ["par_setup_ready", "par_release_ready", "os_ctl_rsp_valid", "os_ctl_ready", "sl_req_ready", "tw_req_ready", "wl_done_valid",
          "sl_done_valid", "tw_done_valid", "rl_bundle_valid", "job_start", "wload_req"]


def parse_ports(path):
    lines = open(path).read().split("\n")
    i0 = None
    for i, l in enumerate(lines):
        if re.match(r"\s*module\s+eits_p10_node_exec\b", l):
            i0 = i
            break
    if i0 is None:
        sys.exit("p10_nx_mut_gen: module eits_p10_node_exec not found")
    ports = []
    params = []
    in_ports = False
    for l in lines[i0:]:
        s = l.split("//")[0].strip()
        m = re.match(r"parameter\s+(\[[^\]]+\])?\s*(\w+)\s*=\s*([^,)]+)", s)
        if m and not in_ports:
            params.append((m.group(1) or "", m.group(2), m.group(3).strip()))
        if s.startswith(") ("):
            in_ports = True
            continue
        if s == ");":
            break
        m = re.match(r"(input|output)\s+wire\s*(\[[^\]]+\])?\s*(\w+)\s*,?$", s)
        if m:
            ports.append((m.group(1), m.group(2) or "", m.group(3)))
    return params, ports


TEMPLATE = r"""
    // ---- mutation selectors and event trackers (clocked, from the UNMUTATED DUT outputs)
    integer mut, mbit, mat, msub;
    initial begin
        mut = 0; mbit = 0; mat = 3; msub = 0;
        if ($value$plusargs("MUT=%d", mut)) ;
        if ($value$plusargs("MUTBIT=%d", mbit)) ;
        if ($value$plusargs("MUTAT=%d", mat)) ;
        if ($value$plusargs("MUTSUB=%d", msub)) ;
    end
    integer ccyc, n_setup, n_slreq, n_twreq, n_osop, n_wlreq, n_ncs, vage, n_nd, n_pulse;
    reg dv_q;
    reg [7:0] psr_sr, prr_sr, rsp_sr;
    reg [63:0] nd_sr;
    reg [15:0] rv_sr;
    reg [11:0] nf_sr;
    reg [2:0] cp_sr;
    reg wl_req_sr_q;
    integer osage, twage;
    reg osv_q2, twv_q2;
    reg sv_q, rv_q, nf_q, ov_q, slv_q;
    always @(posedge clk) begin
        dv_q <= dut_disp_valid_probe;
        if (!rst_n) begin
            ccyc <= 0; n_setup <= 0; n_slreq <= 0; n_twreq <= 0; n_osop <= 0; n_wlreq <= 0; n_ncs <= 0; vage <= 0; n_nd <= 0; n_pulse <= 0;
            psr_sr <= 8'd0; prr_sr <= 8'd0; rsp_sr <= 8'd0; nd_sr <= 64'd0; rv_sr <= 16'd0; nf_sr <= 12'd0; cp_sr <= 3'd0; osage <= 0; twage <= 0; osv_q2 <= 1'b0; twv_q2 <= 1'b0; sv_q <= 1'b0; rv_q <= 1'b0; nf_q <= 1'b0;
            ov_q <= 1'b0; slv_q <= 1'b0;
        end else begin
            ccyc <= ccyc + 1;
            if (dut_par_setup_valid && par_setup_ready) n_setup <= n_setup + 1;
            if (dut_sl_req_valid && sl_req_ready) n_slreq <= n_slreq + 1;
            if (dut_tw_req_valid && tw_req_ready) n_twreq <= n_twreq + 1;
            if (dut_os_ctl_valid && os_ctl_ready) n_osop <= n_osop + 1;
            if (dut_wl_req_valid && wl_req_ready) n_wlreq <= n_wlreq + 1;
            if (dut_nc_start) n_ncs <= n_ncs + 1;
            if (dut_node_done) n_nd <= n_nd + 1;
            vage <= dut_disp_valid_probe ? (dv_q ? vage + 1 : 0) : 0;
            psr_sr <= {psr_sr[6:0], par_setup_ready};
            prr_sr <= {prr_sr[6:0], par_release_ready};
            rsp_sr <= {rsp_sr[6:0], os_ctl_rsp_valid};
            nd_sr <= {nd_sr[62:0], dut_node_done};
            rv_sr <= {rv_sr[14:0], dut_par_release_valid};
            nf_sr <= {nf_sr[10:0], dut_node_fault};
            cp_sr <= {cp_sr[1:0], wl_progress | sl_progress};
            sv_q <= dut_par_setup_valid;
            rv_q <= dut_par_release_valid;
            nf_q <= dut_node_fault;
            ov_q <= dut_os_ctl_valid && !os_ctl_ready;
            osv_q2 <= dut_os_ctl_valid; twv_q2 <= dut_tw_req_valid;
            osage <= dut_os_ctl_valid ? (osv_q2 ? osage + 1 : 0) : 0;
            twage <= dut_tw_req_valid ? (twv_q2 ? twage + 1 : 0) : 0;
            slv_q <= dut_sl_req_valid && !sl_req_ready;
            if (mut == 35 && (ccyc % 97) == 50) n_pulse <= n_pulse + 1;
        end
    end

    // ---- the mutations (combinational overrides; every unmentioned port is transparent)
    always @* begin
        MUT_DEFAULTS
        case (mut)
        // ----- command stream
        1: if (dut_par_setup_valid && n_setup == mat) begin o_par_setup_command = 1'b1; x_par_setup_command = dut_par_setup_command ^ (3312'd1 << mbit); end
        // ----- source-loader job fields
        2: if (dut_sl_req_valid && n_slreq == mat) begin
               case (msub)
                   0: begin o_sl_layout = 1'b1; x_sl_layout = dut_sl_layout ^ 3'd1; end
                   1: begin o_sl_pool = 1'b1; x_sl_pool = ~dut_sl_pool; end
                   2: begin o_sl_gen = 1'b1; x_sl_gen = dut_sl_gen ^ 64'd2; end
                   3: begin o_sl_gen = 1'b1; x_sl_gen = dut_sl_gen ^ 64'd1; end
                   4: begin o_sl_src_base = 1'b1; x_sl_src_base = dut_sl_src_base ^ 32'h1000; end
                   5: begin o_sl_in_h = 1'b1; x_sl_in_h = dut_sl_in_h ^ 10'd1; end
                   6: begin o_sl_in_w = 1'b1; x_sl_in_w = dut_sl_in_w ^ 10'd1; end
                   7: begin o_sl_cbase = 1'b1; x_sl_cbase = dut_sl_cbase ^ 8'd1; end
                   8: begin o_sl_nchan = 1'b1; x_sl_nchan = dut_sl_nchan ^ 8'd1; end
                   9: begin o_sl_hp = 1'b1; x_sl_hp = dut_sl_hp ^ 6'd1; end
                   10: begin o_sl_wp = 1'b1; x_sl_wp = dut_sl_wp ^ 6'd1; end
                   11: begin o_sl_oy = 1'b1; x_sl_oy = dut_sl_oy ^ 16'd1; end
                   12: begin o_sl_ox = 1'b1; x_sl_ox = dut_sl_ox ^ 16'h8000; end
                   default: ;
               endcase
           end
        // ----- tensor-writer job fields
        3: if (dut_tw_req_valid && n_twreq == mat) begin
               case (msub)
                   0: begin o_tw_fmt = 1'b1; x_tw_fmt = ~dut_tw_fmt; end
                   1: begin o_tw_region = 1'b1; x_tw_region = ~dut_tw_region; end
                   2: begin o_tw_pixels = 1'b1; x_tw_pixels = dut_tw_pixels ^ 9'd1; end
                   3: begin o_tw_th = 1'b1; x_tw_th = dut_tw_th ^ 4'd1; end
                   4: begin o_tw_tw = 1'b1; x_tw_tw = dut_tw_tw ^ 5'd1; end
                   5: begin o_tw_ty = 1'b1; x_tw_ty = dut_tw_ty ^ 16'd1; end
                   6: begin o_tw_tx = 1'b1; x_tw_tx = dut_tw_tx ^ 16'd1; end
                   7: begin o_tw_H = 1'b1; x_tw_H = dut_tw_H ^ 16'd1; end
                   8: begin o_tw_W = 1'b1; x_tw_W = dut_tw_W ^ 16'd1; end
                   9: begin o_tw_C = 1'b1; x_tw_C = dut_tw_C ^ 8'd1; end
                   10: begin o_tw_group = 1'b1; x_tw_group = dut_tw_group ^ 4'd1; end
                   11: begin o_tw_lane_mask = 1'b1; x_tw_lane_mask = dut_tw_lane_mask ^ 12'd1; end
                   12: begin o_tw_dst_base = 1'b1; x_tw_dst_base = dut_tw_dst_base ^ 32'h1000; end
                   13: begin o_tw_claim_tag = 1'b1; x_tw_claim_tag = dut_tw_claim_tag ^ 32'd1; end
                   14: begin o_tw_drain_tag_base = 1'b1; x_tw_drain_tag_base = dut_tw_drain_tag_base ^ 32'h100; end
                   15: begin o_tw_id_lease = 1'b1; x_tw_id_lease = dut_tw_id_lease ^ 64'd1; end
                   16: begin o_tw_id_job = 1'b1; x_tw_id_job = dut_tw_id_job ^ 64'd1; end
                   17: begin o_tw_id_corr = 1'b1; x_tw_id_corr = dut_tw_id_corr ^ 32'd1; end
                   18: begin o_tw_model = 1'b1; x_tw_model = dut_tw_model ^ 2'd1; end
                   19: begin o_tw_frame_id = 1'b1; x_tw_frame_id = dut_tw_frame_id ^ 16'd1; end
                   20: begin o_tw_node = 1'b1; x_tw_node = dut_tw_node ^ 8'd1; end
                   21: begin o_tw_hflags = 1'b1; x_tw_hflags = dut_tw_hflags ^ 8'd1; end
                   22: begin o_tw_hflags = 1'b1; x_tw_hflags = dut_tw_hflags ^ 8'd2; end
                   default: ;
               endcase
           end
        // ----- store control fields
        4: if (dut_os_ctl_valid && n_osop == mat) begin
               case (msub)
                   0: begin o_os_ctl_op = 1'b1; x_os_ctl_op = dut_os_ctl_op ^ 3'd1; end
                   1: begin o_os_ctl_target = 1'b1; x_os_ctl_target = dut_os_ctl_target ^ 2'd1; end
                   2: begin o_os_ctl_descriptor = 1'b1; x_os_ctl_descriptor = dut_os_ctl_descriptor ^ (335'd1 << 200); end
                   3: begin o_os_ctl_descriptor_tag = 1'b1; x_os_ctl_descriptor_tag = dut_os_ctl_descriptor_tag ^ 32'd1; end
                   4: begin o_os_ctl_backend_done = 1'b1; x_os_ctl_backend_done = 1'b0; end
                   5: begin o_os_ctl_backend_useful_bytes = 1'b1; x_os_ctl_backend_useful_bytes = dut_os_ctl_backend_useful_bytes ^ 32'd4; end
                   6: begin o_os_id_lease = 1'b1; x_os_id_lease = dut_os_id_lease ^ 64'd1; end
                   7: begin o_os_id_job = 1'b1; x_os_id_job = dut_os_id_job ^ 64'd1; end
                   8: begin o_os_id_corr = 1'b1; x_os_id_corr = dut_os_id_corr ^ 32'd1; end
                   9: begin o_os_ctl_descriptor = 1'b1; x_os_ctl_descriptor = dut_os_ctl_descriptor ^ (335'd1 << 3); end
                   default: ;
               endcase
           end
        // ----- weight-loader request fields
        5: if (dut_wl_req_valid && n_wlreq == mat) begin
               case (msub)
                   0: begin o_wl_req_op = 1'b1; x_wl_req_op = dut_wl_req_op ^ 2'd1; end
                   1: begin o_wl_req_row0 = 1'b1; x_wl_req_row0 = dut_wl_req_row0 ^ 12'd1; end
                   2: begin o_wl_req_rows = 1'b1; x_wl_req_rows = dut_wl_req_rows ^ 10'd1; end
                   3: begin o_wl_req_owner = 1'b1; x_wl_req_owner = dut_wl_req_owner ^ 32'd1; end
                   4: begin o_wl_req_layer = 1'b1; x_wl_req_layer = dut_wl_req_layer ^ 32'd1; end
                   5: begin o_wl_req_paddr = 1'b1; x_wl_req_paddr = dut_wl_req_paddr ^ 32'd16; end
                   default: ;
               endcase
           end
        // ----- non-conv hand-off
        6: if (dut_nc_start && n_ncs == mat) begin
               case (msub)
                   0: begin o_nc_node = 1'b1; x_nc_node = dut_nc_node ^ 8'd1; end
                   1: begin o_nc_op = 1'b1; x_nc_op = dut_nc_op ^ 4'd1; end
                   2: begin o_nc_profile = 1'b1; x_nc_profile = dut_nc_profile ^ 4'd1; end
                   3: begin o_nc_flags = 1'b1; x_nc_flags = dut_nc_flags ^ 8'd1; end
                   4: begin o_nc_c = 1'b1; x_nc_c = dut_nc_c ^ 8'd1; end
                   5: begin o_nc_h = 1'b1; x_nc_h = dut_nc_h ^ 10'd1; end
                   6: begin o_nc_w = 1'b1; x_nc_w = dut_nc_w ^ 10'd1; end
                   7: begin o_nc_cin = 1'b1; x_nc_cin = dut_nc_cin ^ 8'd1; end
                   8: begin o_nc_in_h = 1'b1; x_nc_in_h = dut_nc_in_h ^ 10'd1; end
                   9: begin o_nc_in_w = 1'b1; x_nc_in_w = dut_nc_in_w ^ 10'd1; end
                   10: begin o_nc_src_a_base = 1'b1; x_nc_src_a_base = dut_nc_src_a_base ^ 32'h1000; end
                   11: begin o_nc_dst_base = 1'b1; x_nc_dst_base = dut_nc_dst_base ^ 32'h1000; end
                   12: begin o_nc_param_w0 = 1'b1; x_nc_param_w0 = dut_nc_param_w0 ^ 32'd1; end
                   13: begin o_nc_param_w3 = 1'b1; x_nc_param_w3 = dut_nc_param_w3 ^ 32'h400000; end
                   14: begin o_nc_model = 1'b1; x_nc_model = dut_nc_model ^ 2'd1; end
                   15: begin o_nc_frame_id = 1'b1; x_nc_frame_id = dut_nc_frame_id ^ 16'd1; end
                   16: begin o_exec_sel = 1'b1; x_exec_sel = dut_exec_sel ^ 2'd1; end
                   17: begin o_wr_sel = 1'b1; x_wr_sel = dut_wr_sel ^ 2'd1; end
                   18: begin o_nc_frame_cfg = 1'b1; x_nc_frame_cfg = dut_nc_frame_cfg ^ 840'd1; end
                   19: begin o_nc_state_valid = 1'b1; x_nc_state_valid = ~dut_nc_state_valid; end
                   20: begin o_nc_src_b_base = 1'b1; x_nc_src_b_base = dut_nc_src_b_base ^ 32'h1000; end
                   default: ;
               endcase
           end
        // ----- selectors / identity / misc outputs held wrong
        7: begin o_exec_sel = 1'b1; x_exec_sel = dut_exec_sel ^ 2'd1; end
        8: begin o_wr_sel = 1'b1; x_wr_sel = dut_wr_sel ^ 2'd1; end
        9: begin o_os_write_target = 1'b1; x_os_write_target = dut_os_write_target ^ 2'd1; end
        10: begin o_par_plane_words = 1'b1; x_par_plane_words = dut_par_plane_words + 12'd1; end
        11: begin o_nx_weight_lease = 1'b1; x_nx_weight_lease = dut_nx_weight_lease ^ 64'd1; end
        12: begin o_nx_ref_bundle = 1'b1; x_nx_ref_bundle = dut_nx_ref_bundle ^ 512'd1; end
        13: begin o_nx_ref_valid = 1'b1; x_nx_ref_valid = ~dut_nx_ref_valid; end
        14: begin o_nx_ref_avail = 1'b1; x_nx_ref_avail = dut_nx_ref_avail ^ 7'd1; end
        // ----- timing: the DUT is made late by delaying what it waits for (rising edges of inputs) or the pulse (outputs)
        20: begin oi_par_release_ready = 1'b1; xi_par_release_ready = par_release_ready & prr_sr[0] & prr_sr[1] & prr_sr[2]; end   // done seen 3 cycles late
        21: if (vage < 5 && dut_disp_valid_probe) begin o_disp_ready = 1'b1; x_disp_ready = 1'b0; end                              // disp_ready late (until the 6th cycle)
        22: if (dut_os_ctl_valid && dut_os_ctl_op == 3'd2 && osage < 5) begin o_os_ctl_valid = 1'b1; x_os_ctl_valid = 1'b0; oi_os_ctl_ready = 1'b1; xi_os_ctl_ready = 1'b0; end   // SEAL valid 5 cycles late
        23: if (dut_tw_req_valid && twage < 5) begin o_tw_req_valid = 1'b1; x_tw_req_valid = 1'b0; oi_tw_req_ready = 1'b1; xi_tw_req_ready = 1'b0; end                    // writer job valid 5 cycles late
        24: begin o_node_done = 1'b1; x_node_done = nd_sr[49]; end                                                                 // node_done 50 cycles late
        25: begin oi_par_setup_ready = 1'b1; xi_par_setup_ready = par_setup_ready & psr_sr[0] & psr_sr[1] & psr_sr[2] & psr_sr[3] & psr_sr[4]; end   // parent idle seen 5 cycles late
        26: begin o_perf_cycles = 1'b1; x_perf_cycles = dut_perf_cycles + 32'd9; end
        27: begin o_perf_valid = 1'b1; x_perf_valid = dut_perf_valid | nd_sr[2]; end
        28: begin o_wload_done = 1'b1; x_wload_done = 1'b0; end                                                                     // echo suppressed (see 29 for delay)
        29: begin o_wload_done = 1'b1; x_wload_done = wl_req_sr_q; end                                                              // echo one cycle late
        // ----- protocol violations
        30: if (dut_par_setup_valid || sv_q) begin o_par_setup_valid = 1'b1; x_par_setup_valid = 1'b1; end                         // setup held 2 cycles
        31: if (dut_par_release_valid || rv_q) begin o_par_release_valid = 1'b1; x_par_release_valid = 1'b1; end                   // release held 2 cycles
        32: if (n_setup == 5 && ccyc[3:0] == 4'd7) begin o_node_done = 1'b1; x_node_done = 1'b1; end              // spurious node_done
        33: begin o_output_retired = 1'b1; x_output_retired = 1'b1; end
        34: begin o_output_retired = 1'b1; x_output_retired = 1'b0; end
        35: if ((ccyc % 97) == 50) begin o_engine_progress = 1'b1; x_engine_progress = 1'b1; end                                  // synthetic progress pulse
        36: if (wl_progress || sl_progress || cp_sr != 3'd0) begin o_engine_progress = 1'b1; x_engine_progress = 1'b0; end         // child progress not forwarded (pulses within 3 cycles of a child pulse dropped)
        37: begin o_nx_guard_any = 1'b1; x_nx_guard_any = 1'b0; end
        38: begin o_nx_guard_any = 1'b1; x_nx_guard_any = 1'b1; end
        39: begin o_node_fault_code = 1'b1; x_node_fault_code = dut_node_fault_code ^ 8'h02; end
        40: begin o_node_fault = 1'b1; x_node_fault = 1'b0; end
        41: begin o_node_fault = 1'b1; x_node_fault = nf_sr[9] & dut_node_fault; end                                              // node_fault 10 cycles late (limit 8)
        42: begin o_rl_req_layer = 1'b1; x_rl_req_layer = 8'd1; end
        43: begin o_rl_bundle_ready = 1'b1; x_rl_bundle_ready = 1'b1; end
        44: if (slv_q) begin o_sl_req_valid = 1'b1; x_sl_req_valid = 1'b0; end                                                      // valid dropped while waiting
        45: if (ov_q) begin o_os_ctl_descriptor_tag = 1'b1; x_os_ctl_descriptor_tag = dut_os_ctl_descriptor_tag ^ 32'd1; end       // payload changed while waiting
        47: if (dut_disp_valid_probe && vage >= 1) begin o_disp_ready = 1'b1; x_disp_ready = 1'b0; end                             // disp_ready only for the first cycle (a pulse, not a level)
        49: if (ccyc == 150) begin o_os_ctl_valid = 1'b1; x_os_ctl_valid = 1'bx; end                                                // X on a control output
        50: if (n_setup == 4 && ccyc[2:0] == 3'd5) begin o_sl_pool_free_pulse = 1'b1; x_sl_pool_free_pulse = 2'b11; end            // spurious pool free during a command
        51: if (n_setup == 2 && ccyc[3:0] == 4'd9 && n_pulse == 0) begin o_rl_req_valid = 1'b1; x_rl_req_valid = 1'b1; o_rl_req_node = 1'b1; x_rl_req_node = 8'd7; end   // extra record request
        52: begin o_tw_hflags = 1'b1; x_tw_hflags = dut_tw_hflags ^ 8'd3; end
        53: begin o_par_proof_valid = 1'b1; x_par_proof_valid = 1'b0; end
        55: begin o_nx_idle = 1'b1; x_nx_idle = 1'b1; end                                                                           // nx_idle stuck 1
        56: begin o_nx_idle = 1'b1; x_nx_idle = 1'b0; end                                                                           // nx_idle stuck 0
        57: if (dut_os_ctl_valid && dut_os_ctl_op == 3'd4 && n_osop == mat) begin o_os_ctl_target = 1'b1; x_os_ctl_target = dut_os_ctl_target ^ 2'd1; end
        58: begin o_perf_node = 1'b1; x_perf_node = dut_perf_node ^ 8'd1; end
        default: ;
        endcase
    end
    always @(posedge clk) wl_req_sr_q <= dut_wload_done;
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dut", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    params, ports = parse_ports(a.dut)
    names = [p[2] for p in ports]
    for m in MUT_OUT:
        if m not in names:
            sys.exit("p10_nx_mut_gen: mutable output %s is not a port of the DUT" % m)
    for m in MUT_IN:
        if m not in names:
            sys.exit("p10_nx_mut_gen: mutable input %s is not a port of the DUT" % m)
    out = []
    out.append("// GENERATED by p10_nx_mut_gen.py - port-level mutation wrapper of eits_p10_node_exec (never part of the design)")
    out.append("`timescale 1ns/1ps")
    pdecl = ", ".join("parameter %s %s = %s" % (p[0], p[1], p[2]) for p in params)
    out.append("module p10_nx_mut_wrap #(%s) (" % pdecl)
    out.append(",\n".join("    %s wire %s %s" % (d, w, n) for d, w, n in ports))
    out.append(");")
    width = {n: w for d, w, n in ports}
    direc = {n: d for d, w, n in ports}
    # dut_* wires for outputs, din_* for mutable inputs
    inst = []
    for d, w, n in ports:
        if d == "output":
            out.append("    wire %s dut_%s;" % (w, n))
            inst.append(".%s(dut_%s)" % (n, n))
        elif n in MUT_IN:
            out.append("    reg oi_%s; reg %s xi_%s;" % (n, w, n))
            out.append("    wire %s din_%s = oi_%s ? xi_%s : %s;" % (w, n, n, n, n))
            inst.append(".%s(din_%s)" % (n, n))
        else:
            inst.append(".%s(%s)" % (n, n))
    out.append("    wire dut_disp_valid_probe = disp_valid;")
    for n in MUT_OUT:
        w = width[n]
        out.append("    reg o_%s; reg %s x_%s;" % (n, w, n))
    for d, w, n in ports:
        if d == "output":
            if n in MUT_OUT:
                out.append("    assign %s = o_%s ? x_%s : dut_%s;" % (n, n, n, n))
            else:
                out.append("    assign %s = dut_%s;" % (n, n))
    pinst = ", ".join(".%s(%s)" % (p[1], p[1]) for p in params)
    out.append("    eits_p10_node_exec #(%s) u_dut (%s);" % (pinst, ", ".join(inst)))
    defaults = []
    for n in MUT_OUT:
        defaults.append("o_%s = 1'b0; x_%s = dut_%s;" % (n, n, n))
    for n in MUT_IN:
        defaults.append("oi_%s = 1'b0; xi_%s = %s;" % (n, n, n))
    body = TEMPLATE.replace("MUT_DEFAULTS", "\n        ".join(defaults))
    out.append(body)
    out.append("endmodule")
    open(a.out, "w").write("\n".join(out) + "\n")
    print("p10_nx_mut_gen: wrote %s (%d ports)" % (a.out, len(ports)))


if __name__ == "__main__":
    main()
