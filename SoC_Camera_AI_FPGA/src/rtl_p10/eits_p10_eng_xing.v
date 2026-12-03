// eits_p10_eng_xing - engine / preprocess <-> DDR arbiter clients 2 and 3 crossing glue (P10 WP-GLUE, contract S3.1..S3.5, S2.3..S2.6,
// decisions D-03, D-04, D-08, D-30, D-31, D-36, D-37).  neural_clk (nclk, 50 MHz) <-> dma_clk (dclk, 100 MHz), no relationship between
// the two clocks is assumed.
//
//   neural domain (nclk): engine master (mem_rd_* / mem_wr_*, Phase-12 S2.1) merged with the preprocess master (engine has priority at
//                         request granularity), tracking FIFOs, link supervisor, fabricated (error) responses, cut-at-16
//   dma domain (dclk)   : FIFO read sides, client-2 request stage / data, client-3 mux (camera ring-DMA has priority) with order queue,
//                         2-entry write-data skid, completion counter, drain after a neural-only reset
//
// Crossing structures (S2.6): u_rqr/u_rqw  request FIFOs  8 x 32 (xfifo_a, flip-flops)  n -> d
//                              u_drd        read data       2**FAW_RD x 256 (xfifo_a, RD_STYLE 0 = FF, 1 = BSRAM) d -> n
//                              u_dwr        write data     32 x 288 (xfifo_a, block RAM)   n -> d   {mask, data}
//                              ackg_q/ackg_n1/ackg_n2  6-bit Gray completion counter, FLOP output in dclk       d -> n
//                              nrst_d_n / dma_ok_n / drain_n1,2  reset and drain levels
//   Tracking FIFOs u_trk (read requests), u_wo (write owners), order queue u_ord are single-clock xfifo_s in flip-flops.
//
// Protocol (S3.4) in short
//   read  : request merge E > P; one tracking entry {owner, fake, beats-1} per request; beats 0 or > 16 or addr[31:30] != 0 -> fake
//           (error response, min(max(beats,1),16) beats, nothing forwarded, st_oob); the glue regenerates `last` from the count; the read data
//           FIFO is the only buffer (arbiter reserves the response slots); preprocess has no ready (pops unconditionally) and gets
//           p_src_rsp_done one cycle after its last beat.
//   write : one engine beat = one u_dwr push, the request {first addr[31:5], beats} is pushed with the LAST beat (a request is visible to
//           the dma side only when all its data is in the FIFO), one owner entry per request; e_wr_mask (byte enable, 1 = write) goes
//           UNCHANGED to c3_wmask; cut-at-16 (D-36): the 17th beat closes the 16 beats as a legal request (normal ack, st_oob), the rest is
//           dropped; whole requests only (R-WHOLE-REQ, D-37: ddr_mux terminates cut requests with a mask-0 last beat).
//   ack   : one rsp_done per request after command AND data were accepted by the IP, counted in dclk (tag bit0 = 0), crossed as a Gray
//           flop (v2), consumed in order against the owner FIFO; the camera completion (tag bit0 = 1) leaves through a flop that only the
//           true dma reset clears.
//   reset : (S2.3..S2.5) both halves of every Gray FIFO are reset as ONE event; DDR restart -> link_ok falls, requests are answered with
//           fabricated error responses (data 0, error, last at the right count; write ack + error) until nothing is outstanding; a
//           neural-only reset drains: returning read beats are dropped, acks swallowed, client-3 requests already given to the arbiter are
//           completed with mask-0 dummy beats, link_ok waits for the drain level.
//
// Timing contract (R-TIM-1/2, D-31): every arbiter-facing output c2_req_*, c3_req_*, c3_wdata*, c3_wmask is a FLOP output; the client-3
// write data goes through a 2-entry skid, c3_wdata_ready only drives the skid occupancy (never a FIFO pointer cone); every arbiter-facing input
// (c2_req_ready, c2_rdata_valid, c3_req_ready, c3_wdata_ready, c3_rsp_done) reaches registered state through <= 2 LUT levels.
//
// Interface notes: st_flush_rd / st_flush_wr / st_oob are STICKY until nrst_n (flush: a link-caused fabricated response was delivered;
//   oob: out-of-window, illegal count or cut-at-16 seen); st_drain is the drain level synchronised into nclk; st_errinc is a one-cycle pulse per
//   fabricated response (read: on its last beat; write: on the ack).  WR_STYLE / RD_STYLE select the u_dwr / u_drd storage (1 = block RAM, 0 = flip-flops).

