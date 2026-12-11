// tb_fw3v_bridge.v - independent measurement of the CPU read/write cost through eits_p10_ahb64_bridge (F6-08 check).
//
// Own testbench of the verification suite: an AHB-Lite master (hclk 50 MHz) issues back-to-back aligned 32-bit reads / writes,
// the DDR side is an ideal client-4 responder (always ready, read data L dclk cycles after the request, rsp_done one cycle after
// the data) - no arbiter, no DDR model: this isolates the bridge itself.  Prints
//     BRIDGE-V rd lat=L n=N cycles_per_access=X first=Y min=Z max=W bad=B
// where an access is counted from its address phase to the address phase of the next one (steady state).
`timescale 1ns/1ps
module tb_fw3v_bridge;
    reg hclk = 0, dclk = 0;
    always #10 hclk = ~hclk;          // 50 MHz
    always #5  dclk = ~dclk;          // 100 MHz, phase 0 relative to hclk (rises together every other edge)
    reg hresetn = 0, drst_n = 0;

    reg         hsel = 1;
    reg  [31:0] haddr = 0;
    reg  [1:0]  htrans = 0;
    reg         hwrite = 0;
    reg  [2:0]  hsize = 3'b010;
    reg  [63:0] hwdata = 0;
    wire [63:0] hrdata;
    wire        hready, hresp;

    wire        req_valid, req_write, rdata_ready, wdata_valid;
    wire [31:0] req_addr, wmask;
    wire [7:0]  req_beats, req_tag;
    wire [255:0] wdata;
    reg         rdata_valid = 0, rsp_done = 0;
    reg  [255:0] rdata = 0;

    eits_p10_ahb64_bridge dut (
        .hclk(hclk), .hresetn(hresetn), .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite), .hsize(hsize),
        .hburst(3'b000), .hprot(4'b0011), .hwdata(hwdata), .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .dclk(dclk), .drst_n(drst_n), .req_valid(req_valid), .req_ready(1'b1), .req_write(req_write), .req_addr(req_addr),
        .req_beats(req_beats), .req_tag(req_tag), .rdata_valid(rdata_valid), .rdata_ready(rdata_ready), .rdata(rdata),
        .rdata_last(1'b1), .rdata_tag(8'd0), .rsp_tag(8'd0), .rsp_done(rsp_done), .wdata_valid(wdata_valid), .wdata_ready(1'b1),
        .wdata(wdata), .wmask(wmask));

    // ---- ideal DDR side: data pattern = word index of the address in every lane (byte address / 4 + lane)
    integer lat = 4;
    integer cnt = 0;
    reg     busy = 0;
    reg     is_wr = 0;
    reg [31:0] a_q;
    integer wr_seen = 0;
    always @(posedge dclk) begin
        rdata_valid <= 0;
        rsp_done <= 0;
        if (!drst_n) begin
            busy <= 0; cnt <= 0;
        end else if (req_valid && !busy) begin
            busy <= 1; cnt <= 0; is_wr <= req_write; a_q <= req_addr;
        end else if (busy) begin
            cnt <= cnt + 1;
            if (cnt == lat - 1) begin
                if (!is_wr) begin
                    rdata_valid <= 1;
                    rdata <= {8{a_q[31:5], 5'b0}} ^ {32'd7, 32'd6, 32'd5, 32'd4, 32'd3, 32'd2, 32'd1, 32'd0};
                end
            end
            if (cnt == lat) begin
                rsp_done <= 1;
                busy <= 0;
                if (is_wr) wr_seen <= wr_seen + 1;
            end
        end
    end

    integer n, i, bad, first, mn, mx, t0, tprev, dt, total;
    integer hc = 0;
    always @(posedge hclk) hc <= hc + 1;

    task do_access(input [31:0] addr, input wr, input [31:0] wd, output integer dur, output [31:0] rd, output integer resp);
        integer c;
        begin
            // address phase
            @(posedge hclk);
            #1;
            haddr = addr; hwrite = wr; htrans = 2'b10; hsize = 3'b010;
            c = 0;
            // wait until the address phase is accepted (hready high at the clock edge)
            @(posedge hclk);
            while (!hready) @(posedge hclk);
            #1;
            htrans = 2'b00;
            hwdata = {32'd0, wd};
            if (addr[2]) hwdata = {wd, 32'd0};
            // data phase: wait for hready
            @(posedge hclk);
            c = 1;
            while (!hready) begin @(posedge hclk); c = c + 1; end
            resp = hresp;
            rd = addr[2] ? hrdata[63:32] : hrdata[31:0];
            dur = c;
        end
    endtask

    reg [31:0] rd;
    integer d, rsp, k;
    integer res_rd [0:7];
    initial begin
        if (!$value$plusargs("LAT=%d", lat)) lat = 4;
        if (!$value$plusargs("N=%d", n)) n = 32;
        #100; hresetn = 1; drst_n = 1;
        repeat (80) @(posedge hclk);
        // reads
        bad = 0; total = 0; mn = 1000; mx = 0; first = 0;
        for (i = 0; i < n; i = i + 1) begin
            t0 = hc;
            do_access(32'h1000_0000 + 4 * i, 0, 0, d, rd, rsp);
            dt = hc - t0;
            if (i == 0) first = dt;
            if (i > 0) begin total = total + dt; if (dt < mn) mn = dt; if (dt > mx) mx = dt; end
            if (rsp !== 0) bad = bad + 1;
            // expected word: lane (address[4:2]) of the pattern
            if (rd !== ((((32'h1000_0000 + 4 * i) & 32'hFFFF_FFE0)) ^ (i % 8))) begin
                bad = bad + 1;
                if (bad < 4) $display("  data mismatch i=%0d got %08x want %08x", i, rd, (((32'h1000_0000 + 4 * i) & 32'hFFFF_FFE0)) ^ (i % 8));
            end
        end
        $display("BRIDGE-V rd lat=%0d n=%0d cycles_per_access=%0d.%02d first=%0d min=%0d max=%0d bad=%0d", lat, n,
                 total / (n - 1), (total * 100 / (n - 1)) % 100, first, mn, mx, bad);
        // writes
        total = 0; mn = 1000; mx = 0; bad = 0;
        for (i = 0; i < n; i = i + 1) begin
            t0 = hc;
            do_access(32'h1000_1000 + 4 * i, 1, 32'hA5A5_0000 + i, d, rd, rsp);
            dt = hc - t0;
            if (i > 0) begin total = total + dt; if (dt < mn) mn = dt; if (dt > mx) mx = dt; end
            if (rsp !== 0) bad = bad + 1;
        end
        $display("BRIDGE-V wr lat=%0d n=%0d cycles_per_access=%0d.%02d min=%0d max=%0d bad=%0d writes_seen=%0d", lat, n,
                 total / (n - 1), (total * 100 / (n - 1)) % 100, mn, mx, bad, wr_seen);
        $finish;
    end
    initial begin #50000000; $display("BRIDGE-V TIMEOUT"); $finish; end
endmodule
