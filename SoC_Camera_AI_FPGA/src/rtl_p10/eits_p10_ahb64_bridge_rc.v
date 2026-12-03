// eits_p10_ahb64_bridge_rc - read-combining AHB-Lite 64-bit slave -> DDR arbiter client 4, with the ddr_hclk (50 MHz) ->
// dma_clk (100 MHz) clock-domain crossing (P10 contract S3.6, D-20, S2.6 row 4).
//
// Same ports, AHB behaviour and crossing as eits_p10_ahb64_bridge (lane D) plus two quasi-static controls and the
// read-combining line buffer that turns eight sequential 32-bit reads of one 256-bit DDR beat into ONE native read:
//
//   * AHB side (hclk): HSIZE word / dword, aligned, HTRANS NONSEQ / SEQ, any HBURST; byte / halfword / larger / misaligned
//     accesses get the two-cycle AHB ERROR and never reach the DDR; full AHB-Lite pipelining (the next address phase is
//     accepted in the last response cycle); 32-bit data on hrdata[31:0] for haddr[2] = 0 and on hrdata[63:32] for
//     haddr[2] = 1; writes use the byte lanes the same way and the native byte mask selects exactly the addressed bytes;
//     a transfer not answered within TIMEOUT hclk is completed with ERROR (its late response is then outstanding and every
//     new transfer fails fast with ERROR until it is gone); ERROR while the DDR side is in reset.
//   * Crossing (one transaction at a time, four-phase level handshake, bundles held stable; names fixed for the SDC / audit):
//       hclk -> dclk: req_lvl (u_req_sync), h_rst_q (u_hrst_sync), bundle b_addr / b_wr / b_dw / b_wdata / b_wide / b_line / b_lanes (stable through capture)
//       dclk -> hclk: ack_lvl (u_ack_sync), d_rst_q (u_drst_sync), read data bundle = the head of the arbiter client-4 response
//                     FIFO (stable while ack_lvl = 1 because rdata_ready stays 0 until the hclk side dropped req_lvl)
//     Every level goes through the 2-FF eits_p10_cdc_sync.  Each side can be reset on its own: the other side sees a stretched
//     reset level, retires/discards the old transaction, and echoes reset. Each reset handshake returns to zero before new traffic.
//
// Read combining (rc_en = 1, the default of the register DDRX_CTRL[2]).  hclk keeps the 256-bit beat of the last read in `line`.
// A read HITS (answered from `line`, no DDR access, 2 hclk) only if ALL of the following hold:
//   (a) it addresses the same 256-bit beat as the previous read;  (b) haddr == previous read address + 4 (sequential streaming);
//   (c) age <= AGE_LIMIT (64) hclk since the line was filled;       (d) no write and no error since (writes invalidate).
// Any other read is a miss: a fresh fetch through the CDC.  Hence a polling loop on one word, a status flag written by the
// engine, a wrapped ring address or a jump never gets stale data, and data served from the line is never older than 64 hclk.
// `line` always holds the beat of the previous read address (a_addr) while ln_v = 1, so (a) given (b) is a_addr[4:2] != 7.
// rc_en = 0 disables every hit and every prefetch (the bridge then behaves like eits_p10_ahb64_bridge, plus one hclk per read).
//
// Next-beat prefetch (rd_ahead = 1, DDRX_CTRL[0], default 0; needs rc_en = 1).  After a SEQUENTIAL read (rule (b)) has been answered
// and the link is free, the bridge requests the next beat in the background.  The beat is NOT copied: it stays in the arbiter
// client-4 response FIFO (rdata_ready = 0) with the request handshake held open (pf_act), so the line is not disturbed.
//   - the CPU reads word 0 of that beat (sequential, crossing the beat boundary): the beat is taken into `line` (3 hclk, or the
//     remaining fetch time if it has not arrived yet) provided it is not older than AGE_LIMIT hclk (pf_age, counted from its arrival);
//   - any other access (write, jump, too old) discards it first (request dropped, the dclk side pops the beat).
// A prefetched beat is never served after a write and never older than the age limit.
//
// dclk side: arbiter client 4, one request in flight (req_beats = 1).  A read raises ack_lvl as soon as the beat is at the FIFO head
// (rdata_valid), pops it (one rdata_ready cycle) after the hclk side dropped req_lvl and waits for the rsp_done of that pop before
// accepting the next request; a write raises ack_lvl on rsp_done (command and data accepted by the IP) as in the lane-D bridge.
module eits_p10_ahb64_bridge_rc #(
    parameter [15:0] TIMEOUT     = 16'd1024,   // hclk cycles
    parameter [3:0]  RST_STRETCH = 4'd8,       // cycles a reset level is held after release
    parameter [4:0]  QUIET       = 5'd24,      // dclk cycles the DDR side ignores requests after its reset
    parameter [6:0]  AGE_LIMIT   = 7'd64       // read-combining hit rule (c): maximum age of the line / prefetched beat in hclk cycles
) (
    // ---------------- AHB-Lite slave (hclk)
    input  wire         hclk,
    input  wire         hresetn,
    input  wire         hsel,
    input  wire [31:0]  haddr,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [1:0]   htrans,         // only htrans[1] (NONSEQ / SEQ vs IDLE / BUSY) matters
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire         hwrite,
    input  wire [2:0]   hsize,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [2:0]   hburst,
    input  wire [3:0]   hprot,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [63:0]  hwdata,
    output wire [63:0]  hrdata,
    output wire         hready,
    output wire         hresp,

    // ---------------- read-combining controls (levels in the hclk domain: the hub synchronises DDRX_CTRL[2] / [0])
    input  wire         rc_en,          // 1: sequential reads of one beat are served from the line buffer
    input  wire         rd_ahead,       // 1: next-beat prefetch after sequential reads (needs rc_en)

    // ---------------- DDR arbiter client 4 (dclk = dma_clk)
    input  wire         dclk,
    input  wire         drst_n,
    output reg          req_valid,
    input  wire         req_ready,
    output wire         req_write,
    output wire [31:0]  req_addr,
    output wire [7:0]   req_beats,
    output wire [7:0]   req_tag,
    input  wire         rdata_valid,
    output reg          rdata_ready,
    input  wire [255:0] rdata,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire         rdata_last,
    input  wire [7:0]   rdata_tag,
    input  wire [7:0]   rsp_tag,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire         rsp_done,
    output reg          wdata_valid,
    input  wire         wdata_ready,
    output wire [255:0] wdata,
    output wire [31:0]  wmask
);
    // ================================================================ hclk domain
    localparam [2:0] H_IDLE = 3'd0, H_LAUNCH = 3'd1, H_WAIT = 3'd2, H_RESP = 3'd3, H_PFTAKE = 3'd4, H_ERR1 = 3'd5, H_ERR2 = 3'd6;
    localparam [6:0] AGE_SAT = AGE_LIMIT + 7'd1;               // the age counters stop here: expired

    // Only the private CHW scratch allocated by main_p10.c is bufferable.
    // RV32 explicitly reads this bridge after each CHW fragment, before any
    // sink, software publication, or MMIO ACK. Other masters do not own it.
    localparam [2:0] H_WC_SEAL = 3'd7;
    wire chw_address = haddr[31:20] == 12'h30f;
    wire chw_word = chw_address && hwrite && hsize == 3'b010;
    reg [26:0] wc_tag;
    reg [7:0] wc_mask;
    // Coalesce CHW words directly into CDC request bundle b_line (frozen while req_lvl = 1).
    reg [255:0] b_line;
    reg wc_dp;
    reg [2:0] wc_lane;
    reg wc_drain, wc_resume, wc_next_post, wc_poison;
    wire [7:0] lane_mask = 8'b1 << haddr[4:2];
    wire same_wc_line = wc_tag == haddr[31:5];
    // The lane address was accepted on the preceding edge; HWDATA is in the data phase now.
    genvar wc_word;
    generate for (wc_word = 0; wc_word < 8; wc_word = wc_word + 1) begin : g_pack_word
        always @(posedge hclk)
            if (wc_dp && wc_lane == wc_word[2:0])
                b_line[wc_word * 32 +: 32] <= (wc_word % 2) ? hwdata[63:32] : hwdata[31:0];
    end endgenerate
    reg  [2:0]  hs;
    reg         hready_r, hresp_r;
    reg  [63:0] hrdata_r;
    reg  [31:0] a_addr;                     // address of the transfer in its data phase / of the previous transfer
    reg         a_wr, a_dw;
    reg         req_lvl, abandon, ab_wait;
    reg  [15:0] to_cnt;
    // request bundle (stable while req_lvl = 1)
    reg  [31:0] b_addr;
    reg         b_wr, b_dw;
    reg  [63:0] b_wdata;
    // reset level towards the DDR side
    reg  [3:0]  h_str;
    reg         h_rst_q = 1'b0;
    // read-combining state
    reg  [255:0] line;                      // beat of the previous read (no reset: only observed while ln_v = 1)
    reg          ln_v;                      // line holds the beat of a_addr: set by an accepted legal read, cleared by write / error / DDR reset
    reg  [6:0]   age;                       // hclk cycles since the line was filled (stops at AGE_SAT)
    reg          seq_trig;                  // the last read was sequential: a prefetch may follow
    reg          pf_act;                    // a prefetch request is out: its beat is (or will be) held at the dclk side
    reg  [6:0]   pf_age;                    // hclk cycles since the prefetched beat arrived (ack seen)
    reg          d_hit, d_take;             // decision registered at the address phase (keeps the AHB input paths short): answer from the line / take the prefetched beat

    wire        ack_s;                      // synchronized ack_lvl
    wire        d_rst_s;                    // synchronized DDR-side reset level
    reg         ack_lvl;
    // Four-phase reset acknowledgments prevent recycling a bundle if the other
    // clock stops long enough to miss a finite reset stretch. Each echo means
    // the receiver has seen reset and retired/discarded the preceding request.
    // At FPGA configuration there is no request. A functional reset must
    // never truncate an echo or restart an already returning handshake.
    reg h_reset_ack_d = 1'b0, d_reset_ack_h = 1'b0;
    reg h_reset_return = 1'b0, d_reset_return = 1'b0;
    wire h_reset_ack_s, d_reset_ack_ds;
    reg  [3:0]  d_str;
    reg         d_rst_q = 1'b0;

    always @(posedge hclk) begin
        if (!hresetn) h_str <= RST_STRETCH;
        else if (h_str != 0) h_str <= h_str - 1'b1;
        if (h_rst_q) begin
            if (hresetn && h_str == 0 && h_reset_ack_s) begin
                h_rst_q <= 1'b0;
                h_reset_return <= 1'b1;
            end
        end else if (h_reset_return) begin
            if (!h_reset_ack_s) h_reset_return <= 1'b0;
        end else if (!hresetn) h_rst_q <= 1'b1;
    end

    wire acc       = hsel & htrans[1] & hready_r;
    wire legal     = ((hsize == 3'b010) && (haddr[1:0] == 2'b00)) ||
                     ((hsize == 3'b011) && (haddr[2:0] == 3'b000));
    wire link_dn   = d_rst_s;
    // ~h_rst_q: never launch (a transfer or a prefetch) while the reset level
    // towards the DDR side is still asserted, so a pre-reset acknowledge can
    // never complete the new transfer.
    wire link_free = ~ack_s & ~req_lvl & ~abandon & ~h_rst_q & ~h_reset_return & ~h_reset_ack_s;

    // ---------------- read-combining decisions at the address phase (hclk, registered state + haddr)
    wire [29:0] a_nxt   = a_addr[31:2] + 30'd1;                 // previous read address + 4
    wire        is_seq  = ln_v & (haddr[31:2] == a_nxt);        // rule (b); ln_v: the line holds the beat of a_addr
    wire        same_bt = (a_addr[4:2] != 3'd7);                // rule (a) given (b): the next word is still in the same beat
    wire        age_ok  = (age <= AGE_LIMIT);                   // rule (c)
    wire        rd_ok   = rc_en & ~hwrite & legal & ~abandon & ~link_dn;
    wire        rd_hit  = rd_ok & is_seq & same_bt & age_ok;    // rule (d) is ln_v: every write / error clears it
    wire        pf_match = rd_ok & is_seq & ~same_bt & pf_act;  // word 0 of the prefetched beat

    // prefetch launch (evaluated in H_RESP, where the AHB side cannot accept an address phase)
    wire        pf_go   = rd_ahead & rc_en & seq_trig & ln_v & ~pf_act & link_free & ~link_dn & (a_addr[29:5] != 25'h1FFFFFF);

    // ---------------- lane selection of the line (hclk)
    reg  [63:0] dw_sel;
    always @(*) begin
        case (a_addr[4:3])
            2'd0:    dw_sel = line[63:0];
            2'd1:    dw_sel = line[127:64];
            2'd2:    dw_sel = line[191:128];
            default: dw_sel = line[255:192];
        endcase
    end
    wire [31:0] w_sel  = a_addr[2] ? dw_sel[63:32] : dw_sel[31:0];
    wire [63:0] lane_o = a_dw ? dw_sel : (a_addr[2] ? {w_sel, 32'd0} : {32'd0, w_sel});

    always @(posedge hclk) begin
        if (!hresetn) begin
            wc_mask <= 8'b0;
            wc_dp <= 1'b0;
            wc_drain <= 1'b0;
            wc_resume <= 1'b0;
            wc_next_post <= 1'b0;
            wc_poison <= 1'b0;
            hs       <= H_IDLE;
            hready_r <= 1'b1;
            hresp_r  <= 1'b0;
            hrdata_r <= 64'd0;
            a_addr   <= 32'd0;
            a_wr     <= 1'b0;
            a_dw     <= 1'b0;
            req_lvl  <= 1'b0;
            abandon  <= 1'b0;
            ab_wait  <= 1'b0;
            to_cnt   <= 16'd0;
            ln_v     <= 1'b0;
            age      <= AGE_SAT;
            seq_trig <= 1'b0;
            pf_act   <= 1'b0;
            pf_age   <= 7'd0;
            d_hit    <= 1'b0;
            d_take   <= 1'b0;
        end else begin
            wc_dp <= 1'b0;
            if (hs == H_ERR1 && wc_drain) begin
                // Unknown native outcome after timeout; never resend the write.
                wc_mask <= 8'b0;
                wc_drain <= 1'b0;
                wc_resume <= 1'b0;
                wc_poison <= 1'b1;
            end
            // ---- ageing of the line and of the prefetched beat
            if (age != AGE_SAT) age <= age + 7'd1;
            if (pf_act && ack_s) begin
                if (pf_age != AGE_SAT) pf_age <= pf_age + 7'd1;
            end else begin
                pf_age <= 7'd0;
            end

            // ---- a timed-out request is abandoned: wait for its late response, then return the handshake to zero
            if (abandon) begin
                if (!ab_wait) begin
                    if (ack_s) begin req_lvl <= 1'b0; ab_wait <= 1'b1; end
                end else if (!ack_s) begin
                    abandon <= 1'b0; ab_wait <= 1'b0;
                end
            end

            case (hs)
                H_IDLE, H_ERR2: begin
                    hready_r <= 1'b1;
                    hresp_r  <= 1'b0;
                    hs       <= H_IDLE;
                    if (acc) begin
                        a_addr   <= haddr;
                        a_wr     <= hwrite;
                        a_dw     <= (hsize == 3'b011);
                        hready_r <= 1'b0;
                        if (!legal || link_dn || abandon || (wc_poison && chw_address)) begin
                            // The first explicit scratch read after a failed epoch gets ERROR.
                            if (!link_dn && !abandon && legal && chw_address && !hwrite)
                                wc_poison <= 1'b0;
                            hs       <= H_ERR1;
                            hresp_r  <= 1'b1;
                            ln_v     <= 1'b0;
                            seq_trig <= 1'b0;
                        end else if (chw_word && !pf_act && !req_lvl && (wc_mask == 0 || same_wc_line)) begin
                            wc_tag <= haddr[31:5];
                            wc_lane <= haddr[4:2];
                            wc_dp <= 1'b1;
                            wc_mask <= wc_mask | lane_mask;
                            ln_v <= 1'b0;
                            seq_trig <= 1'b0;
                            to_cnt <= 0;
                            if (&(wc_mask | lane_mask)) begin
                                wc_drain <= 1'b1;
                                wc_resume <= 1'b0;
                                hs <= H_WC_SEAL;
                            end else begin
                                hready_r <= 1'b1;
                            end
                        end else if (wc_mask != 0) begin
                            // The accepted address is saved in a_addr; the AHB
                            // master holds HWDATA while the old masked beat drains.
                            wc_drain <= 1'b1;
                            wc_resume <= 1'b1;
                            wc_next_post <= chw_word;
                            to_cnt <= 0;
                            ln_v <= 1'b0;
                            seq_trig <= 1'b0;
                            d_take <= 1'b0;
                            d_hit <= 1'b0;
                            hs <= H_LAUNCH;
                        end else if (hwrite) begin
                            hs       <= H_LAUNCH;
                            to_cnt   <= 16'd0;
                            ln_v     <= 1'b0;                 // rule (d): a write invalidates
                            seq_trig <= 1'b0;
                        end else begin
                            ln_v     <= 1'b1;                 // the line will hold (or already holds) the beat of this read
                            seq_trig <= is_seq;
                            hs       <= H_RESP;               // the hit / take / miss decision is taken from registers in H_RESP
                            d_hit    <= rd_hit;
                            d_take   <= pf_match;
                            to_cnt   <= 16'd0;
                        end
                    end
                end

                H_WC_SEAL: begin
                    // Capture final HWDATA now; launch only when the bundle is complete.
                    if (link_dn) begin
                        hs <= H_ERR1;
                        hresp_r <= 1'b1;
                    end else hs <= H_LAUNCH;
                end

                H_LAUNCH: begin
                    hready_r <= 1'b0;
                    hresp_r  <= 1'b0;
                    if (link_dn) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; ln_v <= 1'b0;
                    end else begin
                        if (pf_act && ack_s) begin           // a prefetched beat occupies the link: discard it
                            req_lvl <= 1'b0;
                            pf_act  <= 1'b0;
                        end
                        if (link_free) begin
                            req_lvl <= 1'b1;
                            hs      <= H_WAIT;
                            to_cnt  <= to_cnt + 16'd1;
                        end else if (to_cnt >= TIMEOUT) begin
                            hs <= H_ERR1; hresp_r <= 1'b1; ln_v <= 1'b0;
                            if (pf_act && !ack_s) begin      // a prefetch that never completes: its late response is outstanding
                                abandon <= 1'b1;
                                pf_act  <= 1'b0;
                            end
                        end else begin
                            to_cnt <= to_cnt + 16'd1;
                        end
                    end
                end

                H_WAIT: begin
                    hready_r <= 1'b0;
                    hresp_r  <= 1'b0;
                    if (link_dn) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; ln_v <= 1'b0;
                    end else if (ack_s) begin
                        req_lvl <= 1'b0;
                        if (wc_drain) begin
                            wc_mask <= 0;
                            wc_drain <= 1'b0;
                            wc_resume <= 1'b0;
                            if (!wc_resume) begin
                                hready_r <= 1'b1;
                                hs <= H_IDLE;
                            end else if (wc_next_post) begin
                                wc_tag <= a_addr[31:5];
                                wc_lane <= a_addr[4:2];
                                wc_dp <= 1'b1;
                                wc_mask <= 8'b1 << a_addr[4:2];
                                hready_r <= 1'b1;
                                hs <= H_IDLE;
                            end else begin
                                // All reads (including the firmware's release
                                // readback) miss after a flush.
                                ln_v <= !a_wr;
                                hs <= H_LAUNCH;
                            end
                        end else if (a_wr) begin
                            hready_r <= 1'b1;                 // write done
                            hs       <= H_IDLE;
                        end else begin
                            line  <= rdata;                   // the beat is held at the FIFO head until req_lvl is seen low
                            age   <= 7'd0;
                            d_hit <= 1'b1;
                            hs    <= H_RESP;
                        end
                    end else if (to_cnt >= TIMEOUT) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; abandon <= 1'b1; ln_v <= 1'b0;
                    end else begin
                        to_cnt <= to_cnt + 16'd1;
                    end
                end

                H_PFTAKE: begin                               // sequential read of word 0 of the prefetched beat
                    hready_r <= 1'b0;
                    hresp_r  <= 1'b0;
                    if (link_dn) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; ln_v <= 1'b0;
                    end else if (!pf_act) begin
                        hs <= H_LAUNCH;                       // the prefetch is gone (abandoned): normal miss
                    end else if (ack_s) begin
                        req_lvl <= 1'b0;
                        pf_act  <= 1'b0;
                        if (pf_age <= AGE_LIMIT) begin
                            line  <= rdata;
                            age   <= pf_age;
                            d_hit <= 1'b1;
                            hs    <= H_RESP;
                        end else begin
                            hs <= H_LAUNCH;                   // too old: refetch
                        end
                    end else if (to_cnt >= TIMEOUT) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; abandon <= 1'b1; pf_act <= 1'b0; ln_v <= 1'b0;
                    end else begin
                        to_cnt <= to_cnt + 16'd1;
                    end
                end

                H_RESP: begin                                 // answer a read from the line, or branch to the miss / take path
                    if (d_hit) begin
                        hrdata_r <= lane_o;
                        hready_r <= 1'b1;
                        hresp_r  <= 1'b0;
                        hs       <= H_IDLE;
                        if (pf_go) begin                      // background prefetch of the next beat
                            req_lvl  <= 1'b1;
                            pf_act   <= 1'b1;
                            seq_trig <= 1'b0;
                        end
                    end else begin
                        hready_r <= 1'b0;
                        hresp_r  <= 1'b0;
                        hs       <= d_take ? H_PFTAKE : H_LAUNCH;
                    end
                end

                H_ERR1: begin
                    hready_r <= 1'b1;
                    hresp_r  <= 1'b1;
                    hs       <= H_ERR2;
                end

                default: hs <= H_IDLE;
            endcase

            // ---- the DDR side restarted: drop everything, nothing may be replayed, no stale beat is kept
            if (link_dn) begin
                if (wc_mask != 0 || wc_drain) wc_poison <= 1'b1;
                wc_mask <= 0;
                wc_dp <= 1'b0;
                req_lvl  <= 1'b0;
                abandon  <= 1'b0;
                ab_wait  <= 1'b0;
                pf_act   <= 1'b0;
                ln_v     <= 1'b0;
                seq_trig <= 1'b0;
            end
        end
    end

    // Request bundle: loaded in the cycle req_lvl rises (the master holds hwdata for the whole data phase of a write; a prefetch is
    // a read of the beat after a_addr).  It has no reset on purpose: the DDR side only reads it while req_lvl is observed high, and a
    // reset of this side must not change it under a transaction the other side is copying.
    reg b_wide;
    reg [7:0] b_lanes;
    wire launch    = hresetn && (hs == H_LAUNCH) && !link_dn && link_free;
    wire launch_pf = hresetn && (hs == H_RESP) && d_hit && pf_go;
    always @(posedge hclk) begin
        if (launch) begin
            b_wide  <= wc_drain;
            if (wc_drain) begin
                b_lanes <= wc_mask;
            end
            b_addr  <= wc_drain ? {wc_tag, 5'd0} : a_addr;
            b_wr    <= wc_drain || a_wr;
            b_dw    <= a_dw;
            b_wdata <= hwdata;
        end else if (launch_pf) begin
            b_wide  <= 1'b0;
            b_addr  <= {a_addr[31:5] + 27'd1, 5'd0};
            b_wr    <= 1'b0;
            b_dw    <= 1'b0;
        end
    end

    assign hready = hready_r;
    assign hresp  = hresp_r;
    assign hrdata = hrdata_r;

    // ================================================================ crossings
    wire req_s, h_rst_ds;
    eits_p10_cdc_sync #(.W(1)) u_req_sync  (.clk(dclk), .d(req_lvl),  .q(req_s));
    eits_p10_cdc_sync #(.W(1)) u_hrst_sync (.clk(dclk), .d(h_rst_q),  .q(h_rst_ds));
    eits_p10_cdc_sync #(.W(1)) u_ack_sync  (.clk(hclk), .d(ack_lvl),  .q(ack_s));
    eits_p10_cdc_sync #(.W(1)) u_drst_sync (.clk(hclk), .d(d_rst_q),  .q(d_rst_s));

    eits_p10_cdc_sync #(.W(1)) u_hreset_ack_sync (.clk(hclk), .d(h_reset_ack_d), .q(h_reset_ack_s));
    eits_p10_cdc_sync #(.W(1)) u_dreset_ack_sync (.clk(dclk), .d(d_reset_ack_h), .q(d_reset_ack_ds));

    always @(posedge hclk) begin
        if (!d_rst_s) d_reset_ack_h <= 1'b0;
        else if (!req_lvl && !ack_s) d_reset_ack_h <= 1'b1;
    end

    // ================================================================ dclk domain
    localparam [2:0] D_IDLE = 3'd0, D_REQ = 3'd1, D_WAIT = 3'd2, D_ACK = 3'd3, D_POP = 3'd4, D_DONE = 3'd5;

    reg  [2:0]  ds;
    reg  [4:0]  quiet;
    reg         l_wr, l_dw, discard, got_resp;
    reg  [31:0] l_addr;
    reg  [63:0] l_wdata;
    reg [255:0] l_line;
    reg [7:0] l_lanes;
    reg l_wide;
    wire [31:0] wide_mask;
    genvar n;
    generate for (n=0;n<8;n=n+1) begin : g_byte_mask
        assign wide_mask[n*4+:4] = {4{l_lanes[n]}};
    end endgenerate

    // The transaction answers when the data beat is at the head of the response FIFO (read; it stays there until popped) or when
    // the arbiter reports rsp_done (write: after command and data were both accepted by the IP).
    wire resp_now = l_wr ? rsp_done : rdata_valid;
    wire fin      = got_resp | resp_now;
    wire gone     = discard | h_rst_ds | ~req_s;          // the requester left: nobody takes the response

    always @(posedge dclk) begin
        if (!h_rst_ds) h_reset_ack_d <= 1'b0;
        else if (ds == D_IDLE && !req_s && !ack_lvl) h_reset_ack_d <= 1'b1;
    end

    always @(posedge dclk) begin
        if (!drst_n) d_str <= RST_STRETCH;
        else if (d_str != 0) d_str <= d_str - 1'b1;
        if (d_rst_q) begin
            if (drst_n && d_str == 0 && d_reset_ack_ds && !req_s) begin
                d_rst_q <= 1'b0;
                d_reset_return <= 1'b1;
            end
        end else if (d_reset_return) begin
            if (!d_reset_ack_ds) d_reset_return <= 1'b0;
        end else if (!drst_n) d_rst_q <= 1'b1;
    end

    always @(posedge dclk) begin
        if (!drst_n) begin
            quiet       <= QUIET;
            ds          <= D_IDLE;
            ack_lvl     <= 1'b0;
            req_valid   <= 1'b0;
            wdata_valid <= 1'b0;
            rdata_ready <= 1'b0;
            l_wr        <= 1'b0;
            l_dw        <= 1'b0;
            l_addr      <= 32'd0;
            l_wdata     <= 64'd0;
            discard     <= 1'b0;
            got_resp    <= 1'b0;
        end else begin
            if (quiet != 5'd0) quiet <= quiet - 5'd1;
            if (h_rst_ds && (ds != D_IDLE)) discard <= 1'b1;

            case (ds)
                D_IDLE: begin
                    discard  <= 1'b0;
                    got_resp <= 1'b0;
                    if (req_s && !h_rst_ds && !d_rst_q && !d_reset_return && !d_reset_ack_ds && (quiet == 5'd0)) begin
                        l_wr        <= b_wr;
                        l_dw        <= b_dw;
                        l_addr      <= b_addr;
                        l_wdata     <= b_wdata;
                        l_wide      <= b_wide;
                        // Qualify every crossing by the same synchronized request.
                        // The captured format bit selects these data only in the local domain.
                        l_line      <= b_line;
                        l_lanes     <= b_lanes;
                        req_valid   <= 1'b1;
                        wdata_valid <= b_wr;
                        ds          <= D_REQ;
                    end
                end

                D_REQ: begin
                    if (req_valid && req_ready)     req_valid   <= 1'b0;
                    if (wdata_valid && wdata_ready) wdata_valid <= 1'b0;
                    if (resp_now) got_resp <= 1'b1;
                    if ((!req_valid || req_ready) && (!wdata_valid || wdata_ready)) ds <= D_WAIT;
                end

                D_WAIT: begin
                    if (resp_now) got_resp <= 1'b1;
                    if (fin) begin
                        if (gone) begin
                            if (l_wr) begin
                                ds <= D_IDLE;                    // requester is gone: no acknowledge
                            end else begin
                                rdata_ready <= 1'b1;             // pop the beat nobody wants
                                ds          <= D_POP;
                            end
                        end else begin
                            ack_lvl <= 1'b1;
                            ds      <= D_ACK;
                        end
                    end
                end

                D_ACK: begin
                    if (!req_s || h_rst_ds) begin                // the hclk side has taken the response (or is gone)
                        ack_lvl <= 1'b0;
                        if (l_wr) begin
                            ds <= D_IDLE;
                        end else begin
                            rdata_ready <= 1'b1;                 // pop the beat
                            ds          <= D_POP;
                        end
                    end
                end

                D_POP: begin
                    rdata_ready <= 1'b0;                          // rdata_ready was high in this cycle: the beat is popped at its end
                    ds          <= D_DONE;
                end

                D_DONE: begin
                    if (rsp_done) ds <= D_IDLE;                   // the arbiter completes the read one cycle after the pop
                end

                default: ds <= D_IDLE;
            endcase
        end
    end

    assign req_write = l_wr;
    assign req_addr  = l_addr;
    assign req_beats = 8'd1;
    assign req_tag   = 8'd0;
    assign wdata     = l_wide ? l_line : {4{l_wdata}};
    assign wmask     = l_wide ? wide_mask : l_dw ? (32'h0000_00FF << {l_addr[4:3], 3'b000})
                            : (32'h0000_000F << {l_addr[4:2], 2'b00});
endmodule
