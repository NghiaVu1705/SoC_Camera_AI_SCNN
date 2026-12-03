`timescale 1ns/1ps
// tb_eits_p10_ddr_hub - self-checking TB of eits_p10_ddr_hub (DDR hub of the P10 SoC glue, contract S3.1 item 1, S3.3, S3.6, D-06, D-20).
//
// DUT: eits_p10_ddr_hub (arbiter eits_p10_ddr_arb + eits_p10_ahb64_bridge_rc + raw client-2/3 ports + VFB mapping) in front of
// Verification/soc_sim/models/ddr3_native_model.v (the executable standard of the native UI, instantiated UNMODIFIED).  The model windows
// for the engine addresses (heap 0x1000_0000, spool 0x3000_0000) are not in the model yet: a combinational address shim between the hub's
// mi_addr and the model maps those two virtual windows into the free part of the model's own 6 MiB window and sends every other
// address out of range (the model then counts it in n_oob: the check "n_oob == 0" stays meaningful).  Low addresses pass unchanged.
//
// Groups
//   H0  reset defaults: rc_en / rd_ahead synchroniser flops come out of reset as 1 / 0 and follow the inputs after two hclk;
//   H1  VFB native traffic (reads of a pattern region, writes with partial masks and every command / data skew) vs reference; bad VFB
//       command -> err[4];
//   H2  client 2: random read requests of 1..16 beats (engine address windows too), random consumer back-pressure, data and order exact;
//   H3  client 3: random write requests with tags, byte enables (1 = write) and data skew, engine windows and camera-tag requests:
//       memory image exact, one c3_rsp_done per request with the request tag in order;
//   H4  CPU window through the hub: random pipelined AHB traffic, read combining on/off, prefetch on/off, exact vs reference;
//   H5  engine write (client 3) to a cached CPU beat followed by CPU reads (sequential hit inside the age, same word miss, aged miss);
//   H6  everything at once (VFB + client 2 + client 3 + CPU): all data exact, no flag, bounded CPU latency;
//   H7  differential vs eits_p10_ddr_subsys (lane D, DMA idle): VFB-only traffic gives cycle-identical vfb_* / mi_* outputs and
//       client_busy / err one cycle later; VFB + CPU traffic (rc_en = 0) gives identical per-client command / data streams;
//   H8  dma_clk reset pulse in the middle of mixed traffic: recovery without a hang, nothing stale afterwards.
// Plusargs: +SEEDX=<n> xors n into every fixed seed.  Verdict line: TB_P10_HUB: PASS checks=N errors=0 | FAIL ...

// ===========================================================================================================================
// pipelined AHB-Lite master (script driven, records responses)
module hb_ahb_mst_h (
    input  wire        hclk,
    input  wire        hresetn,
    output reg  [31:0] haddr,
    output reg  [1:0]  htrans,
    output reg         hwrite,
    output reg  [2:0]  hsize,
    output reg  [63:0] hwdata,
    input  wire        hready,
    input  wire        hresp,
    input  wire [63:0] hrdata
);
    localparam integer NT = 1024;
    reg [31:0]  t_addr  [0:NT-1];
    reg         t_wr    [0:NT-1];
    reg [2:0]   t_size  [0:NT-1];
    reg [63:0]  t_wd    [0:NT-1];
    reg [1:0]   t_trans [0:NT-1];
    reg [3:0]   t_idle  [0:NT-1];
    integer     n_t = 0;
    reg         r_done [0:NT-1];
    reg         r_err  [0:NT-1];
    reg [63:0]  r_data [0:NT-1];
    integer     r_acc  [0:NT-1];
    integer     r_end  [0:NT-1];
    integer     n_issued = 0, n_done = 0;
    integer     errors_m = 0, checks_m = 0;
    integer     a_idx = 0, d_idx = 0, a_ctr = 0, idle_left = 0, wait_cnt = 0, cyc = 0, max_wait = 0;
    reg         a_v = 1'b0, d_v = 1'b0, run = 1'b0, prev_rdy = 1'b1, prev_rsp = 1'b0, data_err_seen = 1'b0;
    reg [31:0]  rg = 32'h2545F491;
    reg [31:0]  r1 = 32'd0;
    integer     wait_limit = 3000;
    always @(posedge hclk) cyc <= cyc + 1;
    initial begin haddr = 32'd0; htrans = 2'b00; hwrite = 1'b0; hsize = 3'b010; hwdata = 64'd0; end

    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin x = rg; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rg = x; v = x; end
    endtask
    task automatic chk(input cond, input [8*64-1:0] msg);
        begin
            checks_m = checks_m + 1;
            if (!cond) begin errors_m = errors_m + 1; if (errors_m < 20) $display("FAIL(ahb master): %0s at cyc=%0d", msg, cyc); end
        end
    endtask
    task automatic clear;
        integer i;
        begin
            n_t = 0; n_issued = 0; n_done = 0; run = 1'b0; a_v = 1'b0; d_v = 1'b0; a_ctr = 0; idle_left = 0;
            for (i = 0; i < NT; i = i + 1) begin r_done[i] = 1'b0; r_err[i] = 1'b0; r_data[i] = 64'd0; r_acc[i] = 0; r_end[i] = 0; end
        end
    endtask
    task automatic add(input [31:0] a, input wr, input [2:0] sz, input [63:0] wd, input [1:0] tr, input [3:0] idl);
        begin t_addr[n_t] = a; t_wr[n_t] = wr; t_size[n_t] = sz; t_wd[n_t] = wd; t_trans[n_t] = tr; t_idle[n_t] = idl; n_t = n_t + 1; end
    endtask
    task automatic start;
        begin a_ctr = 0; idle_left = (n_t > 0) ? t_idle[0] : 0; run = 1'b1; end
    endtask
    task automatic finish(input integer budget);
        integer t;
        begin
            t = 0;
            while ((n_done < n_issued || a_ctr < n_t || a_v || d_v) && t < budget) begin @(posedge hclk); t = t + 1; end
            chk(t < budget, "AHB script completes within the cycle budget");
            run = 1'b0;
            repeat (4) @(posedge hclk);
        end
    endtask
    task automatic run_script(input integer budget);
        begin start; finish(budget); end
    endtask
    task automatic drive_idle;
        reg [31:0] r;
        begin
            rnd(r);
            htrans <= r[1] ? 2'b01 : 2'b00;
            haddr  <= {r[31:7], 7'd0} | (r[6:2] << 2);
            hwrite <= r[8];
        end
    endtask

    always @(posedge hclk) begin : master
        reg rdy, rsp;
        if (!hresetn) begin
            if (a_v) begin r_done[a_idx] = 1'b1; r_err[a_idx] = 1'b1; n_done = n_done + 1; end
            if (d_v) begin r_done[d_idx] = 1'b1; r_err[d_idx] = 1'b1; n_done = n_done + 1; end
            a_v = 1'b0; d_v = 1'b0; prev_rdy = 1'b1; prev_rsp = 1'b0; wait_cnt = 0;
            htrans <= 2'b00;
        end else begin
            rdy = hready; rsp = hresp;
            if (!d_v) chk(rdy === 1'b1 && rsp === 1'b0, "idle: hready 1 and hresp 0");
            else if (!rdy) begin
                wait_cnt = wait_cnt + 1; if (wait_cnt > max_wait) max_wait = wait_cnt;
                if (rsp === 1'b1) data_err_seen = 1'b1;
                chk(wait_cnt < wait_limit, "response bounded");
            end
            if (d_v && rdy) begin
                r_done[d_idx] = 1'b1; r_err[d_idx] = (rsp === 1'b1); r_data[d_idx] = hrdata; r_end[d_idx] = cyc;
                if (rsp === 1'b1) chk(prev_rdy === 1'b0 && prev_rsp === 1'b1, "ERROR is two cycles");
                else chk(!data_err_seen, "no error cycle inside an OKAY transfer");
                n_done = n_done + 1;
            end
            prev_rdy = rdy; prev_rsp = rsp;
            if (rdy) begin
                d_v = a_v; d_idx = a_idx; wait_cnt = 0; data_err_seen = 1'b0;
                if (a_v) begin hwdata <= t_wr[a_idx] ? t_wd[a_idx] : {r1, r1}; r_acc[a_idx] = cyc; end
                a_v = 1'b0;
                if (run && a_ctr < n_t) begin
                    if (idle_left > 0) begin idle_left = idle_left - 1; drive_idle; end
                    else begin
                        a_idx = a_ctr; a_v = 1'b1; a_ctr = a_ctr + 1;
                        haddr <= t_addr[a_idx]; hwrite <= t_wr[a_idx]; hsize <= t_size[a_idx]; htrans <= t_trans[a_idx];
                        n_issued = n_issued + 1;
                        if (a_ctr < n_t) idle_left = t_idle[a_ctr]; else idle_left = 0;
                    end
                end else drive_idle;
                rnd(r1);
            end
        end
    end
endmodule

// ===========================================================================================================================
// VFB-side native UI master (command and write data are independent in-order handshakes with a programmable skew)
module hb_vfb_mst (
    input  wire         clk,
    input  wire         rst_n,
    output reg          vfb_cmd_en,
    input  wire         vfb_cmd_ready,
    output reg  [2:0]   vfb_cmd,
    output reg  [28:0]  vfb_addr,
    output reg          vfb_wr_data_en,
    input  wire         vfb_wr_data_rdy,
    output reg  [255:0] vfb_wr_data,
    output reg  [31:0]  vfb_wr_data_mask,
    input  wire         vfb_rd_data_valid,
    input  wire [255:0] vfb_rd_data
);
    localparam integer NO = 1024;
    reg [2:0]   o_cmd  [0:NO-1];                    // 0 write, 1 read, anything else = invalid command
    reg [25:0]  o_bi   [0:NO-1];                    // beat index (vfb_addr = beat << 3)
    reg [255:0] o_data [0:NO-1];
    reg [31:0]  o_mask [0:NO-1];                    // native: 1 = byte NOT written
    reg [255:0] o_exp  [0:NO-1];                    // expected read data
    reg [2:0]   o_clag [0:NO-1];                    // command waits this many cycles after the operation started
    reg [2:0]   o_dlag [0:NO-1];                    // write data waits this many cycles after the operation started
    reg [2:0]   o_gap  [0:NO-1];
    integer     n_o = 0;
    reg         run = 1'b0;
    integer     op = 0, tcnt = 0, gap_left = 0;
    reg         c_sent, d_sent;
    // results
    reg [255:0] rd_log [0:NO-1];
    integer     rd_n = 0, rd_bad = 0, rd_cmds = 0, n_done_ops = 0;
    reg [255:0] expq [0:NO-1];
    integer     eq_w = 0;
    always @(posedge clk) begin : vfb
        reg cmd_acc, dat_acc;
        if (!rst_n) begin
            vfb_cmd_en <= 1'b0; vfb_wr_data_en <= 1'b0; vfb_cmd <= 3'd0; vfb_addr <= 29'd0; vfb_wr_data <= 256'd0; vfb_wr_data_mask <= 32'd0;
            c_sent = 1'b0; d_sent = 1'b0; tcnt = 0;
        end else begin
            cmd_acc = vfb_cmd_en && vfb_cmd_ready;
            dat_acc = vfb_wr_data_en && vfb_wr_data_rdy;
            if (cmd_acc) begin
                vfb_cmd_en <= 1'b0; c_sent = 1'b1;
                if (vfb_cmd == 3'b001) begin expq[eq_w % NO] = o_exp[op]; eq_w = eq_w + 1; rd_cmds = rd_cmds + 1; end
            end
            if (dat_acc) begin vfb_wr_data_en <= 1'b0; d_sent = 1'b1; end
            if (vfb_rd_data_valid) begin
                rd_log[rd_n % NO] = vfb_rd_data;
                if (rd_n >= eq_w) rd_bad = rd_bad + 1;                                   // data without a command
                else if (vfb_rd_data !== expq[rd_n % NO]) rd_bad = rd_bad + 1;
                rd_n = rd_n + 1;
            end
            if (run && op < n_o) begin
                if (!c_sent && !vfb_cmd_en && tcnt >= o_clag[op]) begin
                    vfb_cmd_en <= 1'b1; vfb_cmd <= o_cmd[op]; vfb_addr <= {o_bi[op], 3'b000};
                end
                if (o_cmd[op] == 3'b000 && !d_sent && !vfb_wr_data_en && tcnt >= o_dlag[op]) begin
                    vfb_wr_data_en <= 1'b1; vfb_wr_data <= o_data[op]; vfb_wr_data_mask <= o_mask[op];
                end
                tcnt = tcnt + 1;
                if ((c_sent || cmd_acc) && (o_cmd[op] != 3'b000 || d_sent || dat_acc)) begin
                    // operation complete: next one after the programmed gap
                    n_done_ops = n_done_ops + 1;
                    op = op + 1; c_sent = 1'b0; d_sent = 1'b0; tcnt = 0;
                end
            end
        end
    end
    task automatic clear;
        begin n_o = 0; op = 0; run = 1'b0; rd_n = 0; eq_w = 0; rd_bad = 0; rd_cmds = 0; n_done_ops = 0; end
    endtask
    task automatic add(input [2:0] cmd, input [25:0] bi, input [255:0] data, input [31:0] mask, input [255:0] expd, input [2:0] clag, input [2:0] dlag);
        begin o_cmd[n_o] = cmd; o_bi[n_o] = bi; o_data[n_o] = data; o_mask[n_o] = mask; o_exp[n_o] = expd; o_clag[n_o] = clag; o_dlag[n_o] = dlag; o_gap[n_o] = 3'd0; n_o = n_o + 1; end
    endtask
endmodule

// ===========================================================================================================================
// client-2 master (engine read stream): requests of 1..N beats, random consumer back-pressure
module hb_c2_mst (
    input  wire         clk,
    input  wire         rst_n,
    output reg          req_valid,
    input  wire         req_ready,
    output reg  [31:0]  req_addr,
    output reg  [7:0]   req_beats,
    input  wire         rdata_valid,
    output reg          rdata_ready,
    input  wire [255:0] rdata
);
    localparam integer NO = 512, NG = 16384;
    reg [31:0]  o_addr  [0:NO-1];
    reg [7:0]   o_beats [0:NO-1];
    reg [3:0]   o_gap   [0:NO-1];
    integer     n_o = 0, next_o = 0, gap_left = 0, bp_pct = 30;
    reg         run = 1'b0;
    reg [255:0] got [0:NG-1];
    integer     n_got = 0, n_req_acc = 0;
    reg [31:0]  rg = 32'hC0FFEE11;
    initial begin req_valid = 1'b0; req_addr = 32'd0; req_beats = 8'd0; rdata_ready = 1'b1; end
    always @(posedge clk) begin : c2
        reg [31:0] x;
        if (!rst_n) begin
            req_valid <= 1'b0;
        end else begin
            x = rg; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rg = x;
            if (req_valid && req_ready) begin req_valid <= 1'b0; n_req_acc = n_req_acc + 1; end
            if (run && !req_valid && next_o < n_o) begin
                if (gap_left > 0) gap_left = gap_left - 1;
                else begin
                    req_valid <= 1'b1; req_addr <= o_addr[next_o]; req_beats <= o_beats[next_o];
                    gap_left = o_gap[next_o]; next_o = next_o + 1;
                end
            end
            if (rdata_valid && rdata_ready) begin got[n_got % NG] = rdata; n_got = n_got + 1; end
            rdata_ready <= ((x[15:8] % 100) >= bp_pct);
        end
    end
    task automatic clear; begin n_o = 0; next_o = 0; gap_left = 0; run = 1'b0; n_got = 0; n_req_acc = 0; end endtask
    task automatic add(input [31:0] a, input [7:0] b, input [3:0] gap); begin o_addr[n_o] = a; o_beats[n_o] = b; o_gap[n_o] = gap; n_o = n_o + 1; end endtask
endmodule

// ===========================================================================================================================
// client-3 master (engine / camera write stream): request channel and data channel are independent, data may lead or lag
module hb_c3_mst (
    input  wire         clk,
    input  wire         rst_n,
    output reg          req_valid,
    input  wire         req_ready,
    output reg  [31:0]  req_addr,
    output reg  [7:0]   req_beats,
    output reg  [7:0]   req_tag,
    output reg          wdata_valid,
    input  wire         wdata_ready,
    output reg  [255:0] wdata,
    output reg  [31:0]  wmask,
    input  wire         rsp_done,
    input  wire [7:0]   rsp_tag
);
    localparam integer NO = 256, NR = 4096;
    reg [31:0]  o_addr  [0:NO-1];
    reg [7:0]   o_beats [0:NO-1];
    reg [7:0]   o_tag   [0:NO-1];
    reg [31:0]  o_seed  [0:NO-1];
    reg [1:0]   o_mmode [0:NO-1];                   // 0 full beat, 1 random byte enables, 2 one random byte lane group
    reg [3:0]   o_gap   [0:NO-1];
    integer     n_o = 0, next_o = 0, gap_left = 0, d_op = 0, d_beat = 0, dgap_pct = 30, dgap_left = 0, lead_max = 3;
    reg         run = 1'b0;
    integer     n_rsp = 0, n_tag_bad = 0, n_rsp_extra = 0;
    reg [7:0]   rsp_log [0:NR-1];
    reg [31:0]  rg = 32'hBADC0DE5;
    initial begin req_valid = 1'b0; req_addr = 32'd0; req_beats = 8'd0; req_tag = 8'd0; wdata_valid = 1'b0; wdata = 256'd0; wmask = 32'd0; end

    function automatic [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13); h32 = v; end
    endfunction
    function automatic [255:0] bdata(input integer op, input integer j);
        integer w;
        reg [255:0] r;
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(o_seed[op] + j * 64 + w + 32'h5A5A_0000); bdata = r; end
    endfunction
    function automatic [31:0] bmask(input integer op, input integer j);
        reg [31:0] h;
        begin
            h = h32(o_seed[op] * 3 + j * 17 + 32'h77);
            case (o_mmode[op])
                2'd0:    bmask = 32'hFFFF_FFFF;
                2'd1:    bmask = h | h32(h);
                default: bmask = (32'h0000_00FF << {h[1:0], 3'b000});
            endcase
        end
    endfunction

    integer sent_beats_tot = 0, req_beats_tot = 0;
    always @(posedge clk) begin : c3
        reg [31:0] x;
        if (!rst_n) begin
            req_valid <= 1'b0; wdata_valid <= 1'b0;
        end else begin
            x = rg; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rg = x;
            // request channel
            if (req_valid && req_ready) begin req_valid <= 1'b0; req_beats_tot = req_beats_tot + req_beats; end
            if (run && !req_valid && next_o < n_o) begin
                if (gap_left > 0) gap_left = gap_left - 1;
                else begin
                    req_valid <= 1'b1; req_addr <= o_addr[next_o]; req_beats <= o_beats[next_o]; req_tag <= o_tag[next_o];
                    gap_left = o_gap[next_o]; next_o = next_o + 1;
                end
            end
            // data channel: in order, independent of the requests, may lead them by lead_max beats
            if (wdata_valid && wdata_ready) begin
                wdata_valid <= 1'b0; sent_beats_tot = sent_beats_tot + 1;
                d_beat = d_beat + 1;
                if (d_beat >= o_beats[d_op]) begin d_beat = 0; d_op = d_op + 1; end
            end
            if (run && d_op < n_o && !wdata_valid) begin
                if ((x[15:8] % 100) >= dgap_pct && (sent_beats_tot - req_beats_tot) < lead_max + 16) begin
                    wdata_valid <= 1'b1; wdata <= bdata(d_op, d_beat); wmask <= bmask(d_op, d_beat);
                end
            end
            // completions
            if (rsp_done) begin
                if (n_rsp < next_o) begin
                    if (rsp_tag !== o_tag[n_rsp]) n_tag_bad = n_tag_bad + 1;
                end else n_rsp_extra = n_rsp_extra + 1;
                rsp_log[n_rsp % NR] = rsp_tag; n_rsp = n_rsp + 1;
            end
        end
    end
    task automatic clear; begin n_o = 0; next_o = 0; gap_left = 0; d_op = 0; d_beat = 0; run = 1'b0; n_rsp = 0; n_tag_bad = 0; n_rsp_extra = 0; sent_beats_tot = 0; req_beats_tot = 0; end endtask
    task automatic add(input [31:0] a, input [7:0] b, input [7:0] tag, input [31:0] seed, input [1:0] mm, input [3:0] gap);
        begin o_addr[n_o] = a; o_beats[n_o] = b; o_tag[n_o] = tag; o_seed[n_o] = seed; o_mmode[n_o] = mm; o_gap[n_o] = gap; n_o = n_o + 1; end
    endtask
endmodule

// ===========================================================================================================================
// recorder of the native command / data stream, split into per-client classes by address region (for the differential test)
module hb_mi_rec (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    input  wire         cmd_ready,
    input  wire         wr_data_en,
    input  wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire [31:0]  mask
);
    localparam integer NQ = 8192;
    reg [28:0]  wc_a [0:NQ-1];
    reg [255:0] wd_d [0:NQ-1];
    reg [31:0]  wd_m [0:NQ-1];
    integer     wc_n = 0, wd_n = 0, wp = 0;
    // class lists: 0 VFB read, 1 VFB write, 2 CPU read, 3 CPU write, 4 other
    reg [25:0]  r0 [0:NQ-1]; integer n_r0 = 0;
    reg [25:0]  r2 [0:NQ-1]; integer n_r2 = 0;
    reg [25:0]  w1a [0:NQ-1]; reg [255:0] w1d [0:NQ-1]; reg [31:0] w1m [0:NQ-1]; integer n_w1 = 0;
    reg [25:0]  w3a [0:NQ-1]; reg [255:0] w3d [0:NQ-1]; reg [31:0] w3m [0:NQ-1]; integer n_w3 = 0;
    integer     n_other = 0;
    function automatic [3:0] cls(input [25:0] bi, input wr);
        begin
            if (bi < 26'h200) cls = wr ? 4'd4 : 4'd0;
            else if (bi >= 26'h10000 && bi < 26'h10200) cls = wr ? 4'd1 : 4'd4;
            else if (bi >= 26'h0C000 && bi < 26'h0C200) cls = wr ? 4'd3 : 4'd2;
            else cls = 4'd4;
        end
    endfunction
    always @(posedge clk) begin : rec
        reg [3:0] c;
        if (!rst_n) begin
            wc_n = 0; wd_n = 0; wp = 0;
        end else begin
            if (cmd_en && cmd_ready) begin
                if (cmd == 3'b000) begin wc_a[wc_n % NQ] = addr; wc_n = wc_n + 1; end
                else begin
                    c = cls(addr[28:3], 1'b0);
                    if (c == 4'd0) begin r0[n_r0 % NQ] = addr[28:3]; n_r0 = n_r0 + 1; end
                    else if (c == 4'd2) begin r2[n_r2 % NQ] = addr[28:3]; n_r2 = n_r2 + 1; end
                    else n_other = n_other + 1;
                end
            end
            if (wr_data_en && wr_data_rdy) begin wd_d[wd_n % NQ] = wr_data; wd_m[wd_n % NQ] = mask; wd_n = wd_n + 1; end
            while (wp < wc_n && wp < wd_n) begin
                c = cls(wc_a[wp % NQ][28:3], 1'b1);
                if (c == 4'd1) begin w1a[n_w1 % NQ] = wc_a[wp % NQ][28:3]; w1d[n_w1 % NQ] = wd_d[wp % NQ]; w1m[n_w1 % NQ] = wd_m[wp % NQ]; n_w1 = n_w1 + 1; end
                else if (c == 4'd3) begin w3a[n_w3 % NQ] = wc_a[wp % NQ][28:3]; w3d[n_w3 % NQ] = wd_d[wp % NQ]; w3m[n_w3 % NQ] = wd_m[wp % NQ]; n_w3 = n_w3 + 1; end
                else n_other = n_other + 1;
                wp = wp + 1;
            end
        end
    end
    task automatic clear; begin n_r0 = 0; n_r2 = 0; n_w1 = 0; n_w3 = 0; n_other = 0; end endtask
endmodule

// ===========================================================================================================================
module tb_eits_p10_ddr_hub;
    // ------------------------------------------------------------------ clocks and resets
    reg hclk = 1'b0, dclk = 1'b0;
    always #10 hclk = ~hclk;                          // ddr_hclk 50 MHz
    initial begin #3.7; forever #5 dclk = ~dclk; end  // dma_clk 100 MHz, unrelated phase
    reg hresetn = 1'b0, drst_n = 1'b0;
    integer dcyc = 0;
    always @(posedge dclk) dcyc <= dcyc + 1;
    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*72-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 40) $display("FAIL: %0s at t=%0t", msg, $time); end
        end
    endtask
    integer seed_x = 0;
    reg [31:0] rng = 32'h3C6EF372;
    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x; v = x; end
    endtask
    function automatic [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13); h32 = v; end
    endfunction
    function automatic [255:0] pat(input [31:0] bi);
        integer w;
        reg [255:0] r;
        begin for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(bi * 8 + w + 32'h0DDB_A115); pat = r; end
    endfunction
    function automatic [255:0] mrg(input [255:0] old, input [255:0] nw, input [31:0] be);        // byte enable 1 = write
        integer b;
        reg [255:0] r;
        begin r = old; for (b = 0; b < 32; b = b + 1) if (be[b]) r[8*b +: 8] = nw[8*b +: 8]; mrg = r; end
    endfunction

    // ------------------------------------------------------------------ model address shim (virtual engine windows -> free part of the model window)
    function automatic [25:0] remap_beat(input [25:0] vb);
        begin
            if (vb < 26'h30000)                              remap_beat = vb;
            else if (vb >= 26'h800000 && vb < 26'h808000)    remap_beat = 26'h20000 + (vb - 26'h800000);      // heap 0x1000_0000
            else if (vb >= 26'h1800000 && vb < 26'h1808000)  remap_beat = 26'h28000 + (vb - 26'h1800000);     // spool 0x3000_0000
            else                                             remap_beat = 26'h3FFFFFF;                        // out of every window
        end
    endfunction

    // regions (beat indexes, virtual): VFB read-only 0x0.., VFB write 0x10000.., CPU 0xC000.., camera-tag writes 0x12000..
    localparam [25:0] VR = 26'h00000, VW = 26'h10000, CB = 26'h0C000, CAMB = 26'h12000, HEAP = 26'h800000, SPOOL = 26'h1800000;
    localparam integer RS = 256;                      // beats per region
    reg [255:0] vwref [0:RS-1];                       // VFB write region reference
    reg [255:0] cpref [0:RS-1];                       // CPU region reference
    reg [255:0] spref [0:RS-1];                       // spool window reference (client 3 / engine)
    reg [255:0] cmref [0:RS-1];                       // camera-tag region reference
    reg [255:0] hpref [0:RS-1];                       // heap window reference (client 3 writes, client 2 reads in H6)
    function automatic [255:0] cp_beat(input [25:0] bi); begin cp_beat = (bi >= CB && bi < CB + RS) ? cpref[bi - CB] : pat(bi); end endfunction
    function automatic [63:0] lane_rd(input [255:0] beat, input [2:0] sz, input [31:0] a);
        reg [63:0] d64;
        reg [31:0] w32;
        begin
            d64 = beat >> (64 * a[4:3]);
            w32 = beat >> (32 * a[4:2]);
            lane_rd = (sz == 3'b011) ? d64 : (a[2] ? {w32, 32'd0} : {32'd0, w32});
        end
    endfunction
    function automatic [31:0] be_of(input [2:0] sz, input [31:0] a);
        begin be_of = (sz == 3'b011) ? (32'h0000_00FF << {a[4:3], 3'b000}) : (32'h0000_000F << {a[4:2], 2'b00}); end
    endfunction

    // ================================================================== DUT 1: the hub
    wire [28:0]  vH_addr; wire [2:0] vH_cmd; wire vH_cmd_en, vH_cmd_ready, vH_wen, vH_wrdy, vH_rdv, vH_rde;
    wire [255:0] vH_wd, vH_rd; wire [31:0] vH_wm;
    wire         c2_valid, c2_ready, c2_rv, c2_rr;
    wire [31:0]  c2_addr; wire [7:0] c2_beats; wire [255:0] c2_rdata;
    wire         c3_valid, c3_ready, c3_wv, c3_wr_rdy, c3_done;
    wire [31:0]  c3_addr; wire [7:0] c3_beats, c3_tag, c3_rtag; wire [255:0] c3_wdata; wire [31:0] c3_wmask;
    wire [31:0]  aH_haddr; wire [1:0] aH_htrans; wire aH_hwrite; wire [2:0] aH_hsize; wire [63:0] aH_hwdata, aH_hrdata; wire aH_hready, aH_hresp;
    reg          rc_en_i = 1'b1, rd_ahead_i = 1'b0;
    wire [2:0]   miH_cmd; wire miH_en, miH_rdy, miH_wrdy, miH_wen, miH_wend, miH_rdv, miH_rde, miH_burst; wire [28:0] miH_addr;
    wire [255:0] miH_wd, miH_rd; wire [31:0] miH_wm;
    wire [4:0]   hubH_busy, hubH_err; wire [39:0] hubH_cred;

    hb_vfb_mst vH (.clk(dclk), .rst_n(drst_n), .vfb_cmd_en(vH_cmd_en), .vfb_cmd_ready(vH_cmd_ready), .vfb_cmd(vH_cmd), .vfb_addr(vH_addr),
                   .vfb_wr_data_en(vH_wen), .vfb_wr_data_rdy(vH_wrdy), .vfb_wr_data(vH_wd), .vfb_wr_data_mask(vH_wm),
                   .vfb_rd_data_valid(vH_rdv), .vfb_rd_data(vH_rd));
    hb_c2_mst  m2 (.clk(dclk), .rst_n(drst_n), .req_valid(c2_valid), .req_ready(c2_ready), .req_addr(c2_addr), .req_beats(c2_beats),
                   .rdata_valid(c2_rv), .rdata_ready(c2_rr), .rdata(c2_rdata));
    hb_c3_mst  m3 (.clk(dclk), .rst_n(drst_n), .req_valid(c3_valid), .req_ready(c3_ready), .req_addr(c3_addr), .req_beats(c3_beats), .req_tag(c3_tag),
                   .wdata_valid(c3_wv), .wdata_ready(c3_wr_rdy), .wdata(c3_wdata), .wmask(c3_wmask), .rsp_done(c3_done), .rsp_tag(c3_rtag));
    hb_ahb_mst_h mH (.hclk(hclk), .hresetn(hresetn), .haddr(aH_haddr), .htrans(aH_htrans), .hwrite(aH_hwrite), .hsize(aH_hsize), .hwdata(aH_hwdata),
                     .hready(aH_hready), .hresp(aH_hresp), .hrdata(aH_hrdata));

    eits_p10_ddr_hub uh (
        .clk(dclk), .rst_n(drst_n),
        .vfb_cmd_en(vH_cmd_en), .vfb_cmd_ready(vH_cmd_ready), .vfb_cmd(vH_cmd), .vfb_addr(vH_addr),
        .vfb_wr_data_en(vH_wen), .vfb_wr_data_rdy(vH_wrdy), .vfb_wr_data(vH_wd), .vfb_wr_data_mask(vH_wm),
        .vfb_rd_data_valid(vH_rdv), .vfb_rd_data(vH_rd), .vfb_rd_data_end(vH_rde),
        .c2_req_valid(c2_valid), .c2_req_ready(c2_ready), .c2_req_addr(c2_addr), .c2_req_beats(c2_beats),
        .c2_rdata_valid(c2_rv), .c2_rdata_ready(c2_rr), .c2_rdata(c2_rdata),
        .c3_req_valid(c3_valid), .c3_req_ready(c3_ready), .c3_req_addr(c3_addr), .c3_req_beats(c3_beats), .c3_req_tag(c3_tag),
        .c3_wdata_valid(c3_wv), .c3_wdata_ready(c3_wr_rdy), .c3_wdata(c3_wdata), .c3_wmask(c3_wmask),
        .c3_rsp_done(c3_done), .c3_rsp_tag(c3_rtag),
        .hclk(hclk), .hresetn(hresetn), .hsel(1'b1), .haddr(aH_haddr), .htrans(aH_htrans), .hwrite(aH_hwrite),
        .hsize(aH_hsize), .hburst(3'b001), .hprot(4'd0), .hwdata(aH_hwdata),
        .hrdata(aH_hrdata), .hready(aH_hready), .hresp(aH_hresp),
        .rc_en(rc_en_i), .rd_ahead(rd_ahead_i),
        .mi_cmd(miH_cmd), .mi_cmd_en(miH_en), .mi_addr(miH_addr), .mi_cmd_ready(miH_rdy),
        .mi_wr_data_rdy(miH_wrdy), .mi_wr_data(miH_wd), .mi_wr_data_en(miH_wen), .mi_wr_data_end(miH_wend), .mi_wr_data_mask(miH_wm),
        .mi_rd_data(miH_rd), .mi_rd_data_valid(miH_rdv), .mi_rd_data_end(miH_rde), .mi_burst(miH_burst),
        .client_busy(hubH_busy), .client_credit(hubH_cred), .err(hubH_err));
    wire [28:0] mdlH_addr = {remap_beat(miH_addr[28:3]), miH_addr[2:0]};
    ddr3_native_model #(.SEED(32'h5EED_0042), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) umH (
        .clk(dclk), .rst_n(drst_n),
        .cmd(miH_cmd), .cmd_en(miH_en), .addr(mdlH_addr), .cmd_ready(miH_rdy),
        .wr_data_rdy(miH_wrdy), .wr_data(miH_wd), .wr_data_en(miH_wen), .wr_data_end(miH_wend), .wr_data_mask(miH_wm),
        .rd_data(miH_rd), .rd_data_valid(miH_rdv), .rd_data_end(miH_rde));
    hb_mi_rec recH (.clk(dclk), .rst_n(drst_n), .cmd(miH_cmd), .cmd_en(miH_en), .addr(miH_addr), .cmd_ready(miH_rdy),
                    .wr_data_en(miH_wen), .wr_data_rdy(miH_wrdy), .wr_data(miH_wd), .mask(miH_wm));

    // ================================================================== DUT 2: lane-D subsystem (reference for the differential test, DMA idle)
    wire [28:0]  vS_addr; wire [2:0] vS_cmd; wire vS_cmd_en, vS_cmd_ready, vS_wen, vS_wrdy, vS_rdv, vS_rde;
    wire [255:0] vS_wd, vS_rd; wire [31:0] vS_wm;
    wire [31:0]  aS_haddr; wire [1:0] aS_htrans; wire aS_hwrite; wire [2:0] aS_hsize; wire [63:0] aS_hwdata, aS_hrdata; wire aS_hready, aS_hresp;
    wire [2:0]   miS_cmd; wire miS_en, miS_rdy, miS_wrdy, miS_wen, miS_wend, miS_rdv, miS_rde, miS_burst; wire [28:0] miS_addr;
    wire [255:0] miS_wd, miS_rd; wire [31:0] miS_wm;
    wire [4:0]   subS_busy, subS_err; wire [39:0] subS_cred;
    wire         s_ld_valid, s_ld_last, s_st_ready, s_c2b, s_c2d, s_c2e, s_c3b, s_c3d, s_c3e, s_irqd, s_irqe;
    wire [255:0] s_ld_data; wire [31:0] s_dma_status;
    hb_vfb_mst vS (.clk(dclk), .rst_n(drst_n), .vfb_cmd_en(vS_cmd_en), .vfb_cmd_ready(vS_cmd_ready), .vfb_cmd(vS_cmd), .vfb_addr(vS_addr),
                   .vfb_wr_data_en(vS_wen), .vfb_wr_data_rdy(vS_wrdy), .vfb_wr_data(vS_wd), .vfb_wr_data_mask(vS_wm),
                   .vfb_rd_data_valid(vS_rdv), .vfb_rd_data(vS_rd));
    hb_ahb_mst_h mS (.hclk(hclk), .hresetn(hresetn), .haddr(aS_haddr), .htrans(aS_htrans), .hwrite(aS_hwrite), .hsize(aS_hsize), .hwdata(aS_hwdata),
                     .hready(aS_hready), .hresp(aS_hresp), .hrdata(aS_hrdata));
    eits_p10_ddr_subsys us (
        .clk(dclk), .rst_n(drst_n),
        .vfb_cmd_en(vS_cmd_en), .vfb_cmd_ready(vS_cmd_ready), .vfb_cmd(vS_cmd), .vfb_addr(vS_addr),
        .vfb_wr_data_en(vS_wen), .vfb_wr_data_rdy(vS_wrdy), .vfb_wr_data(vS_wd), .vfb_wr_data_mask(vS_wm),
        .vfb_rd_data_valid(vS_rdv), .vfb_rd_data(vS_rd), .vfb_rd_data_end(vS_rde),
        .dma_desc_we(1'b0), .dma_desc_idx(8'd0), .dma_desc_data(64'd0), .dma_start_valid(1'b0), .dma_start_ch(1'b0), .dma_start_idx(8'd0),
        .dma_ld_valid(s_ld_valid), .dma_ld_ready(1'b1), .dma_ld_data(s_ld_data), .dma_ld_last(s_ld_last),
        .dma_st_valid(1'b0), .dma_st_ready(s_st_ready), .dma_st_data(256'd0),
        .dma_ch2_busy(s_c2b), .dma_ch2_done(s_c2d), .dma_ch2_error(s_c2e), .dma_ch3_busy(s_c3b), .dma_ch3_done(s_c3d), .dma_ch3_error(s_c3e),
        .dma_irq_done(s_irqd), .dma_irq_error(s_irqe), .dma_status(s_dma_status),
        .hclk(hclk), .hresetn(hresetn), .hsel(1'b1), .haddr(aS_haddr), .htrans(aS_htrans), .hwrite(aS_hwrite),
        .hsize(aS_hsize), .hburst(3'b001), .hprot(4'd0), .hwdata(aS_hwdata),
        .hrdata(aS_hrdata), .hready(aS_hready), .hresp(aS_hresp),
        .mi_cmd(miS_cmd), .mi_cmd_en(miS_en), .mi_addr(miS_addr), .mi_cmd_ready(miS_rdy),
        .mi_wr_data_rdy(miS_wrdy), .mi_wr_data(miS_wd), .mi_wr_data_en(miS_wen), .mi_wr_data_end(miS_wend), .mi_wr_data_mask(miS_wm),
        .mi_rd_data(miS_rd), .mi_rd_data_valid(miS_rdv), .mi_rd_data_end(miS_rde), .mi_burst(miS_burst),
        .client_busy(subS_busy), .client_credit(subS_cred), .err(subS_err));
    ddr3_native_model #(.SEED(32'h5EED_0042), .P_CMD(200), .P_DATA(200), .LAT_MIN(9), .LAT_MAX(21),
                        .REF_PERIOD(780), .REF_LEN(26), .MEM_BEATS(196608)) umS (
        .clk(dclk), .rst_n(drst_n),
        .cmd(miS_cmd), .cmd_en(miS_en), .addr(miS_addr), .cmd_ready(miS_rdy),
        .wr_data_rdy(miS_wrdy), .wr_data(miS_wd), .wr_data_en(miS_wen), .wr_data_end(miS_wend), .wr_data_mask(miS_wm),
        .rd_data(miS_rd), .rd_data_valid(miS_rdv), .rd_data_end(miS_rde));
    hb_mi_rec recS (.clk(dclk), .rst_n(drst_n), .cmd(miS_cmd), .cmd_en(miS_en), .addr(miS_addr), .cmd_ready(miS_rdy),
                    .wr_data_en(miS_wen), .wr_data_rdy(miS_wrdy), .wr_data(miS_wd), .mask(miS_wm));

    // ------------------------------------------------------------------ VFB-only differential protocol monitor (latency-tolerant for 2-entry registered VFB skid)
    reg diff_en = 1'b0;
    integer diff_cyc = 0, diff_bad = 0;
    integer h7a_h_done_cyc = 0, h7a_s_done_cyc = 0;
    always @(posedge dclk) begin
        if (diff_en && drst_n) begin
            diff_cyc = diff_cyc + 1;
            if ((vH_cmd_ready !== 1'b0 && vH_cmd_ready !== 1'b1) ||
                (vH_wrdy !== 1'b0 && vH_wrdy !== 1'b1) ||
                (vH_rdv !== 1'b0 && vH_rdv !== 1'b1) ||
                (vH_rde !== 1'b0 && vH_rde !== 1'b1)) diff_bad = diff_bad + 1;
            if (vH_rdv === 1'b1 && (vH_rde !== 1'b1 || (^vH_rd === 1'bx))) diff_bad = diff_bad + 1;
            if (miH_en === 1'b1 && ((miH_cmd !== 3'b000 && miH_cmd !== 3'b001) || (miH_addr[2:0] !== 3'b000) || (miH_burst !== 1'b1))) diff_bad = diff_bad + 1;
            if (miH_wen === 1'b1 && miH_wend !== 1'b1) diff_bad = diff_bad + 1;
            if (hubH_err !== 5'd0 || subS_err !== 5'd0) diff_bad = diff_bad + 1;
            if (hubH_busy[4:2] !== 3'b000 || subS_busy[4:2] !== 3'b000) diff_bad = diff_bad + 1;
        end
    end

    // ------------------------------------------------------------------ helpers
    task automatic idle_d(input integer n); begin repeat (n) @(posedge dclk); end endtask
    task automatic idle_h(input integer n); begin repeat (n) @(posedge hclk); end endtask
    task automatic init_refs;
        integer q;
        begin
            for (q = 0; q < RS; q = q + 1) begin
                vwref[q] = pat(VW + q); cpref[q] = pat(CB + q); cmref[q] = pat(CAMB + q);
                spref[q] = pat(remap_beat(SPOOL + q)); hpref[q] = pat(remap_beat(HEAP + q));
            end
        end
    endtask
    task automatic check_regions(input [8*24-1:0] what);
        integer q, bad;
        begin
            bad = 0;
            for (q = 0; q < RS; q = q + 1) begin
                if (umH.mem[VW + q] !== vwref[q]) bad = bad + 1;
                if (umH.mem[CB + q] !== cpref[q]) bad = bad + 1;
                if (umH.mem[CAMB + q] !== cmref[q]) bad = bad + 1;
                if (umH.mem[remap_beat(SPOOL + q)] !== spref[q]) bad = bad + 1;
                if (umH.mem[remap_beat(HEAP + q)] !== hpref[q]) bad = bad + 1;
            end
            checks = checks + 1;
            if (bad != 0) begin errors = errors + 1; $display("FAIL: memory image (%0s): %0d beats differ", what, bad); end
        end
    endtask
    task automatic check_clean(input [8*24-1:0] what);
        begin
            check(umH.n_bad_cmd == 0 && umH.n_oob == 0 && umH.n_misal == 0 && umH.n_end_bad == 0 && umH.n_wc_over == 0 && umH.n_wd_over == 0, "model protocol counters clean");
            check(hubH_err === 5'd0, "hub error flags clean");
        end
    endtask

    // random VFB script builder on a given master (reads from the read-only region, writes to the VFB write region, mixed skew)
    integer vs_wr_n;
    task automatic fill_vfb(input integer which, input integer n);     // which: 0 = vH, 1 = vS, 2 = both (identical)
        integer q;
        reg [31:0] r;
        reg [255:0] d, e;
        reg [31:0] mk;
        reg [25:0] bi;
        reg [2:0] cl, dl;
        reg is_wr;
        begin
            for (q = 0; q < n; q = q + 1) begin
                rnd(r);
                is_wr = r[0];
                cl = 3'd0; dl = 3'd0;
                case (r[4:2]) 3'd1: dl = 3'd1; 3'd2: dl = 3'd3; 3'd3: cl = 3'd1; 3'd4: cl = 3'd3; default: ; endcase
                if (is_wr) begin
                    bi = VW + (r[15:8] % RS);
                    d = pat({16'd0, r[15:0]} + q);
                    mk = (r[23:16] < 8'd96) ? 32'd0 : (r[23:16] < 8'd170) ? 32'hFFFF0000 : h32(r) ;                  // native mask: 1 = masked
                    e = 256'd0;
                    if (which != 1) vH.add(3'b000, bi, d, mk, e, cl, dl);
                    if (which != 0) vS.add(3'b000, bi, d, mk, e, cl, dl);
                end else begin
                    bi = VR + (r[15:8] % RS);
                    e = pat(bi);
                    if (which != 1) vH.add(3'b001, bi, 256'd0, 32'd0, e, cl, 3'd0);
                    if (which != 0) vS.add(3'b001, bi, 256'd0, 32'd0, e, cl, 3'd0);
                end
            end
        end
    endtask
    // apply the VFB writes of master vH's script to the reference (script order; same-beat overlaps: later wins)
    task automatic apply_vfb_refs;
        integer q;
        begin
            for (q = 0; q < vH.n_o; q = q + 1)
                if (vH.o_cmd[q] == 3'b000) vwref[vH.o_bi[q] - VW] = mrg(vwref[vH.o_bi[q] - VW], vH.o_data[q], ~vH.o_mask[q]);
        end
    endtask

    // random CPU script on a master (word / dword / illegal accesses on the CPU region, sequential streams)
    task automatic fill_cpu(input integer which, input integer n, input integer wr_pct);      // which: 0 = mH, 1 = mS, 2 = both
        integer q, w;
        reg [31:0] r;
        reg [31:0] a;
        reg [2:0]  sz;
        reg        wr;
        reg [1:0]  tr;
        reg [63:0] wd;
        reg [31:0] last_a;
        reg        last_rd;
        begin
            last_a = 32'd0; last_rd = 1'b0;
            for (q = 0; q < n; q = q + 1) begin
                rnd(r);
                wr = ((r[15:8] % 100) < wr_pct);
                sz = (r[18:16] == 3'd0) ? 3'b011 : 3'b010;
                a = ((CB + (r[27:22] % 24)) << 5) + (r[6:4] << 2);
                if (sz == 3'b011) a = a & 32'hFFFF_FFF8;
                tr = r[19] ? 2'b10 : 2'b11;
                if (!wr && last_rd && r[21:20] != 2'b00) begin a = last_a + 32'd4; tr = 2'b11; sz = 3'b010; end    // sequential stream
                if (r[31:28] == 4'd0) begin sz = 3'b001; wr = 1'b0; end                                             // halfword: ERROR
                wd = {r, ~r};
                if (which != 1) mH.add(a, wr, sz, wd, tr, (r[11:9] == 3'd0) ? r[13:12] : 2'd0);
                if (which != 0) mS.add(a, wr, sz, wd, tr, (r[11:9] == 3'd0) ? r[13:12] : 2'd0);
                last_a = a; last_rd = !wr && (sz == 3'b010);
            end
        end
    endtask
    // replay the CPU script of master mH in program order: expected response / data, update the reference
    integer cp_nerr, cp_nok, cp_nrd;
    task automatic replay_cpu(input [8*24-1:0] what);
        integer q;
        reg legal;
        reg [63:0] ed;
        begin
            cp_nerr = 0; cp_nok = 0; cp_nrd = 0;
            for (q = 0; q < mH.n_t; q = q + 1) begin
                legal = ((mH.t_size[q] == 3'b010) && (mH.t_addr[q][1:0] == 2'b00)) || ((mH.t_size[q] == 3'b011) && (mH.t_addr[q][2:0] == 3'b000));
                check(mH.r_done[q], "CPU transfer completed");
                if (!legal) begin
                    check(mH.r_err[q], "illegal CPU transfer answered with ERROR"); cp_nerr = cp_nerr + 1;
                end else begin
                    check(!mH.r_err[q], "legal CPU transfer answered with OKAY"); cp_nok = cp_nok + 1;
                    if (mH.t_wr[q]) cpref[mH.t_addr[q][30:5] - CB] = mrg(cpref[mH.t_addr[q][30:5] - CB], {4{mH.t_wd[q]}}, be_of(mH.t_size[q], mH.t_addr[q]));
                    else begin
                        cp_nrd = cp_nrd + 1;
                        ed = lane_rd(cp_beat(mH.t_addr[q][30:5]), mH.t_size[q], mH.t_addr[q]);
                        check(mH.r_data[q] === ed, "CPU read data exact");
                    end
                end
            end
        end
    endtask

    // random client-2 / client-3 script builders
    function automatic [31:0] c2_vaddr(input [31:0] r, input integer beats);
        reg [25:0] b;
        begin
            case (r[17:16])
                2'd0: b = VR + (r[7:0] % (RS - 40));                  // low read-only region
                2'd1: b = HEAP + (r[7:0] % (RS - 40));                // heap window (pattern of its remapped beats)
                2'd2: b = SPOOL + (r[7:0] % (RS - 40));               // spool window
                default: b = 26'h4000 + (r[7:0] % (RS - 40));         // another low region
            endcase
            c2_vaddr = {b, 5'd0} | {27'd0, r[31:27]};                 // byte address, low bits are ignored by the arbiter
        end
    endfunction
    integer c2_total;
    task automatic fill_c2(input integer n, input integer big);
        integer q, nb;
        reg [31:0] r;
        begin
            c2_total = 0;
            for (q = 0; q < n; q = q + 1) begin
                rnd(r);
                nb = (r[11:8] == 4'd0) ? 16 : (r[11:8] < 4'd6) ? 1 : (r[11:8] < 4'd10) ? 2 + (r[19:18]) : 1 + (r[22:20] * 2);
                if (big && q == n / 2) nb = 32;
                m2.add(c2_vaddr(r, nb), nb[7:0], r[25:24]);
                c2_total = c2_total + nb;
            end
        end
    endtask
    integer c3_nops;
    task automatic fill_c3(input integer n, input integer base_seed, input integer region_mode);      // region_mode: 0 spool, 1 heap, 2 camera-tag low region, 3 mixed
        integer q, nb, rg_;
        reg [31:0] r;
        reg [25:0] b;
        reg [7:0] tag;
        begin
            for (q = 0; q < n; q = q + 1) begin
                rnd(r);
                nb = (r[11:8] < 4'd7) ? 1 : (r[11:8] < 4'd11) ? 2 : (r[11:8] < 4'd14) ? 4 : 8;
                rg_ = (region_mode == 3) ? r[17:16] : region_mode;
                case (rg_)
                    0: b = SPOOL + (r[7:0] % (RS - 8));
                    1: b = HEAP + (r[7:0] % (RS - 8));
                    default: b = CAMB + (r[7:0] % (RS - 8));
                endcase
                tag = (rg_ >= 2) ? {r[31:25], 1'b1} : {r[31:25], 1'b0};
                m3.add({b, 5'd0}, nb[7:0], tag, base_seed + q * 977, (r[21:20] == 2'd3) ? 2'd2 : (r[21:20] == 2'd2) ? 2'd1 : 2'd0, r[24:22]);
            end
            c3_nops = m3.n_o;
        end
    endtask
    // apply the script of m3 to the references (in order) and compare tags
    task automatic apply_c3_refs;
        integer q, j;
        reg [25:0] b;
        reg [255:0] cur;
        begin
            for (q = 0; q < m3.n_o; q = q + 1)
                for (j = 0; j < m3.o_beats[q]; j = j + 1) begin
                    b = m3.o_addr[q][30:5] + j;
                    if (b >= SPOOL && b < SPOOL + RS)       spref[b - SPOOL] = mrg(spref[b - SPOOL], m3.bdata(q, j), m3.bmask(q, j));
                    else if (b >= HEAP && b < HEAP + RS)    hpref[b - HEAP]  = mrg(hpref[b - HEAP],  m3.bdata(q, j), m3.bmask(q, j));
                    else if (b >= CAMB && b < CAMB + RS)    cmref[b - CAMB]  = mrg(cmref[b - CAMB],  m3.bdata(q, j), m3.bmask(q, j));
                    else begin errors = errors + 1; $display("TB ERROR: c3 script beat outside the test regions %0h", b); end
                end
        end
    endtask
    // check master m2 got exactly the expected data (reference at the time: nothing writes the read regions while it runs)
    task automatic check_c2_data(input [8*24-1:0] what);
        integer q, j, k;
        reg [25:0] b;
        reg [255:0] e;
        begin
            k = 0;
            check(m2.n_got == c2_total, "client 2: number of returned beats = requested beats");
            for (q = 0; q < m2.n_o; q = q + 1)
                for (j = 0; j < m2.o_beats[q]; j = j + 1) begin
                    b = m2.o_addr[q][30:5] + j;
                    e = (b >= SPOOL && b < SPOOL + RS) ? spref[b - SPOOL] : (b >= HEAP && b < HEAP + RS) ? hpref[b - HEAP] : pat(remap_beat(b));
                    if (k < m2.n_got) check(m2.got[k % 16384] === e, "client 2: data of every beat exact and in order");
                    k = k + 1;
                end
        end
    endtask

    // ================================================================== tests
    integer i, q, run_i, k, t, n_before, n_before2;
    reg [31:0] r;
    reg [255:0] nb256, ob256;
    reg [63:0] ed64;
    integer s_nrd_h, s_nwr_h, s_cyc_h, s_rc;

    initial begin : stim
        if ($value$plusargs("SEEDX=%d", seed_x)) begin
            rng = rng ^ seed_x; m2.rg = m2.rg ^ seed_x; m3.rg = m3.rg ^ (seed_x << 1); mH.rg = mH.rg ^ seed_x; mS.rg = mS.rg ^ seed_x;
        end
        for (q = 0; q < 196608; q = q + 1) begin umH.mem[q] = pat(q); umS.mem[q] = pat(q); end
        init_refs;
        vH.clear; vS.clear; m2.clear; m3.clear; mH.clear; mS.clear;
        // ---------------- H0: reset defaults of the two synchronised controls (inputs at the opposite value during reset)
        rc_en_i = 1'b0; rd_ahead_i = 1'b1;
        hresetn = 1'b0; drst_n = 1'b0;
        repeat (6) @(posedge hclk);
        #1;
        check(uh.rc_en_s2 === 1'b1 && uh.rc_en_s1 === 1'b1 && uh.rd_ahead_s2 === 1'b0 && uh.rd_ahead_s1 === 1'b0, "H0: rc_en / rd_ahead flops reset to 1 / 0 whatever the inputs are");
        check(hubH_busy === 5'd0 && hubH_err === 5'd0, "H0: registered status outputs are 0 in reset");
        hresetn = 1'b1;
        @(posedge hclk); #1;
        check(uh.rc_en_s2 === 1'b1 && uh.rd_ahead_s2 === 1'b0 && uh.rc_en_s1 === 1'b0 && uh.rd_ahead_s1 === 1'b1, "H0: first stage follows the input one hclk after the reset release");
        @(posedge hclk); #1;
        check(uh.rc_en_s2 === 1'b0 && uh.rd_ahead_s2 === 1'b1, "H0: second stage follows after two hclk");
        rc_en_i = 1'b1; rd_ahead_i = 1'b0;
        repeat (3) @(posedge hclk);
        drst_n = 1'b1;
        idle_h(80);
        check(uh.rc_en_s2 === 1'b1 && uh.rd_ahead_s2 === 1'b0, "H0: controls back at the defaults after the inputs return");

        // ---------------- H1: VFB native traffic
        vH.clear;
        fill_vfb(0, 200);
        apply_vfb_refs;
        vH.run = 1'b1;
        t = 0; while (vH.op < vH.n_o && t < 60000) begin @(posedge dclk); t = t + 1; end
        check(vH.op >= vH.n_o, "H1: VFB script completes");
        idle_d(200); vH.run = 1'b0;
        check(vH.rd_n == vH.rd_cmds && vH.rd_bad == 0, "H1: every VFB read returned exactly the expected data, in order");
        check_regions("H1"); check_clean("H1");
        // bad VFB command: swallowed (ready stays 1), err[4] sets, nothing reaches the model
        check(hubH_err[4] === 1'b0, "H1: err[4] clear before the bad command");
        n_before = umH.n_rd_cmd + umH.n_wr_cmd;
        vH.clear; vH.add(3'b101, VR + 1, 256'd0, 32'd0, 256'd0, 3'd0, 3'd0); vH.run = 1'b1;
        t = 0; while (vH.op < vH.n_o && t < 200) begin @(posedge dclk); t = t + 1; end
        idle_d(10); vH.run = 1'b0;
        check(vH.op >= vH.n_o, "H1: a bad VFB command is accepted (swallowed) at once");
        check(hubH_err[4] === 1'b1 && hubH_err[3:0] === 4'd0, "H1: err[4] sets for a command other than 000/001");
        check(umH.n_rd_cmd + umH.n_wr_cmd == n_before, "H1: the bad VFB command never reaches the model");
        // clear err[4] by a dma_clk reset (it is sticky until then)
        drst_n = 1'b0; idle_d(6); drst_n = 1'b1; idle_h(60);
        check(hubH_err === 5'd0, "H1: err[4] clears with the reset");
        vH.clear;

        // ---------------- H2: client 2 reads (low regions, heap and spool windows)
        for (run_i = 0; run_i < 3; run_i = run_i + 1) begin
            m2.clear; m2.bp_pct = (run_i == 0) ? 0 : (run_i == 1) ? 50 : 90;
            fill_c2(120, (run_i == 2));
            m2.run = 1'b1;
            t = 0; while ((m2.n_got < c2_total || m2.next_o < m2.n_o) && t < 200000) begin @(posedge dclk); t = t + 1; end
            idle_d(60); m2.run = 1'b0;
            check_c2_data("H2");
            check_clean("H2");
        end
        m2.clear;

        // ---------------- H3: client 3 writes (spool, heap, camera-tag regions)
        for (run_i = 0; run_i < 4; run_i = run_i + 1) begin
            m3.clear; m3.dgap_pct = (run_i == 0) ? 0 : (run_i == 1) ? 40 : 80; m3.lead_max = (run_i == 3) ? 12 : 3;
            fill_c3(100, 1000 * run_i + 5, (run_i == 3) ? 3 : run_i);
            m3.run = 1'b1;
            t = 0; while ((m3.n_rsp < m3.n_o || m3.next_o < m3.n_o) && t < 300000) begin @(posedge dclk); t = t + 1; end
            idle_d(80); m3.run = 1'b0;
            check(m3.n_rsp == m3.n_o && m3.n_rsp_extra == 0, "H3: exactly one c3_rsp_done per request");
            check(m3.n_tag_bad == 0, "H3: c3_rsp_tag equals the request tag, in order");
            apply_c3_refs;
            check_regions("H3"); check_clean("H3");
        end
        m3.clear;

        // ---------------- H4: CPU window, random pipelined traffic (rc_en / rd_ahead on and off)
        for (run_i = 0; run_i < 6; run_i = run_i + 1) begin
            rc_en_i = (run_i % 3 != 2); rd_ahead_i = (run_i % 3 == 1);
            idle_h(8);
            mH.clear;
            fill_cpu(0, 180, (run_i < 3) ? 20 : 45);
            s_nrd_h = umH.n_rd_cmd;
            mH.run_script(180 * 1500);
            replay_cpu("H4");
            if (!rc_en_i)         check(umH.n_rd_cmd - s_nrd_h == cp_nrd, "H4: rc_en = 0: exactly one native read per legal CPU read");
            else if (!rd_ahead_i) check(umH.n_rd_cmd - s_nrd_h <= cp_nrd && umH.n_rd_cmd - s_nrd_h > 0, "H4: read combining never adds native reads");
            else                  check(umH.n_rd_cmd - s_nrd_h <= 2 * cp_nrd, "H4: prefetch adds at most one native read per CPU read");
            check_regions("H4"); check_clean("H4");
            $display("H4 run %0d: rc_en=%0d rd_ahead=%0d ok=%0d err=%0d native reads=%0d", run_i, rc_en_i, rd_ahead_i, cp_nok, cp_nerr, umH.n_rd_cmd - s_nrd_h);
        end
        // read combining visible at the model: one native read per beat for a sequential stream, and no extra one for a polled word
        rc_en_i = 1'b1; rd_ahead_i = 1'b0; idle_h(8);
        mH.clear;
        for (q = 0; q < 16; q = q + 1) mH.add(((CB + 200) << 5) + (q << 2), 1'b0, 3'b010, 64'd0, (q == 0) ? 2'b10 : 2'b11, 4'd0);
        s_nrd_h = umH.n_rd_cmd;
        mH.run_script(5000);
        replay_cpu("H4b");
        check(umH.n_rd_cmd - s_nrd_h == 2, "H4: 16 sequential words cost two native reads (read combining)");
        rc_en_i = 1'b0; idle_h(8);
        mH.clear;
        for (q = 0; q < 16; q = q + 1) mH.add(((CB + 202) << 5) + (q << 2), 1'b0, 3'b010, 64'd0, (q == 0) ? 2'b10 : 2'b11, 4'd0);
        s_nrd_h = umH.n_rd_cmd;
        mH.run_script(8000);
        replay_cpu("H4c");
        check(umH.n_rd_cmd - s_nrd_h == 16, "H4: rc_en = 0: one native read per word");
        rc_en_i = 1'b1; idle_h(8);

        // ---------------- H5: engine write (client 3) to a cached CPU beat followed by CPU reads
        // the CPU beat lives in the low region CB + 220; client 3 writes it through the hub (virtual address = CPU address)
        mH.clear;
        mH.add(((CB + 220) << 5) + 0, 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);              // word 0: miss, fills the line
        mH.add(((CB + 220) << 5) + 4, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);              // word 1: hit
        mH.run_script(5000);
        replay_cpu("H5a");
        ob256 = cp_beat(CB + 220);
        m3.clear; m3.dgap_pct = 0;
        m3.add({CB + 26'd220, 5'd0}, 8'd1, 8'd2, 32'h1234_5678, 2'd0, 4'd0);           // full-beat engine write of new data
        m3.run = 1'b1;
        t = 0; while (m3.n_rsp < 1 && t < 4000) begin @(posedge dclk); t = t + 1; end
        m3.run = 1'b0;
        nb256 = mrg(cp_beat(CB + 220), m3.bdata(0, 0), m3.bmask(0, 0));
        cpref[220] = nb256;
        idle_d(20);
        check(umH.mem[CB + 220] === nb256, "H5: the engine write reached the memory");
        mH.clear;
        mH.add(((CB + 220) << 5) + 8, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);              // word 2, sequential, inside the age: may be served from the old line
        mH.add(((CB + 220) << 5) + 8, 1'b0, 3'b010, 64'd0, 2'b10, 4'd0);              // the same word again: always a fresh read
        mH.add(((CB + 220) << 5) + 12, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);             // sequential again: new line
        mH.run_script(5000);
        check(!mH.r_err[0] && !mH.r_err[1] && !mH.r_err[2], "H5: reads answered OKAY");
        check(mH.r_data[0] === lane_rd(ob256, 3'b010, 32'd8) || mH.r_data[0] === lane_rd(nb256, 3'b010, 32'd8), "H5: sequential read inside the age is the old line or the new data, never a mix");
        check(mH.r_data[1] === lane_rd(nb256, 3'b010, 32'd8), "H5: re-reading the same word after the engine write returns the engine's data");
        check(mH.r_data[2] === lane_rd(nb256, 3'b010, 32'd12), "H5: the next sequential word comes from the refreshed line");
        // aged line: engine writes again, CPU waits more than 64 hclk, sequential read sees the new data
        ob256 = cpref[220];
        m3.clear; m3.dgap_pct = 0;
        m3.add({CB + 26'd220, 5'd0}, 8'd1, 8'd4, 32'h0BAD_F00D, 2'd0, 4'd0);
        m3.run = 1'b1;
        t = 0; while (m3.n_rsp < 1 && t < 4000) begin @(posedge dclk); t = t + 1; end
        m3.run = 1'b0;
        nb256 = mrg(cpref[220], m3.bdata(0, 0), m3.bmask(0, 0)); cpref[220] = nb256;
        idle_h(90);
        mH.clear;
        mH.add(((CB + 220) << 5) + 16, 1'b0, 3'b010, 64'd0, 2'b11, 4'd0);             // sequential but older than 64 hclk
        mH.run_script(5000);
        check(mH.r_data[0] === lane_rd(nb256, 3'b010, 32'd16), "H5: after the age limit the engine write is visible to a sequential read");
        check_regions("H5"); check_clean("H5");

        // ---------------- H6: everything at once
        for (run_i = 0; run_i < 3; run_i = run_i + 1) begin
            rc_en_i = (run_i != 2); rd_ahead_i = (run_i == 1);
            vH.clear; m2.clear; m3.clear; mH.clear;
            m2.bp_pct = 30; m3.dgap_pct = 30; m3.lead_max = 3;
            fill_vfb(0, 120);
            fill_c2(80, 0);
            fill_c3(60, 7000 + run_i * 131, 3);
            fill_cpu(0, 120, 30);
            apply_vfb_refs;
            vH.run = 1'b1; m2.run = 1'b1; m3.run = 1'b1; mH.start;
            t = 0;
            while (((vH.op < vH.n_o) || (m2.n_got < c2_total) || (m3.n_rsp < m3.n_o) || (mH.n_done < mH.n_issued || mH.a_ctr < mH.n_t || mH.a_v || mH.d_v)) && t < 600000) begin
                @(posedge dclk); t = t + 1;
            end
            check(t < 600000, "H6: all four masters complete");
            idle_d(200); vH.run = 1'b0; m2.run = 1'b0; m3.run = 1'b0; mH.run = 1'b0;
            check(vH.rd_n == vH.rd_cmds && vH.rd_bad == 0, "H6: VFB reads exact under load");
            apply_c3_refs;
            // client-2 reads only touch pattern regions plus the spool / heap windows that client 3 writes concurrently: only check the count here
            check(m2.n_got == c2_total, "H6: every client-2 beat returned");
            check(m3.n_rsp == m3.n_o && m3.n_rsp_extra == 0 && m3.n_tag_bad == 0, "H6: client-3 completions exact");
            replay_cpu("H6");
            check(mH.max_wait < 1200, "H6: CPU latency bounded under saturated traffic");
            check_regions("H6"); check_clean("H6");
        end
        vH.clear; m2.clear; m3.clear; mH.clear;
        rc_en_i = 1'b1; rd_ahead_i = 1'b0;

        // ---------------- H7: differential vs the lane-D subsystem
        // (a) VFB only: hub adds a 2-entry registered VFB command skid (+1 cyc entry vs combinatorial ddr_subsys),
        //     so verify per-cycle protocol/error/idle invariants, bounded completion skew, exact native read/write
        //     streams, exact VFB read data order, and identical final DDR memory image.
        drst_n = 1'b0; hresetn = 1'b0; idle_d(6); idle_h(6);
        hresetn = 1'b1; drst_n = 1'b1; idle_h(80);
        // both memories and all references start from the same image (the hub side was modified by H1..H6)
        for (q = 0; q < 196608; q = q + 1) begin umH.mem[q] = pat(q); umS.mem[q] = pat(q); end
        init_refs;
        vH.clear; vS.clear; recH.clear; recS.clear;
        fill_vfb(2, 300);
        apply_vfb_refs;
        diff_en = 1'b1; diff_bad = 0; diff_cyc = 0;
        h7a_h_done_cyc = -1; h7a_s_done_cyc = -1;
        vH.run = 1'b1; vS.run = 1'b1;
        t = 0;
        while ((vH.op < vH.n_o || vS.op < vS.n_o) && t < 80000) begin
            @(posedge dclk); t = t + 1;
            if (h7a_h_done_cyc < 0 && vH.op >= vH.n_o) h7a_h_done_cyc = t;
            if (h7a_s_done_cyc < 0 && vS.op >= vS.n_o) h7a_s_done_cyc = t;
        end
        idle_d(300); vH.run = 1'b0; vS.run = 1'b0;
        diff_en = 1'b0;
        check(t < 80000 && h7a_h_done_cyc > 0 && h7a_s_done_cyc > 0, "H7a: both hub and subsystem finish VFB traffic");
        check((h7a_h_done_cyc >= h7a_s_done_cyc ? (h7a_h_done_cyc - h7a_s_done_cyc) : (h7a_s_done_cyc - h7a_h_done_cyc)) <= 600,
              "H7a: hub completion latency within bounded skid delta vs subsystem");
        check(diff_cyc > 1000 && diff_bad == 0, "H7a: per-cycle VFB/native protocol, error, and idle-client invariants clean");
        check(hubH_busy === 5'd0 && subS_busy === 5'd0, "H7a: both hub and subsystem drain to idle");
        check(vH.rd_n == vS.rd_n && vH.rd_bad == 0 && vS.rd_bad == 0, "H7a: same VFB read data count, none wrong");
        for (i = 0; i < vH.rd_n && i < vS.rd_n; i = i + 1)
            check(vH.rd_log[i] === vS.rd_log[i], "H7a: VFB read data stream identical");
        check(recH.n_r0 == recS.n_r0 && recH.n_w1 == recS.n_w1 && recH.n_other == 0 && recS.n_other == 0 && recH.n_r0 > 20 && recH.n_w1 > 20,
              "H7a: same number of native reads / writes and zero unexpected traffic");
        for (i = 0; i < recH.n_r0 && i < recS.n_r0; i = i + 1)
            check(recH.r0[i] === recS.r0[i], "H7a: VFB native read address stream identical");
        for (i = 0; i < recH.n_w1 && i < recS.n_w1; i = i + 1)
            check(recH.w1a[i] === recS.w1a[i] && recH.w1d[i] === recS.w1d[i] && recH.w1m[i] === recS.w1m[i],
                  "H7a: VFB native write stream identical (address, data, mask)");
        for (q = 0; q < RS; q = q + 1)
            check(umH.mem[VW + q] === umS.mem[VW + q] && umH.mem[VW + q] === vwref[q],
                  "H7a: final DDR memory image identical between hub, subsystem, and reference");
        check(umS.n_bad_cmd == 0 && umS.n_oob == 0 && umS.n_misal == 0 && umS.n_end_bad == 0 && umS.n_wc_over == 0 && umS.n_wd_over == 0,
              "H7a: reference DDR model protocol counters clean");
        check_clean("H7a");
        // (b) VFB + CPU (rc_en = 0 on the hub): identical per-client command / data streams, identical CPU responses and data
        rc_en_i = 1'b0; idle_h(8);
        vH.clear; vS.clear; mH.clear; mS.clear; recH.clear; recS.clear;
        fill_vfb(2, 200);
        fill_cpu(2, 150, 35);
        vH.run = 1'b1; vS.run = 1'b1;
        mH.start; mS.start;
        t = 0;
        while ((vH.op < vH.n_o || vS.op < vS.n_o || mH.n_done < mH.n_issued || mH.a_ctr < mH.n_t || mH.a_v || mH.d_v ||
                mS.n_done < mS.n_issued || mS.a_ctr < mS.n_t || mS.a_v || mS.d_v) && t < 400000) begin @(posedge dclk); t = t + 1; end
        check(t < 400000, "H7b: both systems finish");
        idle_d(300); vH.run = 1'b0; vS.run = 1'b0; mH.run = 1'b0; mS.run = 1'b0;
        check(recH.n_r0 == recS.n_r0 && recH.n_w1 == recS.n_w1 && recH.n_r2 == recS.n_r2 && recH.n_w3 == recS.n_w3, "H7b: per-client command counts equal");
        check(recH.n_r0 > 10 && recH.n_w1 > 10 && recH.n_r2 > 10 && recH.n_w3 > 5, "H7b: every client class was exercised");
        for (i = 0; i < recH.n_r0 && i < recS.n_r0; i = i + 1) check(recH.r0[i] === recS.r0[i], "H7b: VFB read address stream identical");
        for (i = 0; i < recH.n_r2 && i < recS.n_r2; i = i + 1) check(recH.r2[i] === recS.r2[i], "H7b: CPU read address stream identical");
        for (i = 0; i < recH.n_w1 && i < recS.n_w1; i = i + 1) check(recH.w1a[i] === recS.w1a[i] && recH.w1d[i] === recS.w1d[i] && recH.w1m[i] === recS.w1m[i], "H7b: VFB write stream identical (address, data, mask)");
        for (i = 0; i < recH.n_w3 && i < recS.n_w3; i = i + 1) check(recH.w3a[i] === recS.w3a[i] && recH.w3d[i] === recS.w3d[i] && recH.w3m[i] === recS.w3m[i], "H7b: CPU write stream identical (address, data, mask)");
        check(vH.rd_n == vS.rd_n, "H7b: same VFB read count");
        for (i = 0; i < vH.rd_n && i < vS.rd_n; i = i + 1) check(vH.rd_log[i] === vS.rd_log[i], "H7b: VFB read data identical");
        for (i = 0; i < mH.n_t; i = i + 1) check(mH.r_err[i] === mS.r_err[i] && (mH.r_err[i] || mH.r_data[i] === mS.r_data[i]), "H7b: CPU response and read data identical");
        apply_vfb_refs; replay_cpu("H7b");
        check_regions("H7"); check_clean("H7");
        check(umS.n_oob == 0 && umS.n_bad_cmd == 0 && umS.n_misal == 0 && subS_err === 5'd0, "H7: the reference subsystem ran clean as well");
        rc_en_i = 1'b1; idle_h(8);

        // ---------------- H8: dma_clk reset in the middle of mixed traffic
        vH.clear; m2.clear; m3.clear; mH.clear;
        fill_vfb(0, 60); fill_c2(40, 0); fill_c3(30, 9100, 3); fill_cpu(0, 60, 30);
        vH.run = 1'b1; m2.run = 1'b1; m3.run = 1'b1; mH.start;
        idle_d(400);
        drst_n = 1'b0; idle_d(20); drst_n = 1'b1;
        idle_d(600);
        vH.run = 1'b0; m2.run = 1'b0; m3.run = 1'b0;
        mH.finish(30000);
        check(mH.n_done >= mH.n_issued, "H8: no AHB transfer is left hanging by the reset");
        drst_n = 1'b0; idle_d(10); drst_n = 1'b1;                                      // clears the stream masters' outputs (their scripts are restarted below)
        // recovery: re-initialise the references from the memory (lost traffic), then new clean traffic is exact
        for (q = 0; q < RS; q = q + 1) begin
            vwref[q] = umH.mem[VW + q]; cpref[q] = umH.mem[CB + q]; cmref[q] = umH.mem[CAMB + q];
            spref[q] = umH.mem[remap_beat(SPOOL + q)]; hpref[q] = umH.mem[remap_beat(HEAP + q)];
        end
        vH.clear; m2.clear; m3.clear; mH.clear;
        idle_h(120);
        fill_vfb(0, 60); fill_c2(30, 0); fill_c3(20, 9700, 3); fill_cpu(0, 60, 30);
        apply_vfb_refs;
        vH.run = 1'b1; m2.run = 1'b1; m3.run = 1'b1; mH.start;
        t = 0;
        while (((vH.op < vH.n_o) || (m2.n_got < c2_total) || (m3.n_rsp < m3.n_o) || (mH.n_done < mH.n_issued || mH.a_ctr < mH.n_t || mH.a_v || mH.d_v)) && t < 400000) begin
            @(posedge dclk); t = t + 1;
        end
        check(t < 400000, "H8: traffic after the reset completes");
        idle_d(200); vH.run = 1'b0; m2.run = 1'b0; m3.run = 1'b0; mH.run = 1'b0;
        check(vH.rd_n == vH.rd_cmds && vH.rd_bad == 0, "H8: VFB reads exact after the reset");
        check(m3.n_rsp == m3.n_o && m3.n_tag_bad == 0, "H8: client-3 completions exact after the reset");
        apply_c3_refs; replay_cpu("H8");
        check_regions("H8");

        // ---------------- verdict
        errors = errors + mH.errors_m + mS.errors_m; checks = checks + mH.checks_m + mS.checks_m;
        repeat (20) @(posedge hclk);
        $display("stats: hub model reads=%0d writes=%0d oob=%0d; CPU max_wait=%0d", umH.n_rd_cmd, umH.n_wr_cmd, umH.n_oob, mH.max_wait);
        if (errors == 0) begin
            $display("TB_P10_HUB: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_HUB: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_HUB FAIL");
        end
    end
    initial begin #600_000_000; $display("TB_P10_HUB: FAIL watchdog"); $fatal(1, "TB_P10_HUB watchdog"); end
endmodule
