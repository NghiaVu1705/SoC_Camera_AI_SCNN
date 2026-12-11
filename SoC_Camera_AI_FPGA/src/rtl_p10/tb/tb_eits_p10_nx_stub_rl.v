`timescale 1ns/1ps
// tb_eits_p10_nx_stub_rl - behavioural stand-in of eits_p10_record_loader for the node_exec testbench.
//
// Same job/bundle protocol as the real loader (request FIFO of depth 4, a bundle is held with valid until
// bundle_ready, one record at a time, fault + error kind sticky until reset) but the record content comes from
// the generator hex files (+VECDIR=<dir>: exp_cmd.hex, exp_desc.hex, exp_meta.hex, exp_frame.hex, one line per
// node) and the timing is a parameter: hdr_lat extra cycles for the first record after reset (header read), then
// lat_min..lat_max random cycles per record (run-time inputs).  beat_pulse is a one-cycle pulse every BEAT_PERIOD cycles while a
// record is being fetched (the DDR beat events the top ORs into engine_progress).
// `corrupt` mutates the served bundle (negative tests): 1 node id, 2 META layer, 3 descriptor channels,
// 4 conv_kind, 5 k_blocks, 6 weight_rows, 7 op.
module tb_eits_p10_nx_stub_rl #(
    parameter integer BEAT_PERIOD = 33,
    parameter [31:0]  SEED        = 32'h2468_ACE1
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          req_valid,
    output wire          req_ready,
    input  wire [7:0]    req_node,
    input  wire [7:0]    req_layer,
    output wire          bundle_valid,
    input  wire          bundle_ready,
    output wire [3311:0] bundle_cmd,
    output wire [334:0]  bundle_desc,
    output wire [7:0]    bundle_node,
    output wire [7:0]    bundle_meta_layer,
    output wire [7:0]    bundle_op,
    output wire [7:0]    bundle_flags,
    output wire [839:0]  bundle_frame,
    output wire          fault,
    output wire [3:0]    error_kind,
    output wire          beat_pulse,
    input  wire          inj_fault,
    input  wire [3:0]    inj_kind,
    input  wire [3:0]    corrupt,
    input  wire [15:0]   hdr_lat,
    input  wire [15:0]   lat_min,
    input  wire [15:0]   lat_max,
    input  wire [15:0]   k_rdy,          // percent of cycles in which req_ready is held low
    output wire          idle,
    output wire [7:0]    last_req_layer,
    output reg  [31:0]   n_req,
    output reg  [31:0]   n_bundle
);
    reg [3311:0] m_cmd   [0:83];
    reg [334:0]  m_desc  [0:83];
    reg [255:0]  m_meta  [0:83];
    reg [839:0]  m_frame [0:83];
    string vecdir;
    reg    ok_files;
    initial begin
        ok_files = 1'b1;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NODE_EXEC: FAIL missing +VECDIR (record loader stub)");
            ok_files = 1'b0;
        end else begin
            $readmemh({vecdir, "/exp_cmd.hex"},   m_cmd);
            $readmemh({vecdir, "/exp_desc.hex"},  m_desc);
            $readmemh({vecdir, "/exp_meta.hex"},  m_meta);
            $readmemh({vecdir, "/exp_frame.hex"}, m_frame);
            if ((^m_cmd[0] === 1'bx) || (^m_cmd[83] === 1'bx) || (^m_desc[83] === 1'bx) ||
                (^m_meta[83] === 1'bx) || (^m_frame[83] === 1'bx)) begin
                $display("TB_P10_NODE_EXEC: FAIL record vectors missing or short in %0s", vecdir);
                ok_files = 1'b0;
            end
        end
        if (!ok_files) $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
    end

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

    reg [31:0] rnd_q;
    reg [7:0]  f_node [0:3];
    reg [7:0]  f_layer [0:3];
    reg [1:0]  f_wr, f_rd;
    reg [2:0]  f_cnt;
    reg [1:0]  st_q;                    // 0 idle, 1 fetch, 2 out
    reg [7:0]  cur_q;
    reg [7:0]  cur_layer_q;
    reg [31:0] timer_q;
    reg [31:0] beat_q;
    reg        hdr_done_q;
    reg        fault_q;
    reg [3:0]  kind_q;
    reg        pulse_q;
    reg        valid_q;
    reg gate_q;
    assign req_ready = !fault_q && (f_cnt < 3'd4) && !gate_q;
    assign idle      = (st_q == 2'd0) && (f_cnt == 3'd0);
    assign fault      = fault_q;
    assign error_kind = kind_q;
    assign beat_pulse = pulse_q;
    assign bundle_valid = valid_q;
    assign last_req_layer = cur_layer_q;

    wire [3311:0] cmd_raw  = m_cmd[cur_q];
    wire [334:0]  desc_raw = m_desc[cur_q];
    wire [255:0]  meta_raw = m_meta[cur_q];
    assign bundle_cmd   = (corrupt == 4'd4) ? (cmd_raw ^ (3312'd1 << 1860)) :
                          (corrupt == 4'd5) ? (cmd_raw + (3312'd1 << 1740)) :
                          (corrupt == 4'd6) ? (cmd_raw + (3312'd1 << 1704)) : cmd_raw;
    assign bundle_desc  = (corrupt == 4'd3) ? (desc_raw + (335'd1 << 72)) : desc_raw;
    assign bundle_node  = (corrupt == 4'd1) ? (meta_raw[39:32] ^ 8'd1) : meta_raw[39:32];
    assign bundle_meta_layer = (corrupt == 4'd2) ? (meta_raw[55:48] ^ 8'd1) : meta_raw[55:48];
    assign bundle_op    = (corrupt == 4'd7) ? (meta_raw[63:56] ^ 8'd1) : meta_raw[63:56];
    assign bundle_flags = meta_raw[79:72];
    assign bundle_frame = m_frame[cur_q];

    wire push = req_valid && req_ready;
    always @(posedge clk) begin
        if (!rst_n) begin
            rnd_q      <= SEED;
            gate_q     <= 1'b0;
            f_wr       <= 2'd0;
            f_rd       <= 2'd0;
            f_cnt      <= 3'd0;
            st_q       <= 2'd0;
            timer_q    <= 32'd0;
            beat_q     <= 32'd0;
            hdr_done_q <= 1'b0;
            fault_q    <= 1'b0;
            kind_q     <= 4'd0;
            pulse_q    <= 1'b0;
            valid_q    <= 1'b0;
            n_req      <= 32'd0;
            n_bundle   <= 32'd0;
            cur_q      <= 8'd0;
            cur_layer_q <= 8'd0;
        end else begin
            rnd_q   <= xs(rnd_q);
            gate_q  <= (k_rdy != 0) && ((rnd_q % 100) < k_rdy);
            pulse_q <= 1'b0;
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                kind_q  <= inj_kind;
            end
            if (push) begin
                f_node[f_wr]  <= req_node;
                f_layer[f_wr] <= req_layer;
                f_wr          <= f_wr + 2'd1;
                n_req         <= n_req + 32'd1;
            end
            case (st_q)
                2'd0: if (f_cnt != 3'd0 && !fault_q) begin
                    cur_q       <= f_node[f_rd];
                    cur_layer_q <= f_layer[f_rd];
                    f_rd        <= f_rd + 2'd1;
                    timer_q     <= lat_min + ((lat_max > lat_min) ? (rnd_q % (lat_max - lat_min + 1)) : 0) + (hdr_done_q ? 0 : hdr_lat);
                    beat_q      <= 32'd0;
                    hdr_done_q  <= 1'b1;
                    st_q        <= 2'd1;
                end
                2'd1: begin
                    if (timer_q != 32'd0) timer_q <= timer_q - 32'd1;
                    beat_q <= beat_q + 32'd1;
                    if (beat_q % BEAT_PERIOD == BEAT_PERIOD - 1) pulse_q <= 1'b1;
                    if (timer_q == 32'd0) begin
                        valid_q <= 1'b1;
                        st_q    <= 2'd2;
                    end
                end
                2'd2: if (bundle_ready && valid_q) begin
                    valid_q  <= 1'b0;
                    n_bundle <= n_bundle + 32'd1;
                    st_q     <= 2'd0;
                end
                default: st_q <= 2'd0;
            endcase
            // FIFO count: one coherent update per cycle
            if (push && !(st_q == 2'd0 && f_cnt != 3'd0 && !fault_q)) f_cnt <= f_cnt + 3'd1;
            else if (!push && (st_q == 2'd0 && f_cnt != 3'd0 && !fault_q)) f_cnt <= f_cnt - 3'd1;
        end
    end
endmodule
