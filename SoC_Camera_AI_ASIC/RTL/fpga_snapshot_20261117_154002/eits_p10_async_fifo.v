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
    parameter [AW:0]  DEPTH = 512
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
    output wire [AW:0]      rd_level        // occupancy in the read clock (conservative: write pointer after 2-FF)
);
    (* syn_ramstyle = "block_ram" *) reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [WIDTH-1:0] rd_q;
    reg [AW:0] wbin, wgray, rbin, rgray;
    reg [AW:0] wgray_s1, wgray_s2, rgray_s1, rgray_s2;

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

    wire full  = (wgray == {~wgray_s2[AW:AW-1], wgray_s2[AW-2:0]});
    wire empty = (rgray == rgray_s2);

    assign wr_ready = !full;
    assign rd_valid = !empty;

    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;

    always @(posedge wclk) begin
        if (!wrst_n) begin
            wbin  <= {(AW+1){1'b0}};
            wgray <= {(AW+1){1'b0}};
            wgray_s1 <= {(AW+1){1'b0}};
            wgray_s2 <= {(AW+1){1'b0}};
        end else begin
            wgray_s1 <= rgray;
            wgray_s2 <= wgray_s1;
            if (do_wr) begin
                mem[wbin[AW-1:0]] <= wr_data;
                wbin  <= wbin + 1'b1;
                wgray <= bin2gray(wbin + 1'b1);
            end
        end
    end

    always @(posedge rclk) begin
        if (!rrst_n) begin
            rbin  <= {(AW+1){1'b0}};
            rgray <= {(AW+1){1'b0}};
            rgray_s1 <= {(AW+1){1'b0}};
            rgray_s2 <= {(AW+1){1'b0}};
        end else begin
            rgray_s1 <= wgray;
            rgray_s2 <= rgray_s1;
            if (do_rd) begin
                rbin  <= rbin + 1'b1;
                rgray <= bin2gray(rbin + 1'b1);
            end
        end
    end

    assign rd_data = rd_q;

    // BSRAM synchronous read: the output register always holds mem[rbin].  In a consume cycle the port
    // prefetches rbin+1, which becomes mem[rbin+1] exactly when rbin advances, so the next word is already
    // in rd_q at the following read clock (first-word fall-through preserved without an asynchronous read).
    wire [AW-1:0] rd_addr = rbin[AW-1:0] + do_rd;
    always @(posedge rclk) begin
        rd_q <= mem[rd_addr];
    end

    // occupancy in the read clock: the 2-FF synchronized write pointer (gray) minus the read pointer.  It lags the real
    // write count by up to two rclk periods, so it can only under-report (never over-report), which is what a consumer
    // that waits for rd_level >= N needs.
    wire [AW:0] wbin_rsync = gray2bin(rgray_s2);
    assign rd_level = wbin_rsync - rbin;
endmodule
