// eits_p10_ahb64_bridge - AE350 DDR_H AHB-Lite 64-bit slave -> DDR arbiter client 4,
// with the ddr_hclk (50 MHz) -> dma_clk (100 MHz) clock-domain crossing (P8-03c, T-02).
//
// AHB side (hclk domain)
//   * Accepted transfers: HSIZE = word (32 bit) or dword (64 bit), aligned,
//     HTRANS = NONSEQ / SEQ, any HBURST (each beat is an independent uncached
//     native 256-bit access).  Byte / halfword / larger / misaligned accesses
//     get the AHB two-cycle ERROR response and never reach the DDR.
//   * Full AHB-Lite pipelining: the address phase of the next transfer is
//     accepted in the last cycle of the previous response (hready = 1), so
//     back-to-back and SEQ transfers are not lost.  IDLE / BUSY cycles are ignored.
//   * Read data lane: a 64-bit access returns the dword in hrdata[63:0]; a 32-bit
//     access returns the word in hrdata[31:0] when haddr[2] = 0 and in
//     hrdata[63:32] when haddr[2] = 1 (the other half is 0).  Writes use the AHB
//     byte lanes the same way (hwdata[63:32] for haddr[2] = 1) and the native
//     byte mask selects exactly the addressed bytes.
//   * A transfer that is not answered within TIMEOUT hclk cycles is completed with
//     ERROR; while its late response is outstanding every new transfer fails
//     fast with ERROR (the bridge never hangs the CPU and never mixes up responses).
//   * While the DDR side is in reset (dma_clk restart) transfers fail with ERROR.
//
// Crossing (one transaction at a time, four-phase level handshake, bundles held):
//   hclk -> dclk : req_lvl (+ b_* bundle, stable while req_lvl = 1), h_rst_q
//   dclk -> hclk : ack_lvl (+ r_data bundle, stable while ack_lvl = 1), d_rst_q
// Every level goes through a 2-FF synchronizer (eits_p10_cdc_sync).  Each side
// can be reset independently: the other side sees a stretched reset level, kills
// or discards the transaction in flight and returns both handshakes to zero, so
// no stale write is ever replayed and no stale response is ever accepted.
//
// dclk side: arbiter client 4, one request in flight (req_beats = 1).
module eits_p10_ahb64_bridge #(
    parameter [15:0] TIMEOUT     = 16'd1024,   // hclk cycles
    parameter [3:0]  RST_STRETCH = 4'd8,       // cycles a reset level is held after release
    parameter [4:0]  QUIET       = 5'd24       // dclk cycles the DDR side ignores requests after its reset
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
    output wire         rdata_ready,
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
    localparam [2:0] H_IDLE = 3'd0, H_LAUNCH = 3'd1, H_WAIT = 3'd2, H_ERR1 = 3'd3, H_ERR2 = 3'd4;

    reg  [2:0]  hs;
    reg         hready_r, hresp_r;
    reg  [63:0] hrdata_r;
    reg  [31:0] a_addr;
    reg         a_wr, a_dw;
    reg         req_lvl, abandon, ab_wait;
    reg  [15:0] to_cnt;
    // request bundle (stable while req_lvl = 1)
    reg  [31:0] b_addr;
    reg         b_wr, b_dw;
    reg  [63:0] b_wdata;
    // reset level towards the DDR side
    reg  [3:0]  h_str;
    reg         h_rst_q;

    wire        ack_s;                      // synchronized ack_lvl
    wire        d_rst_s;                    // synchronized DDR-side reset level
    reg         ack_lvl;
    reg  [63:0] r_data;                     // response bundle (dclk domain, stable while ack_lvl = 1)
    reg  [3:0]  d_str;
    reg         d_rst_q;

    always @(posedge hclk) begin
        if (!hresetn) begin
            h_str   <= RST_STRETCH;
            h_rst_q <= 1'b1;
        end else begin
            if (h_str != 4'd0) h_str <= h_str - 4'd1;
            h_rst_q <= (h_str != 4'd0);
        end
    end

    wire acc       = hsel & htrans[1] & hready_r;
    wire legal     = ((hsize == 3'b010) && (haddr[1:0] == 2'b00)) ||
                     ((hsize == 3'b011) && (haddr[2:0] == 3'b000));
    wire link_dn   = d_rst_s;
    // ~h_rst_q: never launch while the reset level towards the DDR side is still
    // asserted, so a pre-reset acknowledge can never complete the new transfer.
    wire link_free = ~ack_s & ~req_lvl & ~abandon & ~h_rst_q;

    always @(posedge hclk) begin
        if (!hresetn) begin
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
        end else begin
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
                        if (!legal || link_dn || abandon) begin
                            hs      <= H_ERR1;
                            hresp_r <= 1'b1;
                        end else begin
                            hs     <= H_LAUNCH;
                            to_cnt <= 16'd0;
                        end
                    end
                end

                H_LAUNCH: begin
                    hready_r <= 1'b0;
                    hresp_r  <= 1'b0;
                    if (link_dn) begin
                        hs <= H_ERR1; hresp_r <= 1'b1;
                    end else if (link_free) begin
                        req_lvl <= 1'b1;
                        hs      <= H_WAIT;
                        to_cnt  <= to_cnt + 16'd1;
                    end else if (to_cnt >= TIMEOUT) begin
                        hs <= H_ERR1; hresp_r <= 1'b1;
                    end else begin
                        to_cnt <= to_cnt + 16'd1;
                    end
                end

                H_WAIT: begin
                    hready_r <= 1'b0;
                    hresp_r  <= 1'b0;
                    if (link_dn) begin
                        hs <= H_ERR1; hresp_r <= 1'b1;
                    end else if (ack_s) begin
                        hrdata_r <= r_data;
                        hready_r <= 1'b1;
                        req_lvl  <= 1'b0;
                        hs       <= H_IDLE;
                    end else if (to_cnt >= TIMEOUT) begin
                        hs <= H_ERR1; hresp_r <= 1'b1; abandon <= 1'b1;
                    end else begin
                        to_cnt <= to_cnt + 16'd1;
                    end
                end

                H_ERR1: begin
                    hready_r <= 1'b1;
                    hresp_r  <= 1'b1;
                    hs       <= H_ERR2;
                end

                default: hs <= H_IDLE;
            endcase

            // ---- the DDR side restarted: drop everything, nothing may be replayed
            if (link_dn) begin
                req_lvl <= 1'b0;
                abandon <= 1'b0;
                ab_wait <= 1'b0;
            end
        end
    end

    // Request bundle: loaded in the cycle req_lvl rises (the master holds hwdata for the whole data
    // phase).  It has no reset on purpose: the DDR side only reads it while req_lvl is observed high,
    // and a reset of this side must not change it under a transaction the other side is copying.
    wire launch = (hs == H_LAUNCH) && !link_dn && link_free;
    always @(posedge hclk) begin
        if (launch) begin
            b_addr  <= a_addr;
            b_wr    <= a_wr;
            b_dw    <= a_dw;
            b_wdata <= hwdata;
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

    // ================================================================ dclk domain
    localparam [1:0] D_IDLE = 2'd0, D_REQ = 2'd1, D_WAIT = 2'd2, D_ACK = 2'd3;

    reg  [1:0]  ds;
    reg  [4:0]  quiet;
    reg         l_wr, l_dw, discard, got_resp;
    reg  [31:0] l_addr;
    reg  [63:0] l_wdata;

    // lane selection of the returned 256-bit beat
    reg  [63:0] lane64;
    reg  [31:0] lane32;
    always @(*) begin
        case (l_addr[4:3])
            2'd0:    lane64 = rdata[63:0];
            2'd1:    lane64 = rdata[127:64];
            2'd2:    lane64 = rdata[191:128];
            default: lane64 = rdata[255:192];
        endcase
        case (l_addr[4:2])
            3'd0:    lane32 = rdata[31:0];
            3'd1:    lane32 = rdata[63:32];
            3'd2:    lane32 = rdata[95:64];
            3'd3:    lane32 = rdata[127:96];
            3'd4:    lane32 = rdata[159:128];
            3'd5:    lane32 = rdata[191:160];
            3'd6:    lane32 = rdata[223:192];
            default: lane32 = rdata[255:224];
        endcase
    end
    wire [63:0] lane_o = l_dw ? lane64 : (l_addr[2] ? {lane32, 32'd0} : {32'd0, lane32});

    // The transaction is over when the arbiter reports rsp_done (reads: one cycle after the data
    // beat, writes: after command and data were both accepted by the IP).
    wire resp_now = rsp_done;
    wire fin      = got_resp | resp_now;

    // Response bundle (hclk reads it while ack_lvl is observed high): no reset, written only by a read beat.
    always @(posedge dclk) begin
        if (rdata_valid && !l_wr && (ds == D_REQ || ds == D_WAIT)) r_data <= lane_o;
    end

    always @(posedge dclk) begin
        if (!drst_n) begin
            d_str       <= RST_STRETCH;
            d_rst_q     <= 1'b1;
            quiet       <= QUIET;
            ds          <= D_IDLE;
            ack_lvl     <= 1'b0;
            req_valid   <= 1'b0;
            wdata_valid <= 1'b0;
            l_wr        <= 1'b0;
            l_dw        <= 1'b0;
            l_addr      <= 32'd0;
            l_wdata     <= 64'd0;
            discard     <= 1'b0;
            got_resp    <= 1'b0;
        end else begin
            if (d_str != 4'd0) d_str <= d_str - 4'd1;
            d_rst_q <= (d_str != 4'd0);
            if (quiet != 5'd0) quiet <= quiet - 5'd1;
            if (h_rst_ds && (ds != D_IDLE)) discard <= 1'b1;

            case (ds)
                D_IDLE: begin
                    discard  <= 1'b0;
                    got_resp <= 1'b0;
                    if (req_s && !h_rst_ds && (quiet == 5'd0)) begin
                        l_wr        <= b_wr;
                        l_dw        <= b_dw;
                        l_addr      <= b_addr;
                        l_wdata     <= b_wdata;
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
                        if (discard || h_rst_ds || !req_s) begin
                            ds <= D_IDLE;                    // requester is gone: no acknowledge
                        end else begin
                            ack_lvl <= 1'b1;
                            ds      <= D_ACK;
                        end
                    end
                end

                D_ACK: begin
                    if (!req_s || h_rst_ds) begin
                        ack_lvl <= 1'b0;
                        ds      <= D_IDLE;
                    end
                end
            endcase
        end
    end

    assign req_write   = l_wr;
    assign req_addr    = l_addr;
    assign req_beats   = 8'd1;
    assign req_tag     = 8'd0;
    assign rdata_ready = 1'b1;
    assign wdata       = {4{l_wdata}};
    assign wmask       = l_dw ? (32'h0000_00FF << {l_addr[4:3], 3'b000})
                              : (32'h0000_000F << {l_addr[4:2], 2'b00});
endmodule
