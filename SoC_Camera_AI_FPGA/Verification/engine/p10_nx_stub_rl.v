// p10_nx_stub_rl - record loader model for the independent node_exec testbench
// (block NX, contract S1.2 / S3.3 record prefetch, W17 template capture, S2.2 R0).
//
// Serves the 84 node records of the real record bundle (rec_cmd / rec_desc / rec_frame / rec_meta .hex written by p10_nx_ref.py
// from records.bundle, +VECDIR): a request FIFO of depth 4 (as built), one record fetched at a time (latency lat_first once after
// reset + lat_min..lat_max), the bundle is presented with bundle_valid and HELD, with stable payload, until bundle_ready.  After the
// handshake the payload ports are scrambled (the DUT must have captured the template).  bundle_node / bundle_meta_layer / bundle_op
// are the META node id / layer_id / op of the record.  `corrupt` damages the NEXT delivered bundle (one shot, reported with
// corrupt_applied): bit0 META node id, bit1 META layer, bit2 template channel count, bit3 template H, bit4 template W (both
// copies of the descriptor), bit5/6/7 the same three fields in the command-embedded descriptor only.
// TESTBENCH ERRORS (DUT protocol violations): a request while another one is outstanding (contract: at most one outstanding), a
// node id >= 84, rl_req_layer != 0.
`timescale 1ns/1ps
module p10_nx_stub_rl #(parameter [31:0] SEED = 32'h2468ACE1) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         req_valid,
    output wire         req_ready,
    input  wire [7:0]   req_node,
    input  wire [7:0]   req_layer,
    output wire         bundle_valid,
    input  wire         bundle_ready,
    output wire [3311:0] bundle_cmd,
    output wire [334:0] bundle_desc,
    output wire [7:0]   bundle_node,
    output wire [7:0]   bundle_meta_layer,
    output wire [7:0]   bundle_op,
    output wire [839:0] bundle_frame,
    output wire         fault,
    output wire [3:0]   error_kind,
    output reg          beat_pulse,
    // knobs
    input  wire [15:0]  lat_min,
    input  wire [15:0]  lat_max,
    input  wire [15:0]  lat_first,
    input  wire         inj_fault,
    input  wire [3:0]   inj_kind,
    input  wire [7:0]   corrupt,
    input  wire [7:0]   corrupt_node,   // corrupt only the bundle of this node (0xFF: the next bundle, whichever node)
    input  wire         rnd_ready,
    input  wire         hang,
    input  wire         silent,
    // status
    output wire         idle,
    output wire [2:0]   outstanding,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output reg  [31:0]  n_req,
    output reg  [31:0]  n_bundle,
    output reg  [7:0]   last_req_node,
    output reg  [7:0]   cur_node,
    output reg          accept_pulse,
    output reg          pop_pulse,
    output reg          corrupt_applied
);
`include "nx_layout.vh"
    reg [3311:0] t_cmd [0:83];
    reg [334:0]  t_desc [0:83];
    reg [839:0]  t_frame [0:83];
    reg [META_W-1:0] t_meta [0:83];

    reg [7:0]   f_node [0:3];
    reg [1:0]   f_head;
    reg [2:0]   f_cnt;
    reg [1:0]   st;                 // 0 idle, 1 fetching, 2 presenting
    reg [15:0]  tmr;
    reg         first_q;
    reg [3311:0] o_cmd;
    reg [334:0]  o_desc;
    reg [839:0]  o_frame;
    reg [7:0]    o_node, o_layer, o_op;
    reg          fault_q;
    reg [3:0]    kind_q;
    reg [31:0]   rng;
    reg [3:0]    pcnt;

    assign req_ready = (f_cnt < 3'd4) && (!rnd_ready || rng[7]);
    assign bundle_valid = (st == 2'd2);
    assign bundle_cmd = o_cmd;
    assign bundle_desc = o_desc;
    assign bundle_frame = o_frame;
    assign bundle_node = o_node;
    assign bundle_meta_layer = o_layer;
    assign bundle_op = o_op;
    assign fault = fault_q;
    assign error_kind = kind_q;
    assign idle = (st == 2'd0) && (f_cnt == 3'd0);
    assign outstanding = f_cnt + ((st != 2'd0) ? 3'd1 : 3'd0);

    function [31:0] xs;
        input [31:0] s;
        reg [31:0] t;
        begin
            t = s;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    reg [META_W-1:0] mrow;
    reg [3311:0] w_cmd;
    reg [334:0]  w_desc;
    reg [31:0]   gw;
    reg          hs;
    integer      n_out;
    always @(posedge clk) begin
        beat_pulse <= 1'b0;
        accept_pulse <= 1'b0;
        pop_pulse <= 1'b0;
        corrupt_applied <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            f_head <= 2'd0;
            f_cnt <= 3'd0;
            st <= 2'd0;
            tmr <= 16'd0;
            first_q <= 1'b1;
            fault_q <= 1'b0;
            kind_q <= 4'd0;
            pcnt <= 4'd0;
            gw = xs(rng ^ 32'hA5A5A5A5);
            o_cmd <= {104{gw}};
            o_desc <= {11{gw}};
            o_frame <= {27{gw}};
            o_node <= gw[7:0];
            o_layer <= gw[15:8];
            o_op <= gw[23:16];
        end else begin
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                kind_q <= inj_kind;
            end
            hs = (st == 2'd2) && bundle_ready;
            // ---- accept a request
            if (req_valid && req_ready) begin
                checks = checks + 1;
                n_req = n_req + 1;
                accept_pulse <= 1'b1;
                last_req_node <= req_node;
                n_out = f_cnt + ((st != 2'd0) ? 1 : 0) - (hs ? 1 : 0);
                if (n_out >= 1) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t record request for node %0d while %0d request(s) are outstanding (contract: at most one)", $time, req_node, n_out);
                end
                if (req_node >= 8'd84) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t record request for node %0d >= 84", $time, req_node);
                end
                if (req_layer != 8'd0) begin
                    errs = errs + 1;
                    $display("TB: ERROR [%m] t=%0t rl_req_layer = %0d (contract S3.3: layer field 0)", $time, req_layer);
                end
                f_node[(f_head + f_cnt[1:0]) & 2'd3] <= req_node;
            end
            // ---- serve
            if (st == 2'd0 && f_cnt != 3'd0) begin
                cur_node <= f_node[f_head];
                f_head <= f_head + 2'd1;
                st <= 2'd1;
                tmr <= lat_min + ((lat_max > lat_min) ? (rng[27:12] % (lat_max - lat_min + 1)) : 16'd0) + (first_q ? lat_first : 16'd0);
                first_q <= 1'b0;
            end else if (st == 2'd1 && !hang) begin
                pcnt <= pcnt + 4'd1;
                if (!silent && pcnt[2:0] == 3'd7) beat_pulse <= 1'b1;
                if (tmr != 16'd0) tmr <= tmr - 16'd1;
                else begin
                    // present the bundle of cur_node
                    mrow = t_meta[(cur_node < 8'd84) ? cur_node : 8'd0];
                    w_cmd = t_cmd[(cur_node < 8'd84) ? cur_node : 8'd0];
                    w_desc = t_desc[(cur_node < 8'd84) ? cur_node : 8'd0];
                    o_frame <= t_frame[(cur_node < 8'd84) ? cur_node : 8'd0];
                    o_node <= mrow[META_NODE_LO +: META_NODE_W];
                    o_layer <= mrow[META_LAYER_LO +: META_LAYER_W];
                    o_op <= mrow[META_OP_LO +: META_OP_W];
                    if (corrupt != 8'd0 && (corrupt_node == 8'hFF || corrupt_node == cur_node)) begin
                        corrupt_applied <= 1'b1;
                        if (corrupt[0]) o_node <= mrow[META_NODE_LO +: META_NODE_W] ^ 8'h01;
                        if (corrupt[1]) o_layer <= mrow[META_LAYER_LO +: META_LAYER_W] ^ 8'h05;
                        // the descriptor is damaged in BOTH copies (command-embedded and the separate descriptor section)
                        if (corrupt[2]) begin w_cmd[2221 + 72] = ~w_cmd[2221 + 72]; w_desc[72] = ~w_desc[72]; end
                        if (corrupt[3]) begin w_cmd[2221 + 104] = ~w_cmd[2221 + 104]; w_desc[104] = ~w_desc[104]; end
                        if (corrupt[4]) begin w_cmd[2221 + 120] = ~w_cmd[2221 + 120]; w_desc[120] = ~w_desc[120]; end
                        // bits 5..7: the same damage in the command-embedded descriptor ONLY (evidence scenario obscmd)
                        if (corrupt[5]) w_cmd[2221 + 72] = ~w_cmd[2221 + 72];
                        if (corrupt[6]) w_cmd[2221 + 104] = ~w_cmd[2221 + 104];
                        if (corrupt[7]) w_cmd[2221 + 120] = ~w_cmd[2221 + 120];
                    end
                    o_cmd <= w_cmd;
                    o_desc <= w_desc;
                    st <= 2'd2;
                end
            end
            // ---- handshake: bundle consumed
            if (hs) begin
                checks = checks + 1;
                n_bundle = n_bundle + 1;
                pop_pulse <= 1'b1;
                st <= 2'd0;
                gw = xs(rng ^ {24'd0, cur_node} ^ 32'h5A5A5A5A);
                o_cmd <= {104{gw}};
                o_desc <= {11{gw}};
                o_frame <= {27{gw}};
                o_node <= gw[7:0];
                o_layer <= gw[15:8];
                o_op <= gw[23:16];
            end
            f_cnt <= f_cnt + {2'd0, (req_valid && req_ready)} - {2'd0, (st == 2'd0 && f_cnt != 3'd0)};
        end
    end

    initial begin : init_blk
        integer fd, i;
        reg [1023:0] vecdir, fn;
        errs = 0; checks = 0; n_req = 0; n_bundle = 0; last_req_node = 8'hFF; cur_node = 8'hFF;
        rng = SEED;
        for (i = 0; i < 84; i = i + 1) begin
            t_cmd[i] = 3312'd0; t_desc[i] = 335'd0; t_frame[i] = 840'd0; t_meta[i] = {META_W{1'b0}};
        end
        if ($value$plusargs("VECDIR=%s", vecdir)) begin
            $sformat(fn, "%0s/rec_cmd.hex", vecdir);
            fd = $fopen(fn, "r");
            if (fd == 0) begin errs = errs + 1; $display("TB: ERROR [%m] cannot open %0s", fn); end
            else begin $fclose(fd); $readmemh(fn, t_cmd); end
            $sformat(fn, "%0s/rec_desc.hex", vecdir);
            fd = $fopen(fn, "r");
            if (fd == 0) begin errs = errs + 1; $display("TB: ERROR [%m] cannot open %0s", fn); end
            else begin $fclose(fd); $readmemh(fn, t_desc); end
            $sformat(fn, "%0s/rec_frame.hex", vecdir);
            fd = $fopen(fn, "r");
            if (fd == 0) begin errs = errs + 1; $display("TB: ERROR [%m] cannot open %0s", fn); end
            else begin $fclose(fd); $readmemh(fn, t_frame); end
            $sformat(fn, "%0s/rec_meta.hex", vecdir);
            fd = $fopen(fn, "r");
            if (fd == 0) begin errs = errs + 1; $display("TB: ERROR [%m] cannot open %0s", fn); end
            else begin $fclose(fd); $readmemh(fn, t_meta); end
        end else begin
            errs = errs + 1;
            $display("TB: ERROR [%m] +VECDIR=<vector directory> missing");
        end
    end
endmodule
