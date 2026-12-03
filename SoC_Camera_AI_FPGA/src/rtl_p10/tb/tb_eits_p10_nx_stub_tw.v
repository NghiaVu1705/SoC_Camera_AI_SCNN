`timescale 1ns/1ps
// tb_eits_p10_nx_stub_tw - behavioural stand-in of eits_p10_tensor_writer (contract S3.4) for the node_exec TB.
//
// Job port as the real writer.  After a job is accepted the stub drains the typed output-store region through
// the REAL store drain port (one pixel per cycle as drain_ready allows: drain_local_pixel = i, drain_tag =
// tw_drain_tag_base + i, identity tw_id_*, descriptor_tag = tw_claim_tag, target = region) and pops every
// response (rsp_ready is a register).  It checks target / local pixel order / lane mask / format of every
// response and the lane data against the pattern the tile controller stub wrote, counts the useful bytes from
// the actual responses (popcount(lane mask) * (S32 ? 4 : 1)), waits k_ack_min..k_ack_max random cycles (DDR write
// acks) and then presents tw_done (held until popped) with the certificate.  drain_valid is dropped after the
// last pixel was accepted, long before tw_done (store RELEASE rule W16).  n_bad counts response mismatches.
module tb_eits_p10_nx_stub_tw #(
    parameter [31:0]  SEED    = 32'h5EED_1234
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         tw_req_valid,
    output wire         tw_req_ready,
    input  wire         tw_fmt,
    input  wire         tw_region,
    input  wire [8:0]   tw_pixels,
    input  wire [3:0]   tw_th,
    input  wire [4:0]   tw_tw,
    input  wire [15:0]  tw_ty,
    input  wire [15:0]  tw_tx,
    input  wire [15:0]  tw_H,
    input  wire [15:0]  tw_W,
    input  wire [7:0]   tw_C,
    input  wire [3:0]   tw_group,
    input  wire [11:0]  tw_lane_mask,
    input  wire [31:0]  tw_dst_base,
    input  wire [31:0]  tw_claim_tag,
    input  wire [31:0]  tw_drain_tag_base,
    input  wire [63:0]  tw_id_lease,
    input  wire [63:0]  tw_id_job,
    input  wire [31:0]  tw_id_corr,
    input  wire [1:0]   tw_model,
    input  wire [15:0]  tw_frame_id,
    input  wire [7:0]   tw_node,
    input  wire [7:0]   tw_hflags,
    output wire         tw_done_valid,
    input  wire         tw_done_ready,
    output wire [31:0]  tw_done_useful_bytes,
    output wire         tw_done_error,
    output wire         tw_fault,
    output wire [7:0]   tw_fault_code,
    output wire         tw_progress,
    // store drain port
    output wire [1:0]   drain_target,
    output wire [63:0]  drain_lease,
    output wire [63:0]  drain_job,
    output wire [31:0]  drain_bank_corr,
    output wire [31:0]  drain_descriptor_tag,
    output wire         drain_valid,
    output wire [7:0]   drain_local_pixel,
    output wire [31:0]  drain_tag,
    input  wire         drain_ready,
    input  wire         rsp_valid,
    output wire         rsp_ready,
    input  wire [1:0]   rsp_target,
    input  wire [11:0]  rsp_lane_mask,
    input  wire [7:0]   rsp_local_pixel,
    input  wire [1:0]   rsp_format,
    input  wire [383:0] rsp_payload,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire [15:0]  k_ack_min,
    input  wire [15:0]  k_ack_max,
    input  wire [15:0]  k_rdy,          // percent of cycles in which tw_req_ready is held low
    output wire         idle,
    output reg  [31:0]  n_jobs,
    output reg  [31:0]  n_bad
);
    // pattern written by tb_eits_p10_nx_stub_tc (the two functions must agree)
    function [7:0] pat8;
        input [15:0] ty;
        input [15:0] tx;
        input [8:0]  p;
        input [3:0]  l;
        input [3:0]  g;
        begin
            pat8 = ty[7:0] * 8'd7 + tx[7:0] * 8'd13 + p[7:0] * 8'd3 + {4'd0, l} * 8'd5 + {4'd0, g} * 8'd11 + 8'd1;
        end
    endfunction
    function [31:0] pat32;
        input [15:0] ty;
        input [15:0] tx;
        input [8:0]  p;
        input [3:0]  l;
        input [3:0]  g;
        begin
            pat32 = {pat8(ty, tx, p, l + 4'd3, g), pat8(ty, tx, p, l + 4'd2, g), pat8(ty, tx, p, l + 4'd1, g),
                     pat8(ty, tx, p, l, g)};
        end
    endfunction
    function [31:0] xs;
        input [31:0] s;
        reg   [31:0] t;
        begin
            t = s ^ (s << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction
    function [4:0] popc;
        input [11:0] m;
        integer i;
        begin
            popc = 5'd0;
            for (i = 0; i < 12; i = i + 1) popc = popc + {4'd0, m[i]};
        end
    endfunction

    reg [31:0] rnd_q;
    reg [1:0]  st_q;                   // 0 idle, 1 drain, 2 ack wait, 3 done pending
    reg        fmt_q, region_q;
    reg [8:0]  pix_q;
    reg [15:0] ty_q, tx_q;
    reg [3:0]  grp_q;
    reg [11:0] mask_q;
    reg [31:0] dbase_q, ctag_q;
    reg [63:0] lease_q, job_q;
    reg [31:0] corr_q;
    reg [8:0]  iss_q, rsp_cnt_q;
    reg        dv_q;
    reg        rr_q;
    reg [31:0] useful_q;
    reg [31:0] ack_q;
    reg        fault_q;
    reg [7:0]  code_q;
    reg        prog_q;
    integer    li;
    reg [31:0] lane_exp;
    reg [7:0]  b8;
    reg        bad_i;

    reg gate_q;
    assign tw_req_ready = rst_n && (st_q == 2'd0) && !gate_q;
    assign tw_done_valid = (st_q == 2'd3);
    assign tw_done_useful_bytes = useful_q;
    assign tw_done_error = 1'b0;
    assign tw_fault = fault_q;
    assign tw_fault_code = code_q;
    assign tw_progress = prog_q;
    assign idle = (st_q == 2'd0);
    assign drain_target = {1'b0, region_q};
    assign drain_lease = lease_q;
    assign drain_job = job_q;
    assign drain_bank_corr = corr_q;
    assign drain_descriptor_tag = ctag_q;
    assign drain_valid = dv_q;
    assign drain_local_pixel = iss_q[7:0];
    assign drain_tag = dbase_q + {23'd0, iss_q};
    assign rsp_ready = rr_q;

    always @(posedge clk) begin
        if (!rst_n) begin
            rnd_q   <= SEED;
            gate_q  <= 1'b0;
            st_q    <= 2'd0;
            dv_q    <= 1'b0;
            rr_q    <= 1'b0;
            fault_q <= 1'b0;
            code_q  <= 8'd0;
            prog_q  <= 1'b0;
            n_jobs  <= 32'd0;
            n_bad   <= 32'd0;
        end else begin
            rnd_q  <= xs(rnd_q);
            gate_q <= (k_rdy != 0) && ((rnd_q % 100) < k_rdy);
            prog_q <= 1'b0;
            if (inj_fault && !fault_q) begin fault_q <= 1'b1; code_q <= inj_code; end
            case (st_q)
                2'd0: if (tw_req_valid && tw_req_ready) begin
                    fmt_q     <= tw_fmt;
                    region_q  <= tw_region;
                    pix_q     <= tw_pixels;
                    ty_q      <= tw_ty;
                    tx_q      <= tw_tx;
                    grp_q     <= tw_group;
                    mask_q    <= tw_lane_mask;
                    dbase_q   <= tw_drain_tag_base;
                    ctag_q    <= tw_claim_tag;
                    lease_q   <= tw_id_lease;
                    job_q     <= tw_id_job;
                    corr_q    <= tw_id_corr;
                    iss_q     <= 9'd0;
                    rsp_cnt_q <= 9'd0;
                    useful_q  <= 32'd0;
                    dv_q      <= (tw_pixels != 9'd0);
                    rr_q      <= 1'b1;
                    n_jobs    <= n_jobs + 32'd1;
                    prog_q    <= 1'b1;
                    st_q      <= 2'd1;
                end
                2'd1: begin
                    if (dv_q && drain_ready) begin
                        iss_q <= iss_q + 9'd1;
                        if (iss_q + 9'd1 == pix_q) dv_q <= 1'b0;
                    end
                    if (rsp_valid && rr_q) begin
                        bad_i = 1'b0;
                        if (rsp_target != {1'b0, region_q}) bad_i = 1'b1;
                        if (rsp_local_pixel != rsp_cnt_q[7:0]) bad_i = 1'b1;
                        if (rsp_lane_mask != mask_q) bad_i = 1'b1;
                        if (rsp_format != {1'b0, fmt_q}) bad_i = 1'b1;
                        for (li = 0; li < 12; li = li + 1) begin
                            if (mask_q[li]) begin
                                b8 = pat8(ty_q, tx_q, rsp_cnt_q, li[3:0], grp_q);
                                lane_exp = fmt_q ? pat32(ty_q, tx_q, rsp_cnt_q, li[3:0], grp_q) : {{24{b8[7]}}, b8};
                                if (rsp_payload[32 * li +: 32] !== lane_exp) bad_i = 1'b1;
                            end
                        end
                        if (bad_i) n_bad <= n_bad + 32'd1;
                        useful_q  <= useful_q + {27'd0, popc(rsp_lane_mask)} * (fmt_q ? 32'd4 : 32'd1);
                        rsp_cnt_q <= rsp_cnt_q + 9'd1;
                        prog_q    <= 1'b1;
                        if (rsp_cnt_q + 9'd1 == pix_q) begin
                            rr_q  <= 1'b0;
                            ack_q <= k_ack_min + ((k_ack_max > k_ack_min) ? (rnd_q % (k_ack_max - k_ack_min + 1)) : 0);
                            st_q  <= 2'd2;
                        end
                    end
                end
                2'd2: begin
                    if (ack_q != 32'd0) ack_q <= ack_q - 32'd1;
                    else st_q <= 2'd3;
                end
                2'd3: if (tw_done_ready) begin
                    prog_q <= 1'b1;
                    st_q   <= 2'd0;
                end
                default: st_q <= 2'd0;
            endcase
        end
    end
    wire unused_ok = &{1'b0, tw_th, tw_tw, tw_H, tw_W, tw_C, tw_dst_base, tw_model, tw_frame_id, tw_node, tw_hflags, 1'b0};
endmodule
