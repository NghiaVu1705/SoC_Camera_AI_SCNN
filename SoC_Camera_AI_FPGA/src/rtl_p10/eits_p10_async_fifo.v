// eits_p10_async_fifo - dual-clock gray-pointer FIFO for the camera tap.
//
// 512 x 256-bit default.  Gray pointers are synchronized with two flops in the
// opposite domain; the memory is a simple dual-port array.  wr_ready is
// deasserted when full, rd_valid when empty; both flags are conservative (they
// lag the other domain by the synchronizer latency, they never lie).  The read
// side is first-word-fall-through: rd_data shows the oldest word as long as
// rd_valid is high and a word is consumed in a cycle with rd_valid && rd_ready.
//
// Reset contract: wrst_n and rrst_n are two synchronous resets that
// must be applied as ONE event.  Both domains have to be reset (staggered,
// overlapping or of different length is fine, tested from 2 clocks of the own
// clock on) while the ports are quiet, and both have to be released before
// traffic resumes.  Resetting a single domain leaves the Gray pointer of the
// other one non-zero: the FIFO then shows phantom words (rd_valid high with
// nothing written; the independent TB only records this as an observation).
// A top that wires separate resets to the two domains (eits_p10_cam_cdc_bridge:
// cmos_rst_n/dma_rst_n) must therefore derive both from one source and never
// reset a single camera-path domain alone.
module eits_p10_async_fifo #(
    parameter integer WIDTH = 256,
    parameter integer AW    = 9,
    parameter [AW:0]  DEPTH = 512,
    parameter FOLD_CAMERA = 1'b0
) (
    input  wire             wclk,
    input  wire             wrst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [WIDTH-1:0] wr_data,

    input  wire             rclk,
    input  wire             rrst_n,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [WIDTH-1:0] rd_data,
    output wire [AW:0]      rd_level,       // occupancy in the read clock (conservative: write pointer after 2-FF)
    output wire             wr_full
);
    reg [AW:0] wbin, wgray, rbin, rgray;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wgray_s1, wgray_s2, rgray_s1, rgray_s2;

    function [AW:0] bin2gray(input [AW:0] b);
        begin bin2gray = b ^ (b >> 1); end
    endfunction

    function [AW:0] gray2bin(input [AW:0] g);
        integer i;
        begin
            gray2bin[AW] = g[AW];
            for (i = AW-1; i >= 0; i = i - 1)
                gray2bin[i] = gray2bin[i+1] ^ g[i];
        end
    endfunction

    // Predict full at the next write pointer. The synchronised read
    // pointer can lag one more write edge here, which is conservative.
    reg full;
    wire [AW:0] full_compare = {~wgray_s2[AW:AW-1], wgray_s2[AW-2:0]};
    wire empty = (rgray == rgray_s2);
    reg  rd_valid_q;

    wire wfree, wcommit, rfree, rcomplete;
    assign wr_full = full;
    assign wr_ready = !full && wfree;
    // rd_valid_q is only set after a non-empty read fetch and cleared on empty/consume;
    // since rgray_s2 is monotonic under the shared-reset contract, rd_valid == rd_valid_q
    // without chaining the 10-bit Gray comparator into external clk_x1 consumers.
    assign rd_valid = rd_valid_q;

    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;
    wire [AW:0] rbin_next  = rbin + {{AW{1'b0}}, 1'b1};
    wire [AW:0] rgray_next = bin2gray(rbin_next);
    wire        empty_next = (rgray_next == rgray_s2);
    wire rstart = !empty && !rd_valid_q && rfree;

    always @(posedge wclk) begin
        if (!wrst_n) begin
            full <= 1'b0;
            wbin  <= {(AW+1){1'b0}};
            wgray <= {(AW+1){1'b0}};
            wgray_s1 <= {(AW+1){1'b0}};
            wgray_s2 <= {(AW+1){1'b0}};
        end else begin
            full <= (wcommit ? bin2gray(wbin+1'b1) : wgray) == full_compare;
            wgray_s1 <= rgray;
            wgray_s2 <= wgray_s1;
            if (wcommit) begin
                wbin  <= wbin + 1'b1;
                wgray <= bin2gray(wbin + 1'b1);
            end
        end
    end

    always @(posedge rclk) begin
        if (!rrst_n) begin
            rbin       <= {(AW+1){1'b0}};
            rgray      <= {(AW+1){1'b0}};
            rgray_s1   <= {(AW+1){1'b0}};
            rgray_s2   <= {(AW+1){1'b0}};
            rd_valid_q <= 1'b0;
        end else begin
            rgray_s1 <= wgray;
            rgray_s2 <= rgray_s1;
            if (empty) begin
                rd_valid_q <= 1'b0;
            end else if (do_rd) begin
                rbin       <= rbin_next;
                rgray      <= rgray_next;
                rd_valid_q <= !FOLD_CAMERA && !empty_next;
            end else if (rcomplete) begin
                rd_valid_q <= 1'b1;
            end
        end
    end



    generate if (FOLD_CAMERA) begin : g_folded
        // A word remains occupied until the complete output beat is consumed.
        // A stopped camera or a stalled DMA may hold either side indefinitely.
        eits_p10_folded_sdp #(.WIDTH(WIDTH), .AW(AW), .PHASE_BITS(1)) u_ram (
            .wclk(wclk), .wrst_n(wrst_n), .wstart(do_wr), .waddr(wbin[AW-1:0]),
            .wdata(wr_data), .wfree(wfree), .wcommit(wcommit),
            .rclk(rclk), .rrst_n(rrst_n), .rstart(rstart), .raddr(rbin[AW-1:0]),
            .rdata(rd_data), .rfree(rfree), .rcomplete(rcomplete));
    end else begin : g_wide
        (* syn_ramstyle = "block_ram" *) reg [WIDTH-1:0] mem [0:DEPTH-1];
        reg [WIDTH-1:0] rd_q;
        assign wfree = 1'b1;
        assign rfree = 1'b1;
        assign wcommit = do_wr;
        assign rcomplete = rstart;
        assign rd_data = rd_q;
        always @(posedge wclk)
            if (wrst_n && do_wr) mem[wbin[AW-1:0]] <= wr_data;
        wire [AW-1:0] rd_addr = do_rd ? rbin_next[AW-1:0] : rbin[AW-1:0];
        wire rd_mem_en = do_rd ? !empty_next : rstart;
        always @(posedge rclk)
            if (rd_mem_en) rd_q <= mem[rd_addr];
    end endgenerate

    // occupancy in the read clock: register the Gray-to-binary write pointer by 1 rclk cycle
    // (still strictly conservative — lags write count by 1 more rclk, immediately reflects reads)
    // to break the rgray_s2 -> g2b -> subtractor -> camring req_addr_q/CE 100 MHz setup path.
    wire [AW:0] g2b_c4 /* synthesis syn_keep = 1 */;
    assign g2b_c4 = rgray_s2 ^ (rgray_s2 >> 1) ^ (rgray_s2 >> 2) ^ (rgray_s2 >> 3);
    wire [AW:0] wbin_rsync = (AW >= 12)
        ? (g2b_c4 ^ (g2b_c4 >> 4) ^ (g2b_c4 >> 8) ^ (g2b_c4 >> 12))
        : (g2b_c4 ^ (g2b_c4 >> 4) ^ (g2b_c4 >> 8));
    reg [AW:0] wbin_rsync_q;
    always @(posedge rclk) begin
        if (!rrst_n) wbin_rsync_q <= {(AW+1){1'b0}};
        else         wbin_rsync_q <= wbin_rsync;
    end
    assign rd_level = wbin_rsync_q - rbin;
endmodule
