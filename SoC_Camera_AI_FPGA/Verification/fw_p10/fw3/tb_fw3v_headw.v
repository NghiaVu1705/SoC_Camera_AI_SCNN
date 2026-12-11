// tb_fw3v_headw.v - cross-check of the RTL head writer (src/rtl_p10/eits_p10_head_writer.v, CR-P0-09) against the Spec D.8 oracle of
// the FW3 verification suite.  The testbench is the engine side: it feeds head descriptors + payload beats read from desc.mem /
// beats.mem (written by fw3_rtl_xcheck.py from the golden heads), models the DDR write port W1 with a byte-addressed ring
// memory, ACKs records lazily (only when the writer has been waiting for space, so the ring really fills and the writer applies
// backpressure), and logs every committed record exactly as it lies in the ring at commit time:
//     REC <index> <commit_addr - ring_base> <commit_len> <wr_ptr after>
//     <one line per 32-byte beat, 64 hex digits, most significant byte first: head beat, then payload beats (wrapping)>
// +NREC=<records> +NBEATS=<beats> +LOG=<file>; parameter RING (power of two >= 8192).
`timescale 1ns/1ps
module tb_fw3v_headw #(parameter RING = 8192);
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0;
    localparam [31:0] RING_BASE = 32'h1030_0000;

    reg         ack_valid = 0;
    reg  [31:0] ack_len = 0;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg         head_valid = 0;
    wire        head_ready;
    reg  [7:0]  head_model = 0, head_node = 0, head_group = 0, head_flags = 0;
    reg  [15:0] head_frame = 0, head_c = 0, head_h = 0, head_w = 0, head_ty = 0, head_tx = 0;
    reg  [31:0] head_len = 0;
    reg         tile_valid = 0;
    wire        tile_ready;
    reg  [255:0] tile_data = 0;
    reg         tile_last = 0;
    wire        wq_valid;
    wire [31:0] wq_addr, wq_mask;
    wire [255:0] wq_data;
    wire        wq_last;
    reg         wr_done = 0;
    wire        commit_valid;
    wire [31:0] commit_addr, commit_len;
    wire        fault, progress, busy;
    wire [7:0]  fault_code;

    eits_p10_head_writer #(.RING_SIZE(RING)) dut (
        .clk(clk), .rst_n(rst_n), .ring_base(RING_BASE), .ack_valid(ack_valid), .ack_len(ack_len), .wr_ptr(wr_ptr), .rd_ptr(rd_ptr),
        .free_bytes(free_bytes), .wd_limit(32'd100000), .head_valid(head_valid), .head_ready(head_ready), .head_model(head_model),
        .head_frame_id(head_frame), .head_node_id(head_node), .head_group(head_group), .head_flags(head_flags), .head_c(head_c),
        .head_h(head_h), .head_w(head_w), .head_tile_y(head_ty), .head_tile_x(head_tx), .head_byte_len(head_len),
        .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_data(tile_data), .tile_last(tile_last), .wq_valid(wq_valid),
        .wq_ready(1'b1), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask), .wq_last(wq_last), .wr_done(wr_done), .wr_err(1'b0),
        .commit_valid(commit_valid), .commit_addr(commit_addr), .commit_len(commit_len), .fault(fault), .fault_code(fault_code),
        .progress(progress), .busy(busy));

    reg [7:0] ring [0:RING-1];
    integer ii;
    initial for (ii = 0; ii < RING; ii = ii + 1) ring[ii] = 8'hC3;     // stale data, not zeros

    // ---- DDR write port: always ready, one wr_done pulse per request one cycle later; mask must be all ones
    integer bad_mask = 0, wr_count = 0;
    always @(posedge clk) begin
        wr_done <= 0;
        if (wq_valid) begin
            for (ii = 0; ii < 32; ii = ii + 1)
                ring[(wq_addr - RING_BASE + ii) % RING] <= wq_data[8*ii +: 8];
            if (wq_mask != 32'hFFFF_FFFF) bad_mask = bad_mask + 1;
            wr_done <= 1;
            wr_count = wr_count + 1;
        end
    end

    // ---- commit log
    integer logf, recno = 0, k, nrec, nbeats;
    reg [255:0] beat;
    integer sizes [0:4095];
    integer qh = 0, qt = 0;
    integer nbytes, off;
    reg [255:0] hb;
    always @(posedge clk) begin
        if (commit_valid) begin
            off = commit_addr - RING_BASE;
            $fdisplay(logf, "REC %0d %0d %0d %0d", recno, off, commit_len, wr_ptr);
            for (k = 0; k < commit_len / 32; k = k + 1) begin
                for (ii = 0; ii < 32; ii = ii + 1)
                    beat[8*ii +: 8] = ring[(off + 32 * k + ii) % RING];
                $fdisplay(logf, "%064x", beat);
            end
            sizes[qh % 4096] = commit_len;
            qh = qh + 1;
            recno = recno + 1;
        end
    end

    // ---- lazy ACK: release the oldest record only when the writer waits for space
    integer waitc = 0;
    always @(posedge clk) begin
        ack_valid <= 0;
        if (dut.state_q == 3'd1) waitc <= waitc + 1; else waitc <= 0;
        if (waitc > 40 && qh != qt && !ack_valid) begin
            ack_valid <= 1;
            ack_len <= sizes[qt % 4096];
            qt <= qt + 1;
            waitc <= 0;
        end
    end

    // ---- engine side
    reg [159:0] descmem [0:4095];
    reg [255:0] beatmem [0:262143];
    integer r, b, nb, bi;
    reg [159:0] d;
    initial begin : drive
        if (!$value$plusargs("NREC=%d", nrec)) nrec = 1;
        if (!$value$plusargs("NBEATS=%d", nbeats)) nbeats = 1;
        logf = $fopen("headw.log", "w");
        begin : getlog
            reg [1023:0] fn;
            if ($value$plusargs("LOG=%s", fn)) begin
                $fclose(logf);
                logf = $fopen(fn, "w");
            end
        end
        $readmemh("desc.mem", descmem);
        $readmemh("beats.mem", beatmem);
        #50 rst_n = 1;
        repeat (10) @(posedge clk);
        bi = 0;
        for (r = 0; r < nrec; r = r + 1) begin
            d = descmem[r];
            // wait until the writer takes descriptors
            @(negedge clk);
            while (!head_ready) @(negedge clk);
            head_model = d[159:152]; head_frame = d[151:136]; head_node = d[135:128]; head_group = d[127:120]; head_flags = d[119:112];
            head_c = d[111:96]; head_h = d[95:80]; head_w = d[79:64]; head_ty = d[63:48]; head_tx = d[47:32]; head_len = d[31:0];
            head_valid = 1;
            @(posedge clk);
            @(negedge clk);
            head_valid = 0;
            nb = (d[31:0] + 31) / 32;
            for (b = 0; b < nb; b = b + 1) begin
                tile_data = beatmem[bi + b];
                tile_last = (b == nb - 1);
                tile_valid = 1;
                @(posedge clk);
                while (!tile_ready) @(posedge clk);
                @(negedge clk);
                tile_valid = 0;
            end
            bi = bi + nb;
        end
        // let the last commit happen, then stop
        repeat (2000) @(posedge clk);
        $display("HEADW-DONE records=%0d logged=%0d writes=%0d bad_mask=%0d fault=%0d code=%02x wr_ptr=%0d rd_ptr=%0d", nrec, recno, wr_count,
                 bad_mask, fault, fault_code, wr_ptr, rd_ptr);
        $fclose(logf);
        $finish;
    end
    initial begin #2000000000; $display("HEADW-TIMEOUT recno=%0d", recno); $finish; end
endmodule