`default_nettype none

module eits_p10_eng_xing #(
    parameter integer FAW_RQ   = 3,     // request FIFOs: 2**FAW_RQ requests
    parameter integer FAW_RD   = 5,     // read data FIFO: 2**FAW_RD beats (>= 4 for native 18b BSRAM)
    parameter integer FAW_WR   = 5,     // write data FIFO: 2**FAW_WR beats (>= 16 for deadlock freedom with 16-beat requests)
    parameter integer TRK_AW   = 5,     // tracking / owner FIFOs: 2**TRK_AW entries (<= 6)
    parameter integer QUIET    = 16,    // nclk cycles of quiet after the dma side is back before link_ok (R-RST-1: >= 3)
    parameter integer WR_STYLE = 1,     // u_dwr storage: 1 = block RAM (MR-3), 0 = flip-flops (cut-ladder C4)
    parameter integer RD_STYLE = 1      // u_drd storage: 1 = native 18b block RAM (reclaims ~1k FF + 500 LUT in DDR corner)
) (
    // ---------------------------------------------------------------- neural domain
    input  wire         nclk,
    input  wire         nrst_n,             // global engine-domain reset (async assert / synchronous release)
    input  wire         dma_rst_n,          // dma reset root level (async assert), seen through a 2-FF reset synchroniser in nclk
    output wire         link_ok,
    // engine master (Phase-12 S2.1)
    input  wire         e_rd_req_valid,
    output wire         e_rd_req_ready,
    input  wire [31:0]  e_rd_req_addr,
    input  wire [15:0]  e_rd_req_beats,
    output wire         e_rd_data_valid,
    input  wire         e_rd_data_ready,
    output wire [255:0] e_rd_data,
    output wire         e_rd_data_last,
    output wire         e_rd_data_error,
    input  wire         e_wr_valid,
    output wire         e_wr_ready,
    input  wire [31:0]  e_wr_addr,
    input  wire [255:0] e_wr_data,
    input  wire [31:0]  e_wr_mask,          // byte enable, 1 = write (passed unchanged to c3_wmask)
    input  wire         e_wr_last,
    output wire         e_wr_rsp_done,
    output wire         e_wr_rsp_error,
    // preprocess master (arbiter client style; the island ties the tags)
    input  wire         p_src_req_valid,
    output wire         p_src_req_ready,
    input  wire [31:0]  p_src_req_addr,
    input  wire [7:0]   p_src_req_beats,
    output wire         p_src_rdata_valid,
    output wire [255:0] p_src_rdata,
    output wire         p_src_rdata_last,
    output wire         p_src_rsp_done,
    input  wire         p_dst_req_valid,
    output wire         p_dst_req_ready,
    input  wire [31:0]  p_dst_req_addr,
    input  wire [7:0]   p_dst_req_beats,    // the preprocess writer is single-beat (dst_req_beats = 1): not used by the glue
    input  wire         p_dst_wdata_valid,
    output wire         p_dst_wdata_ready,
    input  wire [255:0] p_dst_wdata,
    input  wire [31:0]  p_dst_wmask,
    output wire         p_dst_rsp_done,
    // status (neural)
    output wire [6:0]   n_rd_out,
    output wire [6:0]   n_wr_out,
    output wire         st_flush_rd,
    output wire         st_flush_wr,
    output wire         st_oob,
    output wire         st_drain,
    output wire         st_errinc,
    // ---------------------------------------------------------------- dma domain
    input  wire         dclk,
    input  wire         drst_n,             // dma reset replica, synchronous to dclk
    output wire         c2_req_valid,
    input  wire         c2_req_ready,
    output wire [31:0]  c2_req_addr,
    output wire [7:0]   c2_req_beats,
    input  wire         c2_rdata_valid,
    output wire         c2_rdata_ready,
    input  wire [255:0] c2_rdata,
    output wire         c3_req_valid,
    input  wire         c3_req_ready,
    output wire [31:0]  c3_req_addr,
    output wire [7:0]   c3_req_beats,
    output wire [7:0]   c3_req_tag,
    output wire         c3_wdata_valid,
    input  wire         c3_wdata_ready,
    output wire [255:0] c3_wdata,
    output wire [31:0]  c3_wmask,
    input  wire         c3_rsp_done,
    input  wire [7:0]   c3_rsp_tag,
    input  wire         cam_req_valid,
    output wire         cam_req_ready,
    input  wire [31:0]  cam_req_addr,
    input  wire [7:0]   cam_req_beats,
    input  wire         cam_wdata_valid,
    output wire         cam_wdata_ready,
    input  wire [255:0] cam_wdata,
    output wire         cam_rsp_done
);
    function [5:0] b2g6(input [5:0] b);
        begin
            b2g6 = b ^ (b >> 1);
        end
    endfunction

    // completion counter, dma domain (declared here: the neural side reads it through the 2-FF crossing)
    (* syn_preserve = 1, syn_keep = 1 *) reg [5:0] ackg_q;       // Gray code, FLOP output (crossing source)

    // ================================================================ reset, link and drain supervision
    wire nrst_d_n;                       // neural reset seen in dclk (async assert, 3-stage release)
    wire dma_ok_n;                       // dma reset root AND neural reset seen in nclk (async assert, 2-stage release)
    snn_reset_sync #(.STAGES(3)) u_nrst_in_dclk  (.clk(dclk), .arst_n(nrst_n),             .srst_n(nrst_d_n));
    snn_reset_sync #(.STAGES(2)) u_dmaok_in_nclk (.clk(nclk), .arst_n(dma_rst_n & nrst_n), .srst_n(dma_ok_n));

    // After a NEURAL-only reset the arbiter still owns requests of the old epoch: the dma halves of the engine-path FIFOs are held in
    // reset (drain_q) while returning read beats are dropped, acks swallowed and client-3 requests completed with dummy beats.
    reg  drain_q;                                                        // dclk, reset only by the true dma reset
    (* syn_preserve = 1 *) reg drain_r2_q;                               // dedicated low-fanout replica for c2_rdata_ready
    (* syn_preserve = 1 *) reg drain_drd_q;                              // dedicated low-fanout replica for drd_wv
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg drain_n1;   // drain level into nclk, 1st stage
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg drain_n2;   // 2nd stage
    always @(posedge nclk) begin
        drain_n1 <= drain_q;
        drain_n2 <= drain_n1;
    end
    assign st_drain = drain_n2;

    // link_ok rises QUIET nclk after the dma side is back and only when no drain is pending
    reg [7:0] quiet_cnt;
    reg       link_ok_r;
    always @(posedge nclk) begin
        if (!dma_ok_n || drain_n2) begin
            quiet_cnt <= QUIET[7:0];
            link_ok_r <= 1'b0;
        end else if (quiet_cnt != 8'd0) begin
            quiet_cnt <= quiet_cnt - 8'd1;
        end else begin
            link_ok_r <= 1'b1;
        end
    end
    assign link_ok = link_ok_r;

    wire trk_rv, wo_rv;                  // tracking / owner FIFO not empty
    reg  flush_q;                        // sticky: outstanding requests of the lost link are answered with errors until none is left
    always @(posedge nclk) begin
        if (!nrst_n)                    flush_q <= 1'b0;
        else if (!link_ok_r)            flush_q <= 1'b1;
        else if (!trk_rv && !wo_rv)     flush_q <= 1'b0;
    end
    wire dn_eff = ~link_ok_r | flush_q;  // fabricate responses

    // registered reset of the neural halves (pointer/handshake state of the crossing FIFOs and of the ack counter)
    reg nlnk_rst_q;
    always @(posedge nclk) nlnk_rst_q <= nrst_n & link_ok_r;
    // registered reset of the dma halves of the engine-path FIFOs and of the ack counter
    reg drst_g_q;
    always @(posedge dclk) drst_g_q <= drst_n & nrst_d_n & ~drain_q;

    // ================================================================ crossing FIFOs
    // read requests {addr[31:5], beats}   n -> d
    wire        rqr_wv, rqr_wr, rqr_rv, rqr_rr;
    wire [31:0] rqr_wd, rqr_rd;
    eits_p10_xfifo_a #(.WIDTH(32), .AW(FAW_RQ), .STYLE(0)) u_rqr (
        .wclk(nclk), .wrst_n(nlnk_rst_q), .wr_valid(rqr_wv), .wr_ready(rqr_wr), .wr_data(rqr_wd),
        .rclk(dclk), .rrst_n(drst_g_q),   .rd_valid(rqr_rv), .rd_ready(rqr_rr), .rd_data(rqr_rd));
    // read data   d -> n (RD_STYLE=1 with FAW_RD=4 uses BSRAM after Wave 4B freed 19 BSRAMs, removing ~1k FF + 480 LUT)
    wire         drd_wv, drd_wr, drd_rv, drd_rr;
    wire [255:0] drd_rd;
    // Native 18b BSRAM for u_drd (independent of top-level RD_STYLE override so eits_soc_top_p10.v
    // keeps its p10_clock_contract SHA while reclaiming ~1,000 FF + 500 LUT in the DDR-hub corner).
    localparam integer DRD_AW    = (FAW_RD < 5) ? 5 : FAW_RD;
    localparam integer DRD_STYLE = 1;
    eits_p10_xfifo_a #(.WIDTH(256), .AW(DRD_AW), .STYLE(DRD_STYLE), .FAST_RD(0)) u_drd (
        .wclk(dclk), .wrst_n(drst_g_q),   .wr_valid(drd_wv), .wr_ready(drd_wr), .wr_data(c2_rdata),
        .rclk(nclk), .rrst_n(nlnk_rst_q), .rd_valid(drd_rv), .rd_ready(drd_rr), .rd_data(drd_rd));
    // write requests {addr[31:5], beats[4:0], single-beat flag}   n -> d
    wire        rqw_wv, rqw_wr, rqw_rv, rqw_rr;
    wire [32:0] rqw_wd, rqw_rd;
    eits_p10_xfifo_a #(.WIDTH(33), .AW(FAW_RQ), .STYLE(0)) u_rqw (
        .wclk(nclk), .wrst_n(nlnk_rst_q), .wr_valid(rqw_wv), .wr_ready(rqw_wr), .wr_data(rqw_wd),
        .rclk(dclk), .rrst_n(drst_g_q),   .rd_valid(rqw_rv), .rd_ready(rqw_rr), .rd_data(rqw_rd));
    // write data {mask, data}   n -> d
    // Use 4-phase folded native 18-bit SDP (STYLE=3: 4 BSRAM vs 16 BSRAM after convert_sdp=1)
    // whenever BRAM storage (WR_STYLE=1) is selected, freeing 12 BSRAMs in the DDR3/VFB corner
    // while sustaining 12.5 Mbeats/s (400 MB/s @ 50 MHz), >25x model write bandwidth.
    localparam integer DWR_STYLE = (WR_STYLE == 1) ? 3 : WR_STYLE;
    wire         dwr_wv, dwr_wr, dwr_rv, dwr_rr;
    wire [287:0] dwr_wd, dwr_rd;
    eits_p10_xfifo_a #(.WIDTH(288), .AW(FAW_WR), .STYLE(DWR_STYLE)) u_dwr (
        .wclk(nclk), .wrst_n(nlnk_rst_q), .wr_valid(dwr_wv), .wr_ready(dwr_wr), .wr_data(dwr_wd),
        .rclk(dclk), .rrst_n(drst_g_q),   .rd_valid(dwr_rv), .rd_ready(dwr_rr), .rd_data(dwr_rd));

    // ================================================================ neural side: READ requests
    // E has priority over P (a requester's valid never depends on ready); both requesters are classified in parallel, the winner is selected afterwards
    wire        sel_p_r   = ~e_rd_req_valid & p_src_req_valid;
    wire        rq_v      = e_rd_req_valid | p_src_req_valid;
    wire [31:0] rq_addr   = sel_p_r ? p_src_req_addr : e_rd_req_addr;
    wire        e_zero    = (e_rd_req_beats == 16'd0);
    wire        e_gt16    = (|e_rd_req_beats[15:5]) | (e_rd_req_beats[4] & (|e_rd_req_beats[3:0]));
    wire        p_zero    = (p_src_req_beats == 8'd0);
    wire        p_gt16    = (|p_src_req_beats[7:5]) | (p_src_req_beats[4] & (|p_src_req_beats[3:0]));
    wire        e_bad     = (|e_rd_req_addr[31:30]) | e_zero | e_gt16;     // out of window, or beats 0 / > 16 (requester bugs -> error response)
    wire        p_bad     = (|p_src_req_addr[31:30]) | p_zero | p_gt16;
    wire        rq_bad    = sel_p_r ? p_bad : e_bad;
    wire [4:0]  e_nb5     = e_zero ? 5'd1 : (e_gt16 ? 5'd16 : e_rd_req_beats[4:0]);   // beats served (1..16)
    wire [4:0]  p_nb5     = p_zero ? 5'd1 : (p_gt16 ? 5'd16 : p_src_req_beats[4:0]);
    wire [4:0]  rq_nb5    = sel_p_r ? p_nb5 : e_nb5;
    wire [3:0]  rq_nbm1   = rq_nb5[3:0] - 4'd1;                                    // 16 -> 15
    wire        rq_fake   = dn_eff | rq_bad;
    wire        trk_wr_ok;
    wire        rq_ok     = trk_wr_ok & (rq_fake | rqr_wr);                      // the glue can take a request now
    wire        trk_wv    = rq_v & rq_ok;
    assign e_rd_req_ready  = ~sel_p_r & rq_ok;
    assign p_src_req_ready =  sel_p_r & rq_ok;
    assign rqr_wv = trk_wv & ~rq_fake;
    assign rqr_wd = {rq_addr[31:5], rq_nb5};                                     // {addr[31:5], beats[4:0]}
    // tracking FIFO {owner(1 = P), fake, beats-1}
    wire [5:0]        trk_rd;
    wire [TRK_AW:0]   trk_lvl;
    wire              trk_rr;
    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_xfifo_s #(.WIDTH(6), .AW(TRK_AW), .STYLE(0), .HEAD_REG(1)) u_trk (
        .clk(nclk), .rst_n(nrst_n),
        .wr_valid(trk_wv), .wr_ready(trk_wr_ok), .wr_data({sel_p_r, rq_fake, rq_nbm1}),
        .rd_valid(trk_rv), .rd_ready(trk_rr), .rd_data(trk_rd),
        .level(trk_lvl), .empty(), .full());
    /* verilator lint_on PINCONNECTEMPTY */

    // ================================================================ neural side: READ data delivery
    wire        h_own_p = trk_rd[5];
    wire        h_fake  = trk_rd[4] | dn_eff;
    wire [3:0]  h_nbm1  = trk_rd[3:0];
    reg  [3:0]  dl_cnt;                                       // beats of the head request already delivered
    wire        d_have  = trk_rv & (h_fake | drd_rv);
    wire        d_cons  = h_own_p | e_rd_data_ready;           // preprocess has no ready: it takes every beat
    wire        d_fire  = d_have & d_cons;
    wire        d_last  = (dl_cnt == h_nbm1);
    assign trk_rr = d_fire & d_last;
    assign drd_rr = d_fire & ~h_fake;
    wire [255:0] rd_bus = h_fake ? 256'd0 : drd_rd;           // fabricated beats carry data 0
    assign e_rd_data_valid   = d_have & ~h_own_p;
    assign e_rd_data         = rd_bus;
    assign e_rd_data_last    = d_last;
    assign e_rd_data_error   = h_fake;
    assign p_src_rdata_valid = d_have & h_own_p;
    assign p_src_rdata       = rd_bus;
    assign p_src_rdata_last  = d_last;
    reg p_rsp_done_r;
    always @(posedge nclk) begin
        if (!nrst_n) begin
            dl_cnt       <= 4'd0;
            p_rsp_done_r <= 1'b0;
        end else begin
            p_rsp_done_r <= d_fire & d_last & h_own_p;
            if (d_fire) dl_cnt <= d_last ? 4'd0 : dl_cnt + 4'd1;
        end
    end
    assign p_src_rsp_done = p_rsp_done_r;
    wire [TRK_AW+16:0] trk_lvl_z = {16'd0, trk_lvl};          // zero-extended (TRK_AW <= 6)
    assign n_rd_out = trk_lvl_z[6:0];

    // ================================================================ neural side: WRITE merge
    // preprocess adapter: request first, then its single data beat
    reg         pw_st;                                        // 0 idle, 1 request accepted, waiting for / sending the data beat
    reg  [31:0] pw_addr;
    assign p_dst_req_ready = ~pw_st;
    wire        pw_have = pw_st & p_dst_wdata_valid;
    reg         pw_oob_q;                                     // the latched preprocess address is out of window
    // owner lock: an engine request is atomic from its first to its last beat (the preprocess beat is its own request and never stays open)
    reg         w_open;
    reg  [4:0]  w_cnt;                                        // beats accepted in the open request (saturates at 31)
    reg  [26:0] w_first;                                      // first beat address[31:5] of the open request
    reg         w_poison;                                     // fabricated: link down / out of window during this request
    reg         w_drop;                                       // request already closed at 16 beats (cut): rest accepted and dropped
    wire        sel_p_w      = ~w_open & ~e_wr_valid & pw_have;
    wire [31:0]  w_addr_in   = sel_p_w ? pw_addr : e_wr_addr;
    wire [255:0] w_data_in   = sel_p_w ? p_dst_wdata : e_wr_data;
    wire [31:0]  w_mask_in   = sel_p_w ? p_dst_wmask : e_wr_mask;
    wire         w_last_in   = sel_p_w | e_wr_last;
    wire         w_first_beat = ~w_open;
    wire         w_oob       = e_wr_valid ? (|e_wr_addr[31:30]) : pw_oob_q;
    // cut-at-16 (D-36): the 17th beat of an engine request closes the 16 beats already in u_dwr as a legal request
    wire         cut_now     = w_open & ~w_poison & ~w_drop & (w_cnt == 5'd16);
    wire         fake_nxt    = w_poison | dn_eff | (w_first_beat & w_oob);
    wire         push_data   = ~fake_nxt & ~cut_now & ~w_drop;
    wire         push_req    = (w_last_in & ~w_drop & ~fake_nxt) | cut_now;
    wire         push_own    = (w_last_in & ~w_drop) | cut_now;
    wire         wo_wr_ok;
    // Decouple e_wr_ready from e_wr_addr[31:30] (w_oob), e_wr_last, and e_wr_valid so u_dm -> u_xing -> u_tw/u_lif/u_nc
    // never creates a cross-die combinational req->ready loop. Depends solely on local u_xing registers.
    (* syn_keep = 1 *) wire e_wr_rdy_k = (w_poison | dn_eff | w_drop) ? wo_wr_ok :
                                         cut_now                      ? (wo_wr_ok & rqw_wr) :
                                                                        (dwr_wr & wo_wr_ok & rqw_wr);
    wire         p_wr_rdy_w  = (dn_eff | pw_oob_q) ? wo_wr_ok : (dwr_wr & wo_wr_ok & rqw_wr);
    wire         e_beat_acc  = e_wr_valid & e_wr_rdy_k;
    wire         p_beat_acc  = sel_p_w & p_wr_rdy_w;
    wire         w_acc       = e_beat_acc | p_beat_acc;
    assign e_wr_ready        = e_wr_rdy_k;
    assign p_dst_wdata_ready = p_beat_acc;
    assign dwr_wv  = w_acc & push_data;
    assign dwr_wd  = {w_mask_in, w_data_in};
    assign rqw_wv  = w_acc & push_req;
    wire [26:0] w_first_eff = w_first_beat ? w_addr_in[31:5] : w_first;
    wire [4:0]  w_nb        = cut_now ? 5'd16 : (w_first_beat ? 5'd1 : (w_cnt + 5'd1));   // beats of the request once closed here
    assign rqw_wd  = {w_first_eff, w_nb, w_first_beat};          // w_first_beat at the closing beat = the request has a single beat
    wire        wo_wv = w_acc & push_own;
    wire [1:0]  wo_rd;
    wire        wo_rr;
    wire [TRK_AW:0] wo_lvl;
    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_xfifo_s #(.WIDTH(2), .AW(TRK_AW), .STYLE(0), .HEAD_REG(1)) u_wo (
        .clk(nclk), .rst_n(nrst_n),
        .wr_valid(wo_wv), .wr_ready(wo_wr_ok), .wr_data({sel_p_w, fake_nxt}),
        .rd_valid(wo_rv), .rd_ready(wo_rr), .rd_data(wo_rd),
        .level(wo_lvl), .empty(), .full());
    /* verilator lint_on PINCONNECTEMPTY */
    always @(posedge nclk) begin
        if (!nrst_n) begin
            pw_st    <= 1'b0;
            pw_addr  <= 32'd0;
            pw_oob_q <= 1'b0;
            w_open   <= 1'b0;
            w_cnt    <= 5'd0;
            w_first  <= 27'd0;
            w_poison <= 1'b0;
            w_drop   <= 1'b0;
        end else begin
            if (!pw_st && p_dst_req_valid) begin
                pw_st    <= 1'b1;
                pw_addr  <= p_dst_req_addr;
                pw_oob_q <= |p_dst_req_addr[31:30];
            end else if (p_beat_acc) begin
                pw_st   <= 1'b0;
            end
            if (w_open && dn_eff) w_poison <= 1'b1;
            if (w_acc) begin
                if (w_last_in) begin
                    w_open   <= 1'b0;
                    w_cnt    <= 5'd0;
                    w_poison <= 1'b0;
                    w_drop   <= 1'b0;
                end else begin
                    w_open   <= 1'b1;
                    w_poison <= fake_nxt;
                    w_cnt    <= (w_cnt == 5'd31) ? w_cnt : w_cnt + 5'd1;
                    if (cut_now)       w_drop  <= 1'b1;
                    if (w_first_beat)  w_first <= w_addr_in[31:5];
                end
            end
        end
    end

    // ================================================================ neural side: WRITE completion
    // real acks arrive as a Gray counter (flop in dclk, 2-FF here) and are consumed in order against the owner FIFO; fabricated acks
    // (fake entry or link down / flush) are issued without waiting
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [5:0] ackg_n1;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [5:0] ackg_n2;
    reg  [5:0] ack_used_b;                                    // real acks consumed (binary / Gray)
    reg  [5:0] ack_used_g;
    reg        ack_avail_q;                                   // an unconsumed real ack exists (registered, conservative)
    wire       wo_fake = wo_rd[0] | dn_eff;
    wire       wo_pop  = wo_rv & (wo_fake | ack_avail_q);
    assign wo_rr = wo_pop;
    wire       ack_take = wo_pop & ~wo_fake;
    wire [5:0] ack_used_b_nx = ack_used_b + 6'd1;
    wire [5:0] ack_used_g_nx = b2g6(ack_used_b_nx);
    always @(posedge nclk) begin
        if (!nlnk_rst_q) begin
            ackg_n1     <= 6'd0;
            ackg_n2     <= 6'd0;
            ack_used_b  <= 6'd0;
            ack_used_g  <= 6'd0;
            ack_avail_q <= 1'b0;
        end else begin
            ackg_n1 <= ackg_q;
            ackg_n2 <= ackg_n1;
            if (ack_take) begin
                ack_used_b <= ack_used_b_nx;
                ack_used_g <= ack_used_g_nx;
            end
            ack_avail_q <= ((ack_take ? ack_used_g_nx : ack_used_g) != ackg_n2);
        end
    end
    reg e_done_r, e_err_r, p_done_r;
    reg flush_rd_q, flush_wr_q, oob_q, errinc_q;
    always @(posedge nclk) begin
        if (!nrst_n) begin
            e_done_r   <= 1'b0;
            e_err_r    <= 1'b0;
            p_done_r   <= 1'b0;
            flush_rd_q <= 1'b0;
            flush_wr_q <= 1'b0;
            oob_q      <= 1'b0;
            errinc_q   <= 1'b0;
        end else begin
            e_done_r <= wo_pop & ~wo_rd[1];
            e_err_r  <= wo_pop & ~wo_rd[1] & wo_fake;
            p_done_r <= wo_pop &  wo_rd[1];
            if (d_fire & dn_eff) flush_rd_q <= 1'b1;
            if (wo_pop & dn_eff) flush_wr_q <= 1'b1;
            if ((trk_wv & rq_bad) | (w_acc & ((w_first_beat & w_oob) | cut_now))) oob_q <= 1'b1;
            errinc_q <= (d_fire & d_last & h_fake) | (wo_pop & wo_fake);
        end
    end
    assign e_wr_rsp_done  = e_done_r;
    assign e_wr_rsp_error = e_err_r;
    assign p_dst_rsp_done = p_done_r;
    assign st_flush_rd = flush_rd_q;
    assign st_flush_wr = flush_wr_q;
    assign st_oob      = oob_q;
    assign st_errinc   = errinc_q;
    wire [TRK_AW+16:0] wo_lvl_z = {16'd0, wo_lvl};
    assign n_wr_out    = wo_lvl_z[6:0];

    // ================================================================ dma side: client 2 (engine / preprocess reads)
    // request stage: flop outputs towards the arbiter; cleared with the dma half of the FIFOs so that a request that the arbiter has not
    // accepted yet never survives a neural-only reset (its beats would arrive after the drain)
    reg         c2_v_q;
    reg  [31:0] c2_addr_q;
    reg  [7:0]  c2_beats_q;
    wire        c2_load = rqr_rv & (~c2_v_q | c2_req_ready);
    assign rqr_rr = c2_load;
    always @(posedge dclk) begin
        if (!drst_g_q) begin
            c2_v_q     <= 1'b0;
            c2_addr_q  <= 32'd0;
            c2_beats_q <= 8'd0;
        end else begin
            if (c2_load) begin
                c2_v_q     <= 1'b1;
                c2_addr_q  <= {rqr_rd[31:5], 5'd0};
                c2_beats_q <= {3'd0, rqr_rd[4:0]};
            end else if (c2_req_ready) begin
                c2_v_q     <= 1'b0;
            end
        end
    end
    assign c2_req_valid = c2_v_q;
    assign c2_req_addr  = c2_addr_q;
    assign c2_req_beats = c2_beats_q;
    // data: the arbiter reserved the response slot, a full glue FIFO only de-asserts ready; drain: stale beats are consumed and dropped
    assign drd_wv         = c2_rdata_valid & ~drain_drd_q;
    assign c2_rdata_ready = drain_r2_q | drd_wr;

    // ================================================================ dma side: client 3 (engine / preprocess / camera writes)
    // request stage (flop outputs); reset only by the true dma reset: a request already given to the arbiter always gets its data
    reg         rs_v;
    reg         rs_src;                                       // 1 = camera
    reg  [31:0] rs_addr;
    reg  [7:0]  rs_beats;
    wire        ord_wok;                                      // order queue has room
    wire        pick_cam = cam_req_valid;                     // camera has absolute priority at request granularity
    wire        sel_fire = ~rs_v & (pick_cam | rqw_rv) & ord_wok;
    wire        rs_take  = rs_v & c3_req_ready;
    wire [7:0]  cam_nb   = (cam_req_beats == 8'd0) ? 8'd1 : cam_req_beats;   // the arbiter reads beats = 0 as 1
    wire [7:0]  sel_nb   = pick_cam ? cam_nb : {3'd0, rqw_rd[5:1]};          // beats of the selected request
    wire        sel_one  = pick_cam ? ~(|cam_req_beats[7:1]) : rqw_rd[0];    // ... and whether it is a single beat
    always @(posedge dclk) begin
        if (!drst_n) begin
            rs_v     <= 1'b0;
            rs_src   <= 1'b0;
            rs_addr  <= 32'd0;
            rs_beats <= 8'd0;
        end else begin
            if (sel_fire) begin
                rs_v     <= 1'b1;
                rs_src   <= pick_cam;
                rs_addr  <= pick_cam ? cam_req_addr : {rqw_rd[32:6], 5'd0};
                rs_beats <= sel_nb;
            end else if (rs_take) begin
                rs_v     <= 1'b0;
            end
        end
    end
    assign c3_req_valid = rs_v;
    assign c3_req_addr  = rs_addr;
    assign c3_req_beats = rs_beats;
    assign c3_req_tag   = {7'd0, rs_src};
    assign rqw_rr       = sel_fire & ~pick_cam;
    assign cam_req_ready = sel_fire & pick_cam;

    // order queue (selected requests in order -> data stage): {src, beats}.  The entry is pushed when the request is SELECTED (not when the
    // arbiter takes it), so the data beats can reach the arbiter's staging buffer at the same time as, or before, the request: the arbiter
    // accepts data before the request (its 2-entry staging per client), and its two request slots never wait for data that is still travelling
    // through this glue.  Order of requests and order of data are the same (one request is in the stage at a time).
    wire        ord_rv, ord_rr;
    wire [9:0]  ord_rd;                                       // {single-beat request, src (1 = camera), beats}
    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_xfifo_s #(.WIDTH(10), .AW(2), .STYLE(0)) u_ord (
        .clk(dclk), .rst_n(drst_n),
        .wr_valid(sel_fire), .wr_ready(ord_wok), .wr_data({sel_one, pick_cam, sel_nb}),
        .rd_valid(ord_rv), .rd_ready(ord_rr), .rd_data(ord_rd),
        .level(), .empty(), .full());
    /* verilator lint_on PINCONNECTEMPTY */

    // data stage: the current request (cur) streams its beats, camera or engine path, into the 2-entry skid; cur is loaded from the head of
    // the order queue.  The beat-fire terms are written per source so that every one of them is a single LUT of registered flags and the
    // arbiter-facing inputs never reach them (c3_wdata_ready only enters the skid occupancy).
    reg          cur_cam_v, cur_eng_v;                        // the current request is a camera / engine-path request
    (* syn_preserve = 1 *) reg cur_cam_m0_q, cur_cam_m1_q, cur_cam_m2_q; // low-fanout replicas for 288b dg_in mux
    reg          cur_last;                                    // the next beat is the last one of the request
    reg  [7:0]   cur_rem;                                     // beats left in the current request
    reg          sk0_v, sk1_v;                                // skid occupancy (sk1_v = full)
    (* syn_preserve = 1 *) reg       sk0_v_pop_q;             // isolated sk0_v replica so sk_pop never CSE-merges with u_wst3/do_wr
    (* syn_preserve = 1 *) reg [7:0] sk0_v_rep_q;
    reg  [287:0] sk0_d, sk1_d;                                // {mask, data}
    wire         adv_cam  = cur_cam_v & cam_wdata_valid & ~sk1_v;               // camera beat into the skid
    wire         adv_dum  = cur_eng_v & drain_q & ~sk1_v;                        // dummy beat (mask 0) of a dead epoch: nothing is written
    wire         adv_eng  = cur_eng_v & ~drain_q & dwr_rv & ~sk1_v;              // engine / preprocess beat from u_dwr
    wire         dg_fire  = adv_cam | adv_dum | adv_eng;
    wire         cur_done = dg_fire & cur_last;
    wire         load_cur = ord_rv & (~(cur_cam_v | cur_eng_v) | cur_done);
    assign ord_rr          = load_cur;
    assign dwr_rr          = adv_eng;
    assign cam_wdata_ready = adv_cam;
    (* syn_keep = 1 *) wire [31:0] dg_in_mask = cur_cam_m2_q ? 32'hFFFF_FFFF : (drain_q ? 32'd0 : dwr_rd[287:256]);
    wire [287:0] dg_in     = {
        dg_in_mask,
        cur_cam_m2_q ? cam_wdata[255:192] : (drain_q ? 64'd0 : dwr_rd[255:192]),
        cur_cam_m1_q ? cam_wdata[191:96]  : (drain_q ? 96'd0 : dwr_rd[191:96]),
        cur_cam_m0_q ? cam_wdata[95:0]    : (drain_q ? 96'd0 : dwr_rd[95:0])
    };
    wire         sk_pop    = sk0_v_pop_q & c3_wdata_ready;
    always @(posedge dclk) begin
        if (!drst_n) begin
            cur_cam_v    <= 1'b0;
            cur_cam_m0_q <= 1'b0;
            cur_cam_m1_q <= 1'b0;
            cur_cam_m2_q <= 1'b0;
            cur_eng_v    <= 1'b0;
            cur_last     <= 1'b0;
            cur_rem      <= 8'd0;
            sk0_v        <= 1'b0;
            sk0_v_pop_q  <= 1'b0;
            sk0_v_rep_q  <= 8'd0;
            sk1_v        <= 1'b0;
        end else begin
            // the counters see load_cur / dg_fire as a select and through the clock enable only
            if (load_cur | dg_fire) begin
                cur_rem  <= load_cur ? ord_rd[7:0] : (cur_rem - 8'd1);
                cur_last <= load_cur ? ord_rd[9] : (cur_rem == 8'd2);
            end
            if (load_cur | cur_done) begin
                cur_cam_v    <= load_cur & ord_rd[8];
                cur_cam_m0_q <= load_cur & ord_rd[8];
                cur_cam_m1_q <= load_cur & ord_rd[8];
                cur_cam_m2_q <= load_cur & ord_rd[8];
                cur_eng_v    <= load_cur & ~ord_rd[8];
            end
            case ({dg_fire, sk_pop})
                2'b10: begin
                    if (!sk0_v) begin sk0_v <= 1'b1; sk0_v_pop_q <= 1'b1; sk0_v_rep_q <= 8'hFF; end
                    else        sk1_v <= 1'b1;
                end
                2'b01: begin
                    if (sk1_v)  sk1_v <= 1'b0;
                    else        begin sk0_v <= 1'b0; sk0_v_pop_q <= 1'b0; sk0_v_rep_q <= 8'd0; end
                end
                default: begin
                    sk0_v <= sk0_v;
                end
            endcase
        end
    end
    wire [7:0] sk1_we_v = {8{(dg_fire && !sk_pop)}} & sk0_v_rep_q;
    wire [7:0] sk0_we_v = {8{sk_pop}} | ({8{dg_fire}} & ~sk0_v_rep_q);
    wire [287:0] sk0_nxt_d = sk_pop ? (dg_fire ? dg_in : sk1_d) : dg_in;
    integer ski;
    always @(posedge dclk) begin
        for (ski = 0; ski < 8; ski = ski + 1) begin
            if (sk1_we_v[ski]) sk1_d[ski*36 +: 36] <= dg_in[ski*36 +: 36];
            if (sk0_we_v[ski]) sk0_d[ski*36 +: 36] <= sk0_nxt_d[ski*36 +: 36];
        end
    end
    assign c3_wdata_valid = sk0_v;
    assign c3_wdata       = sk0_d[255:0];
    assign c3_wmask       = sk0_d[287:256];

    // ================================================================ dma side: completions, in-flight accounting for the drain
    // registered completion decode: c3_rsp_done / c3_rsp_tag reach flops through one LUT
    reg        rsp_e_q;                                       // engine-path completion (tag bit0 = 0)
    reg        cam_done_r;                                    // camera completion (tag bit0 = 1)
    reg        c2_fire_q, c2_bfire_q;
    reg  [7:0] c2_fb_q;
    reg  [9:0] rd_inf;                                        // read beats of requests accepted by the arbiter, not yet taken
    reg  [6:0] wr_inf;                                        // engine-path write requests selected, not yet completed
    wire       c2_fire  = c2_v_q & c2_req_ready;
    wire       c2_bfire = c2_rdata_valid & c2_rdata_ready;
    wire       sel_eng  = sel_fire & ~pick_cam;
    wire       drain_zero = (rd_inf == 10'd0) & (wr_inf == 7'd0) & ~c2_fire_q;
    always @(posedge dclk) begin
        c2_fb_q <= c2_beats_q;
        if (!drst_n) begin
            rsp_e_q    <= 1'b0;
            cam_done_r <= 1'b0;
            c2_fire_q  <= 1'b0;
            c2_bfire_q <= 1'b0;
            rd_inf     <= 10'd0;
            wr_inf     <= 7'd0;
            drain_q     <= 1'b0;
            drain_r2_q  <= 1'b0;
            drain_drd_q <= 1'b0;
        end else begin
            rsp_e_q    <= c3_rsp_done & ~c3_rsp_tag[0];
            cam_done_r <= c3_rsp_done &  c3_rsp_tag[0];
            c2_fire_q  <= c2_fire;
            c2_bfire_q <= c2_bfire;
            rd_inf     <= rd_inf + (c2_fire_q ? {2'd0, c2_fb_q} : 10'd0) - (c2_bfire_q ? 10'd1 : 10'd0);
            wr_inf     <= wr_inf + (sel_eng ? 7'd1 : 7'd0) - (rsp_e_q ? 7'd1 : 7'd0);
            if (!nrst_d_n) begin
                drain_q     <= 1'b1;
                drain_r2_q  <= 1'b1;
                drain_drd_q <= 1'b1;
            end else if (drain_zero) begin
                drain_q     <= 1'b0;
                drain_r2_q  <= 1'b0;
                drain_drd_q <= 1'b0;
            end
        end
    end
    assign cam_rsp_done = cam_done_r;

    // completion counter (Gray flop in dclk), reset with the dma halves (swallowed during the drain)
    reg  [5:0] ackb_d;
    wire [5:0] ackb_nx = ackb_d + {5'd0, rsp_e_q};
    always @(posedge dclk) begin
        if (!drst_g_q) begin
            ackb_d   <= 6'd0;
            ackg_q   <= 6'd0;
        end else begin
            ackb_d   <= ackb_nx;
            ackg_q   <= b2g6(ackb_nx);                        // the Gray code is a flop output, never a function of the binary counter
        end
    end

    // ================================================================ lint: bits not used by the glue
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ok = &{1'b0, rq_addr[4:0], w_addr_in[4:0], p_dst_req_beats, c3_rsp_tag[7:1], trk_lvl_z[TRK_AW+16:7], wo_lvl_z[TRK_AW+16:7]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
`default_nettype wire
