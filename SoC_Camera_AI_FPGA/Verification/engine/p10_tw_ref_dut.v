// p10_tw_ref_dut.v - contract-derived BEHAVIOURAL reference DUTs of the P10 head writer and tensor writer, written by the
// independent DV engineer of block TW only to validate the testbenches (control run: the testbenches must PASS on it;
// mutation run: every planted bug must be killed, see p10_tw_mutants.sh).  Not synthesizable, not an RTL deliverable.
// Written from the Phase-12 contract S3.4 / S3.5 / S2.2 / S1.4 and Spec D.8 only (the author's RTL was not read).
//
//   p10_tw_ref_hw : same ports / parameters as eits_p10_head_writer
//   p10_tw_ref_tw : same ports / parameters as eits_p10_tensor_writer (contains p10_tw_ref_hw)
//
// Mutations are selected at run time by the plusarg +MUT=<n> (0 or absent = the correct reference); every mutated
// statement is guarded by (mut == n).  Tensor writer mutants are 1..29, head writer mutants 30..69.
`timescale 1ns/1ps

module p10_tw_ref_hw #(
    parameter [31:0] RING_SIZE   = 32'h0010_0000,
    parameter [7:0]  DTYPE       = 8'd1,
    parameter [31:0] DMA_TIMEOUT = 32'd1024,
    parameter [5:0]  MAX_OUT     = 6'd32
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    input  wire [31:0]  wd_limit,
    input  wire         head_valid,
    output wire         head_ready,
    input  wire [7:0]   head_model,
    input  wire [15:0]  head_frame_id,
    input  wire [7:0]   head_node_id,
    input  wire [7:0]   head_group,
    input  wire [7:0]   head_flags,
    input  wire [15:0]  head_c,
    input  wire [15:0]  head_h,
    input  wire [15:0]  head_w,
    input  wire [15:0]  head_tile_y,
    input  wire [15:0]  head_tile_x,
    input  wire [31:0]  head_byte_len,
    input  wire         tile_valid,
    output wire         tile_ready,
    input  wire [255:0] tile_data,
    input  wire         tile_last,
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err,
    output wire         commit_valid,
    output wire [31:0]  commit_addr,
    output wire [31:0]  commit_len,
    output wire         fault,
    output wire [7:0]   fault_code,
    output wire         progress,
    output wire         busy
);
    localparam [2:0] S_IDLE = 3'd0, S_WAIT = 3'd1, S_PAY = 3'd2, S_HEAD = 3'd3;

    integer mut;
    initial if (!$value$plusargs("MUT=%d", mut)) mut = 0;

    reg [2:0]   st;
    reg [31:0]  wrc, rdc;
    reg [7:0]   d_model, d_node, d_group, d_flags;
    reg [15:0]  d_frame, d_c, d_h, d_w, d_ty, d_tx;
    reg [31:0]  d_len, nb, need, crc, beats_in;
    reg         q_valid;
    reg [31:0]  q_addr;
    reg [255:0] q_data;
    reg [31:0]  q_mask;
    integer     out_cnt;
    reg [31:0]  wait_cnt, tmo_cnt;
    reg         fault_r;
    reg [7:0]   code_r;
    reg         commit_r, prog_r;
    reg [31:0]  commit_a, commit_l;
    reg         head_sent;
    reg [31:0]  since_ack;                         // free running: cycles since the last ACK (mutant 46)

    // CRC-32 (reflected 0xEDB88320) over the first nbytes bytes of a beat
    function [31:0] crc_bytes(input [31:0] c_in, input [255:0] data, input integer nbytes);
        integer i, j;
        reg [31:0] c;
        reg [7:0] b;
        begin
            c = c_in;
            for (i = 0; i < nbytes; i = i + 1) begin
                b = data[8 * i +: 8];
                for (j = 0; j < 8; j = j + 1) begin
                    if ((c[0] ^ b[0]) == 1'b1) c = (c >> 1) ^ 32'hEDB88320;
                    else c = c >> 1;
                    b = b >> 1;
                end
            end
            crc_bytes = c;
        end
    endfunction

    wire [31:0] free_w   = RING_SIZE - (wrc - rdc);
    wire        space_ok = (mut == 38) ? (free_w > need) : (free_w >= need);          // 38: needs strictly more than the record
    wire        room     = ((out_cnt + (q_valid ? 1 : 0)) < ((mut == 63) ? 64 : MAX_OUT));   // 63: outstanding limit ignored
    assign head_ready   = (st == S_IDLE) && !fault_r;
    assign tile_ready   = (st == S_PAY) && !fault_r && (beats_in < nb) && (!q_valid || wq_ready) && room;
    assign wq_valid     = q_valid && !fault_r;
    assign wq_addr      = q_addr;
    assign wq_data      = q_data;
    assign wq_mask      = q_mask;
    assign wq_last      = 1'b1;
    assign wr_ptr       = wrc;
    assign rd_ptr       = rdc;
    assign free_bytes   = (mut == 55) ? (free_w + 32) : free_w;                        // 55: free_bytes off by one head
    assign commit_valid = commit_r;
    assign commit_addr  = commit_a;
    assign commit_len   = commit_l;
    assign fault        = fault_r;
    assign fault_code   = code_r;
    assign progress     = prog_r;
    assign busy         = (mut == 58) ? 1'b0 : (st != S_IDLE);                         // 58: busy never high

    reg [255:0] hdr;
    reg [31:0]  n_wait, pay_off, mcrc;
    reg         n_prog;
    integer     bb;
    always @(posedge clk) begin
        if (!rst_n) begin
            if (mut != 64) st <= S_IDLE;                                              // 64: head writer state survives a reset
            if (mut != 65) wrc <= 32'd0;                                              // 65: ring write pointer survives a reset
            rdc <= 32'd0; q_valid <= 1'b0; out_cnt <= 0; wait_cnt <= 32'd0; tmo_cnt <= 32'd0;
            fault_r <= 1'b0; code_r <= 8'd0; commit_r <= 1'b0; prog_r <= 1'b0; beats_in <= 32'd0; head_sent <= 1'b0;
            nb <= 32'd0; need <= 32'd0; since_ack <= 32'd0;
        end else begin
            n_prog = 1'b0;
            commit_r <= 1'b0;
            since_ack <= ack_valid ? 32'd0 : since_ack + 1;
            // ---- ACK from the CPU
            if (ack_valid) begin
                rdc <= (mut == 49) ? (rdc + ack_len - 32) : (rdc + ack_len);           // 49: ACK short by 32 B
                if (mut != 45) wait_cnt <= 32'd0;                                      // 45: an ACK does not restart the wait count
                n_prog = 1'b1;
            end
            // ---- write channel bookkeeping
            if (q_valid && wq_ready && !fault_r) begin out_cnt <= out_cnt + 1 - (wr_done ? 1 : 0); q_valid <= 1'b0; n_prog = 1'b1; end
            else if (wr_done) out_cnt <= out_cnt - 1;
            if (wr_done) begin tmo_cnt <= 32'd0; n_prog = 1'b1; end
            else if (out_cnt > 0 || q_valid) begin
                tmo_cnt <= tmo_cnt + 1;
                if (tmo_cnt + 1 >= DMA_TIMEOUT && !fault_r && mut != 50) begin fault_r <= 1'b1; code_r <= 8'h07; end   // 50: no DMA timeout
            end
            if (wr_err && !fault_r && mut != 51) begin fault_r <= 1'b1; code_r <= 8'h07; end                         // 51: wr_err ignored
            case (st)
                S_IDLE: begin
                    if (head_valid && !fault_r) begin
                        d_model <= head_model; d_frame <= head_frame_id; d_node <= head_node_id; d_group <= head_group;
                        d_flags <= head_flags; d_c <= head_c; d_h <= head_h; d_w <= head_w; d_ty <= head_tile_y;
                        d_tx <= head_tile_x; d_len <= head_byte_len;
                        nb <= (head_byte_len + 31) / 32;
                        need <= 32 + 32 * ((head_byte_len + 31) / 32);
                        crc <= (mut == 31) ? 32'd0 : 32'hFFFF_FFFF;                       // 31: CRC init 0
                        beats_in <= 32'd0; head_sent <= 1'b0;
                        n_prog = 1'b1;
                        wait_cnt <= 32'd0;
                        if ((head_byte_len == 32'd0 && mut != 47) || (head_byte_len > 32'd6144 && mut != 48)) begin   // 47/48: bad lengths accepted
                            fault_r <= 1'b1; code_r <= 8'h08;
                        end else st <= S_WAIT;
                    end
                end
                S_WAIT: begin
                    if (space_ok) begin
                        st <= S_PAY;
                        beats_in <= 32'd0;
                    end else if (!fault_r) begin
                        n_wait = ack_valid ? ((mut == 45) ? wait_cnt + 1 : 32'd0) : wait_cnt + 1;
                        wait_cnt <= n_wait;
                        if (n_wait != 0 && (n_wait % ((mut == 59) ? 100 : 64)) == 0 && mut != 43) n_prog = 1'b1;   // heartbeat every 64 cycles; 43: none, 59: every 100
                        if (((mut == 46) ? (since_ack >= wd_limit) : (n_wait >= ((mut == 44) ? (wd_limit * 2) : wd_limit))) && wd_limit != 0) begin   // 44: fault at 2*wd_limit, 46: counts since the last ACK only
                            fault_r <= 1'b1; code_r <= (mut == 56) ? 8'h07 : 8'h08;                       // 56: wrong fault code
                        end
                    end
                end
                S_PAY: begin
                    if (tile_valid && tile_ready) begin
                        pay_off = (mut == 42) ? (wrc + 32 + 32 * beats_in) : ((wrc + 32 + 32 * beats_in) % RING_SIZE);   // 42: payload does not wrap
                        q_valid <= 1'b1;
                        q_addr <= ring_base + pay_off;
                        q_data <= tile_data;
                        q_mask <= (mut == 52) ? 32'h7FFF_FFFF : 32'hFFFF_FFFF;            // 52: top byte of every payload beat masked
                        if (mut == 30 && beats_in + 1 == nb) begin                          // 30: CRC over the real length only (padding excluded)
                            bb = d_len - beats_in * 32;
                            mcrc = crc_bytes(crc, tile_data, bb);
                            crc <= mcrc;
                        end else crc <= crc_bytes(crc, tile_data, 32);
                        beats_in <= beats_in + 1;
                        n_prog = 1'b1;
                        if (beats_in + 1 == nb) st <= S_HEAD;
                    end
                end
                S_HEAD: begin
                    // head after every payload request was acknowledged (39: the head does not wait for the acks)
                    if (!q_valid && (out_cnt == 0 || mut == 39) && !head_sent && !fault_r) begin
                        hdr = 256'd0;
                        hdr[31:0]    = 32'h45484452;
                        hdr[39:32]   = (mut == 33) ? 8'd1 : 8'd2;                          // 33: version 1
                        hdr[47:40]   = d_model;
                        hdr[55:48]   = DTYPE;
                        hdr[63:56]   = (mut == 34) ? 8'd0 : {6'd0, d_flags[1:0]};          // 34: flags dropped
                        hdr[95:64]   = (mut == 57) ? {16'hFFFF, d_frame} : {16'd0, d_frame};   // 57: frame_id upper half garbage
                        hdr[103:96]  = d_node;
                        hdr[111:104] = (mut == 37) ? 8'd0 : d_group;                       // 37: group byte missing
                        hdr[127:112] = d_c;
                        hdr[143:128] = d_h;
                        hdr[159:144] = d_w;
                        hdr[191:160] = (mut == 35) ? (32 * ((d_len + 31) / 32)) : d_len;   // 35: byte_len = padded length
                        hdr[207:192] = (mut == 36) ? d_tx : d_ty;                          // 36: tile_y/tile_x swapped
                        hdr[223:208] = (mut == 36) ? d_ty : d_tx;
                        hdr[255:224] = (mut == 32) ? crc : ~crc;                           // 32: no final XOR
                        q_valid <= 1'b1;
                        q_addr <= ring_base + (((mut == 62) ? (wrc + 32) : wrc) % RING_SIZE);   // 62: head 32 B too late
                        q_data <= hdr;
                        q_mask <= 32'hFFFF_FFFF;
                        head_sent <= 1'b1;
                        n_prog = 1'b1;
                    end else if (head_sent && !q_valid && (out_cnt == 0 || mut == 54) && !fault_r) begin   // 54: commit before the head ack
                        commit_r <= 1'b1;
                        commit_a <= ring_base + (wrc % RING_SIZE);
                        commit_l <= (mut == 41) ? (need - 32) : need;                      // 41: commit_len without the head
                        wrc <= (mut == 40) ? (wrc + need - 32) : (wrc + need);             // 40: wr_ptr advances without the head
                        n_prog = 1'b1;
                        st <= S_IDLE;
                    end
                end
                default: st <= S_IDLE;
            endcase
            prog_r <= n_prog;
        end
    end
endmodule

module p10_tw_ref_tw #(
    parameter [31:0] RING_SIZE   = 32'h0010_0000,
    parameter [31:0] DMA_TIMEOUT = 32'd1024,
    parameter [5:0]  MAX_OUT     = 6'd32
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
    input  wire [63:0]  rsp_lease,
    input  wire [63:0]  rsp_job,
    input  wire [31:0]  rsp_bank_corr,
    input  wire [31:0]  rsp_descriptor_tag,
    input  wire [31:0]  rsp_tag,
    input  wire [1:0]   rsp_format,
    input  wire [11:0]  rsp_lane_mask,
    input  wire [7:0]   rsp_local_pixel,
    input  wire [15:0]  rsp_global_pixel,
    input  wire [383:0] rsp_payload,
    output wire         wq_valid_w0,
    input  wire         wq_ready_w0,
    output wire [31:0]  wq_addr_w0,
    output wire [255:0] wq_data_w0,
    output wire [31:0]  wq_mask_w0,
    output wire         wq_last_w0,
    input  wire         wr_done_w0,
    input  wire         wr_err_w0,
    output wire         wq_valid_w1,
    input  wire         wq_ready_w1,
    output wire [31:0]  wq_addr_w1,
    output wire [255:0] wq_data_w1,
    output wire [31:0]  wq_mask_w1,
    output wire         wq_last_w1,
    input  wire         wr_done_w1,
    input  wire         wr_err_w1,
    input  wire [31:0]  ring_base,
    input  wire         ack_valid,
    input  wire [31:0]  ack_len,
    output wire [31:0]  wr_ptr,
    output wire [31:0]  rd_ptr,
    output wire [31:0]  free_bytes,
    input  wire [31:0]  wd_limit,
    output wire         head_commit_valid,
    output wire [31:0]  head_commit_addr,
    output wire [31:0]  head_commit_len,
    output wire         fault,
    output wire [7:0]   fault_code,
    output wire         progress,
    output wire         busy
);
    localparam [2:0] T_IDLE = 3'd0, T_RUN = 3'd1, T_HEAD = 3'd2, T_DONE = 3'd3;
    localparam integer FD = 128;

    integer mut;
    initial if (!$value$plusargs("MUT=%d", mut)) mut = 0;

    reg [2:0]   st;
    reg         j_fmt;
    reg         j_region;
    reg [8:0]   j_pixels;
    reg [3:0]   j_th;
    reg [4:0]   j_tw;
    reg [15:0]  j_ty, j_tx, j_H, j_W;
    reg [7:0]   j_C;
    reg [3:0]   j_group;
    reg [11:0]  j_mask;
    reg [31:0]  j_dst, j_dtag, j_dbase;
    reg [63:0]  j_lease, j_jobid;
    reg [31:0]  j_corr;
    reg [1:0]   j_model;
    reg [15:0]  j_frame;
    reg [7:0]   j_node, j_hflags;

    reg [31:0]  req_cnt, rsp_cnt;
    reg [31:0]  useful;
    reg         fault_r;
    reg [7:0]   code_r;
    reg         done_v;
    reg         prog_r;
    reg [7:0]   rowbuf [0:11][0:15];
    reg [31:0]  row_off;
    reg [31:0]  f_addr [0:FD-1];
    reg [255:0] f_data [0:FD-1];
    reg [31:0]  f_mask [0:FD-1];
    integer     f_wr, f_rd;
    reg         q_valid;
    reg [31:0]  q_addr, q_mask;
    reg [255:0] q_data;
    integer     out0;
    reg [31:0]  tmo0;
    reg [7:0]   hbuf [0:6207];
    integer     hlen, hbeats_sent, hnb;
    reg         h_hvalid;
    reg         h_tvalid;
    reg [255:0] h_tdata;
    reg         h_tlast;
    reg [15:0]  c_H, c_W;                         // (H,W) product cache
    reg [31:0]  c_hw;
    reg         c_valid;
    integer     idle_cnt;
    reg         hw_head_ready, hw_tile_ready, hw_commit, hw_fault, hw_prog, hw_busy;
    wire        hw_head_ready_w, hw_tile_ready_w, hw_commit_w, hw_fault_w, hw_prog_w, hw_busy_w;
    wire [7:0]  hw_code;
    wire [31:0] hw_commit_addr, hw_commit_len;

    p10_tw_ref_hw #(.RING_SIZE(RING_SIZE), .DTYPE(8'd1), .DMA_TIMEOUT(DMA_TIMEOUT), .MAX_OUT(MAX_OUT)) u_hw (
        .clk(clk), .rst_n(rst_n), .ring_base(ring_base), .ack_valid(ack_valid), .ack_len(ack_len), .wr_ptr(wr_ptr),
        .rd_ptr(rd_ptr), .free_bytes(free_bytes), .wd_limit(wd_limit),
        .head_valid(h_hvalid), .head_ready(hw_head_ready_w), .head_model({6'd0, j_model}), .head_frame_id(j_frame),
        .head_node_id(j_node), .head_group({4'd0, j_group}), .head_flags(j_hflags), .head_c({8'd0, j_C}), .head_h(j_H),
        .head_w(j_W), .head_tile_y(j_ty), .head_tile_x(j_tx), .head_byte_len(hlen[31:0]),
        .tile_valid(h_tvalid), .tile_ready(hw_tile_ready_w), .tile_data(h_tdata), .tile_last(h_tlast),
        .wq_valid(wq_valid_w1), .wq_ready(wq_ready_w1), .wq_addr(wq_addr_w1), .wq_data(wq_data_w1), .wq_mask(wq_mask_w1),
        .wq_last(wq_last_w1), .wr_done(wr_done_w1), .wr_err(wr_err_w1),
        .commit_valid(hw_commit_w), .commit_addr(hw_commit_addr), .commit_len(hw_commit_len),
        .fault(hw_fault_w), .fault_code(hw_code), .progress(hw_prog_w), .busy(hw_busy_w));
    assign head_commit_valid = hw_commit_w;
    assign head_commit_addr  = hw_commit_addr;
    assign head_commit_len   = hw_commit_len;

    function integer popc12(input [11:0] m);
        integer k;
        begin
            popc12 = 0;
            for (k = 0; k < 12; k = k + 1) popc12 = popc12 + m[k];
        end
    endfunction
    function prefix_ok(input [11:0] m);
        begin
            prefix_ok = (m != 12'd0) && (((m + 12'd1) & m) == 12'd0);
        end
    endfunction

    wire [31:0] fcount = f_wr - f_rd;
    assign tw_req_ready = (st == T_IDLE) && !fault_r && !done_v;
    assign tw_done_valid = done_v;
    assign tw_done_useful_bytes = useful;
    assign tw_done_error = fault_r;
    assign drain_target = {1'b0, j_region};
    assign drain_lease = j_lease;
    assign drain_job = j_jobid;
    assign drain_bank_corr = j_corr;
    assign drain_descriptor_tag = j_dtag;
    assign drain_valid = ((st == T_RUN) && !fault_r && (req_cnt < j_pixels)) || (mut == 23 && st == T_DONE);   // 23: drain_valid stays high when done
    assign drain_local_pixel = req_cnt[7:0];
    assign drain_tag = (mut == 10) ? (j_dbase + req_cnt + 1) : (j_dbase + req_cnt);                          // 10: tag off by one
    assign rsp_ready = !fault_r && !(st == T_RUN && fcount + 32 > FD);
    assign wq_valid_w0 = q_valid && !fault_r;
    assign wq_addr_w0 = q_addr;
    assign wq_data_w0 = q_data;
    assign wq_mask_w0 = (mut == 1) ? ~q_mask : q_mask;                                                        // 1: mask polarity inverted
    assign wq_last_w0 = (mut == 11) ? 1'b0 : 1'b1;                                                            // 11: last = 0
    assign fault = fault_r | hw_fault_w;
    assign fault_code = fault_r ? code_r : hw_code;
    assign progress = prog_r | hw_prog_w | (mut == 19 && idle_cnt == 100);                                    // 19: synthetic pulse while idle
    assign busy = (st != T_IDLE) | hw_busy_w;

    integer l, x, k2, ll;
    reg [31:0] A, hw_, o;
    reg [255:0] d1, d2, tb;
    reg [31:0] m1, m2;
    reg n_prog, stray;
    integer n_wrp, n_hlen;
    reg [31:0] w32;
    reg [3:0] g_eff;
    always @(posedge clk) begin
        if (!rst_n) begin
            st <= T_IDLE; fault_r <= 1'b0; code_r <= 8'd0; prog_r <= 1'b0; req_cnt <= 32'd0; rsp_cnt <= 32'd0;
            if (mut != 28) done_v <= 1'b0;                                                    // 28: tw_done_valid survives a reset
            useful <= 32'd0; q_valid <= 1'b0; out0 <= 0; tmo0 <= 32'd0; h_hvalid <= 1'b0; h_tvalid <= 1'b0;
            if (mut != 29) begin f_wr <= 0; f_rd <= 0; end                                      // 29: beat FIFO not flushed by a reset
            hlen <= 0; hbeats_sent <= 0; c_valid <= 1'b0; idle_cnt <= 0;
        end else begin
            n_prog = 1'b0;
            n_wrp = f_wr; n_hlen = hlen;
            if (st == T_IDLE) idle_cnt <= idle_cnt + 1; else idle_cnt <= 0;
            // ---------------- W0 sender
            if (q_valid && wq_ready_w0 && !fault_r) begin
                q_valid <= 1'b0; out0 <= out0 + 1 - (wr_done_w0 ? 1 : 0); n_prog = 1'b1;
            end else if (wr_done_w0) out0 <= out0 - 1;
            if (wr_done_w0) begin tmo0 <= 32'd0; n_prog = 1'b1; end
            else if (out0 > 0 || q_valid) begin
                tmo0 <= tmo0 + 1;
                if (tmo0 + 1 >= DMA_TIMEOUT && !fault_r && mut != 16) begin fault_r <= 1'b1; code_r <= 8'h07; end   // 16: no DMA timeout
            end
            if (wr_err_w0 && !fault_r && mut != 17) begin fault_r <= 1'b1; code_r <= 8'h07; end                         // 17: wr_err ignored
            if ((!q_valid || (q_valid && wq_ready_w0)) && fcount != 0 && out0 + (q_valid ? 1 : 0) < ((mut == 18) ? 64 : MAX_OUT) && !fault_r) begin   // 18: MAX_OUT ignored
                q_valid <= 1'b1; q_addr <= f_addr[f_rd % FD]; q_data <= f_data[f_rd % FD]; q_mask <= f_mask[f_rd % FD];
                f_rd <= f_rd + 1;
            end
            // ---------------- job accept
            if (tw_req_valid && tw_req_ready) begin
                j_fmt <= tw_fmt; j_region <= tw_region; j_pixels <= tw_pixels; j_th <= tw_th; j_tw <= tw_tw; j_ty <= tw_ty;
                j_tx <= tw_tx; j_H <= tw_H; j_W <= tw_W; j_C <= tw_C; j_group <= tw_group; j_mask <= tw_lane_mask;
                j_dst <= tw_dst_base; j_dtag <= tw_claim_tag; j_dbase <= tw_drain_tag_base; j_lease <= tw_id_lease;
                j_jobid <= tw_id_job; j_corr <= tw_id_corr; j_model <= tw_model; j_frame <= tw_frame_id; j_node <= tw_node;
                j_hflags <= tw_hflags;
                req_cnt <= 32'd0; rsp_cnt <= 32'd0; useful <= 32'd0; n_hlen = 0; n_prog = 1'b1;
                if ((!prefix_ok(tw_lane_mask) && mut != 24) || tw_pixels < 9'd1 || tw_pixels > 9'd128 || tw_tw < 5'd1 || tw_tw > 5'd16 ||
                    tw_th < 4'd1 || tw_th > 4'd8 || (tw_th * tw_tw != tw_pixels && mut != 25) || (tw_group > 4'd10 && mut != 15) ||
                    tw_H == 16'd0 || tw_W == 16'd0) begin          // 24: non-prefix mask accepted, 25: th*tw != pixels accepted, 15: group 11 accepted
                    fault_r <= 1'b1; code_r <= (mut == 14) ? 8'h03 : 8'h02;                      // 14: wrong shape fault code
                end else st <= T_RUN;
            end
            // ---------------- drain requests / responses
            if (st == T_RUN && drain_valid && drain_ready) begin req_cnt <= req_cnt + 1; n_prog = 1'b1; end
            if (rsp_valid && rsp_ready) begin
                n_prog = 1'b1;
                stray = !(st == T_RUN) || (rsp_cnt >= j_pixels);
                if (stray) begin
                    if (!fault_r && mut != 13) begin fault_r <= 1'b1; code_r <= 8'h0B; end            // 13: stray response ignored
                end else begin
                    if ((rsp_target !== {1'b0, j_region} || rsp_local_pixel !== rsp_cnt[7:0] ||
                         (rsp_lane_mask !== j_mask && mut != 12) || rsp_format !== {1'b0, j_fmt}) && !fault_r) begin   // 12: lane mask not checked
                        fault_r <= 1'b1; code_r <= 8'h0B;
                    end
                    useful <= useful + ((mut == 7) ? 12 : popc12(rsp_lane_mask)) * ((j_fmt && mut != 26) ? 4 : 1);   // 7: certificate counts 12 lanes, 26: HEAD bytes not x4
                    rsp_cnt <= rsp_cnt + 1;
                    x = rsp_cnt % j_tw;
                    if (!j_fmt) begin
                        for (l = 0; l < 12; l = l + 1) rowbuf[l][x] = rsp_payload[32 * l +: 8];
                        if (x == 0) row_off = {16'd0, rsp_global_pixel};
                        if (x == j_tw - 1) begin
                            // the (H,W) product: cached; mutant 8 keys the cache on H only
                            if (c_valid && ((c_H == j_H && c_W == j_W) || (mut == 8 && c_H == j_H))) hw_ = c_hw;
                            else begin hw_ = j_H * j_W; c_H <= j_H; c_W <= j_W; c_hw <= hw_; c_valid <= 1'b1; end
                            for (l = 0; l < 12; l = l + 1) begin
                                if (j_mask[l]) begin
                                    ll = (mut == 2 && l < 2) ? (l ^ 1) : l;                          // 2: lanes 0/1 swapped
                                    A = j_dst + (12 * j_group + ll) * hw_ + row_off - ((mut == 3) ? {16'd0, j_tx} : 32'd0);   // 3: tile x ignored
                                    o = A & 32'd31;
                                    d1 = 256'd0; d2 = 256'd0; m1 = 32'd0; m2 = 32'd0;
                                    for (k2 = 0; k2 < j_tw; k2 = k2 + 1) begin
                                        if (o + k2 < 32) begin
                                            d1[8 * (o + k2) +: 8] = rowbuf[l][(mut == 20) ? (j_tw - 1 - k2) : k2];   // 20: row reversed
                                            m1[o + k2] = 1'b1;
                                        end else begin
                                            d2[8 * (o + k2 - 32) +: 8] = rowbuf[l][(mut == 20) ? (j_tw - 1 - k2) : k2];
                                            m2[o + k2 - 32] = 1'b1;
                                        end
                                    end
                                    if (mut == 6) m2 = m2 >> 1;                                       // 6: wrong mask on the second beat
                                    f_addr[n_wrp % FD] = A & ~32'd31; f_data[n_wrp % FD] = d1; f_mask[n_wrp % FD] = m1;
                                    n_wrp = n_wrp + 1;
                                    if (m2 != 32'd0 && mut != 4) begin                                // 4: second beat dropped
                                        f_addr[n_wrp % FD] = (A & ~32'd31) + 32; f_data[n_wrp % FD] = d2; f_mask[n_wrp % FD] = m2;
                                        n_wrp = n_wrp + 1;
                                    end
                                    if (mut == 5 && m2 == 32'd0 && (o + j_tw) == 32) begin           // 5: extra duplicate beat when the segment ends exactly at the beat end
                                        f_addr[n_wrp % FD] = A & ~32'd31; f_data[n_wrp % FD] = d1; f_mask[n_wrp % FD] = m1;
                                        n_wrp = n_wrp + 1;
                                    end
                                end
                            end
                        end
                    end else begin
                        // HEAD payload bytes: element order pixel raster x lanes 0..live-1 (mutant 21: lane-major per tile row)
                        k2 = 0;
                        for (l = 0; l < 12; l = l + 1)
                            if (j_mask[l]) begin
                                w32 = rsp_payload[32 * l +: 32];
                                hbuf[n_hlen + 4 * k2 + 0] = w32[7:0];
                                hbuf[n_hlen + 4 * k2 + 1] = w32[15:8];
                                hbuf[n_hlen + 4 * k2 + 2] = w32[23:16];
                                hbuf[n_hlen + 4 * k2 + 3] = w32[31:24];
                                k2 = k2 + 1;
                            end
                        if (mut == 21 && k2 > 1) begin                                               // 21: lanes 0 and 1 of every pixel swapped in the payload
                            w32 = {hbuf[n_hlen + 3], hbuf[n_hlen + 2], hbuf[n_hlen + 1], hbuf[n_hlen + 0]};
                            hbuf[n_hlen + 0] = hbuf[n_hlen + 4]; hbuf[n_hlen + 1] = hbuf[n_hlen + 5]; hbuf[n_hlen + 2] = hbuf[n_hlen + 6]; hbuf[n_hlen + 3] = hbuf[n_hlen + 7];
                            hbuf[n_hlen + 4] = w32[7:0]; hbuf[n_hlen + 5] = w32[15:8]; hbuf[n_hlen + 6] = w32[23:16]; hbuf[n_hlen + 7] = w32[31:24];
                        end
                        n_hlen = n_hlen + 4 * k2;
                    end
                end
            end
            // ---------------- completion
            if (st == T_RUN && !fault_r && rsp_cnt == j_pixels && req_cnt == j_pixels) begin
                if (!j_fmt) begin
                    if (fcount == 0 && !q_valid && (out0 == 0 || mut == 9)) begin st <= T_DONE; done_v <= 1'b1; end    // 9: done before the last ack
                end else begin
                    st <= T_HEAD; hbeats_sent <= 0; h_hvalid <= 1'b1;
                end
            end
            if (st == T_HEAD && !fault_r) begin
                hnb = (hlen + 31) / 32;
                if (h_hvalid && hw_head_ready_w) h_hvalid <= 1'b0;
                if (!h_hvalid && hbeats_sent < hnb && (!h_tvalid || hw_tile_ready_w)) begin
                    tb = 256'd0;
                    for (k2 = 0; k2 < 32; k2 = k2 + 1) tb[8 * k2 +: 8] = (hbeats_sent * 32 + k2 < hlen) ? hbuf[hbeats_sent * 32 + k2] : 8'd0;
                    h_tvalid <= 1'b1; h_tdata <= tb; h_tlast <= (hbeats_sent == hnb - 1);
                    hbeats_sent <= hbeats_sent + 1;
                end else if (h_tvalid && hw_tile_ready_w) h_tvalid <= 1'b0;
                if (hw_commit_w) begin st <= T_DONE; done_v <= 1'b1; h_tvalid <= 1'b0; end
            end
            if (st == T_DONE && done_v && tw_done_ready) begin done_v <= 1'b0; st <= T_IDLE; end
            else if (st == T_DONE && done_v && mut == 22) done_v <= 1'b0;                              // 22: tw_done_valid dropped before it is popped
            f_wr <= n_wrp; hlen <= n_hlen;
            prog_r <= n_prog;
        end
    end
endmodule
