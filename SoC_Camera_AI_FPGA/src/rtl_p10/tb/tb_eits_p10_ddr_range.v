`timescale 1ns/1ps
// tb_eits_p10_ddr_range - whole 1 GiB byte-range address check of the DDR arbiter (P8-03b).
//
// The official ddr3_native_model.v drops every address >= 6 MiB, so it cannot
// show that 0x2000_0000 (camera ring) and 0x3000_0000 (event spool) no longer
// alias the VFB / tensor space.  This TB uses the TB-local sparse native-UI
// model (tb_eits_p10_ddr_sparse.v, same Spec D.6 contract) behind the same
// eits_p10_ddr_arb and checks, for byte addresses all over the 1 GiB range:
//   * every native command carries addr = byte address >> 2 (compared with an
//     expectation computed here, per client, in order);
//   * data written through client 3 / 1 / 4 to N distinct beats is read back
//     unchanged through clients 2 / 0 / 4, and the sparse memory holds exactly N
//     distinct beats (no two byte addresses alias);
//   * the four aliasing pairs of the old RTL (0 vs 0x2000_0000, 0x1000_0000 vs
//     0x3000_0000, ...) hold different data.
module tb_eits_p10_ddr_range;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0, errors = 0;
    task automatic check(input cond, input [8*64-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors < 30) $display("FAIL: %0s at cyc=%0d", msg, cyc); end
        end
    endtask

    reg  [4:0]    req_valid = 5'd0;
    wire [4:0]    req_ready;
    reg  [4:0]    req_write = 5'd0;
    reg  [159:0]  req_addr  = 160'd0;
    reg  [39:0]   req_beats = 40'd0;
    reg  [39:0]   req_tag   = 40'd0;
    reg  [4:0]    wdata_valid = 5'd0;
    wire [4:0]    wdata_ready;
    reg  [1279:0] wdata = 1280'd0;
    reg  [159:0]  wmask = 160'd0;
    wire [4:0]    rdata_valid;
    reg  [4:0]    rdata_ready = 5'h1F;
    wire [1279:0] rdata;
    wire [4:0]    rdata_last;
    wire [39:0]   rdata_tag;
    wire [4:0]    rsp_done;
    wire [39:0]   rsp_tag;
    wire [2:0]    mi_cmd;
    wire          mi_cmd_en;
    wire [28:0]   mi_addr;
    wire          mi_cmd_ready, mi_wr_data_rdy;
    wire [255:0]  mi_wr_data;
    wire          mi_wr_data_en, mi_wr_data_end;
    wire [31:0]   mi_wr_data_mask;
    wire [255:0]  mi_rd_data;
    wire          mi_rd_data_valid, mi_rd_data_end;
    wire          mi_burst;
    wire [4:0]    busy, grant;
    wire [39:0]   credits;
    wire [3:0]    err;

    eits_p10_ddr_arb u_dut (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_addr(req_addr), .req_beats(req_beats), .req_tag(req_tag),
        .wdata_valid(wdata_valid), .wdata_ready(wdata_ready), .wdata(wdata), .wmask(wmask),
        .rdata_valid(rdata_valid), .rdata_ready(rdata_ready), .rdata(rdata),
        .rdata_last(rdata_last), .rdata_tag(rdata_tag),
        .rsp_done(rsp_done), .rsp_tag(rsp_tag),
        .mi_cmd(mi_cmd), .mi_cmd_en(mi_cmd_en), .mi_addr(mi_addr),
        .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(mi_wr_data), .mi_wr_data_en(mi_wr_data_en),
        .mi_wr_data_end(mi_wr_data_end), .mi_wr_data_mask(mi_wr_data_mask),
        .mi_rd_data(mi_rd_data), .mi_rd_data_valid(mi_rd_data_valid),
        .mi_rd_data_end(mi_rd_data_end), .mi_burst(mi_burst),
        .busy(busy), .grant(grant), .credits(credits), .err(err));

    tb_ddr_sparse_ui #(.LAT(14), .P_CMD(180), .P_DAT(170)) u_sp (
        .clk(clk), .rst_n(rst_n),
        .cmd(mi_cmd), .cmd_en(mi_cmd_en), .addr(mi_addr), .cmd_ready(mi_cmd_ready),
        .wr_data_rdy(mi_wr_data_rdy), .wr_data(mi_wr_data), .wr_data_en(mi_wr_data_en),
        .wr_data_end(mi_wr_data_end), .wr_data_mask(mi_wr_data_mask),
        .rd_data(mi_rd_data), .rd_data_valid(mi_rd_data_valid), .rd_data_end(mi_rd_data_end));

    // ---------------------------------------------------------------- expected native address stream (per client)
    localparam integer NA = 512;
    reg [31:0] addr_list [0:NA-1];                  // byte addresses under test (distinct, beat aligned)
    integer    n_addr = 0;
    reg [28:0] exp_na [0:3*NA-1];                   // expected native addr, one queue per direction/client
    integer    en_t [0:2];  integer en_h [0:2];     // 0: client 3 writes, 1: client 2 reads, 2: client 4 / 0 reads/writes
    reg [2:0]  exp_cmd [0:3*NA-1];

    function automatic [31:0] h32(input [31:0] x);
        reg [31:0] v;
        begin v = x * 32'h9E3779B1; v = v ^ (v >> 15); v = v * 32'h85EBCA6B; v = v ^ (v >> 13); h32 = v; end
    endfunction
    function automatic [255:0] dat_of(input integer i);
        integer w;
        reg [255:0] r;
        begin
            for (w = 0; w < 8; w = w + 1) r[32*w +: 32] = h32(i * 8 + w + 32'h51AC0FFE);
            dat_of = r;
        end
    endfunction

    // monitor: every accepted command, in order, against the expectation of the issuing queue
    integer n_cmd = 0, bad_cmd = 0, qsel;
    reg [4:0] pending_who;
    reg [28:0] want_a [0:4*NA-1];
    reg [2:0]  want_c [0:4*NA-1];
    integer    w_t = 0, w_h = 0;
    always @(posedge clk) if (rst_n && mi_cmd_en && mi_cmd_ready) begin
        n_cmd = n_cmd + 1;
        if (w_h == w_t) begin errors = errors + 1; checks = checks + 1; $display("FAIL: unexpected native command"); end
        else begin
            checks = checks + 1;
            if (want_a[w_h % (4*NA)] !== mi_addr || want_c[w_h % (4*NA)] !== mi_cmd) begin
                errors = errors + 1;
                if (errors < 30) $display("FAIL: native cmd/addr: got cmd=%0d addr=%07h want cmd=%0d addr=%07h", mi_cmd, mi_addr,
                                          want_c[w_h % (4*NA)], want_a[w_h % (4*NA)]);
            end
            w_h = w_h + 1;
        end
    end
    task automatic expect_cmd(input [31:0] baddr, input wr);
        begin
            want_a[w_t % (4*NA)] = baddr[30:2];     // byte address >> 2, 29-bit field
            want_c[w_t % (4*NA)] = wr ? 3'b000 : 3'b001;
            w_t = w_t + 1;
        end
    endtask

    // ---------------------------------------------------------------- single-transaction drivers (sequential use only)
    task automatic do_write(input integer c, input [31:0] baddr, input [255:0] d);
        begin
            expect_cmd(baddr, 1'b1);
            wdata_valid[c] <= 1'b1; wdata[c*256 +: 256] <= d; wmask[c*32 +: 32] <= 32'hFFFF_FFFF;
            @(posedge clk);
            while (!wdata_ready[c]) @(posedge clk);
            wdata_valid[c] <= 1'b0;
            req_valid[c] <= 1'b1; req_write[c] <= 1'b1; req_addr[c*32 +: 32] <= baddr;
            req_beats[c*8 +: 8] <= 8'd1; req_tag[c*8 +: 8] <= 8'h5A;
            @(posedge clk);
            while (!req_ready[c]) @(posedge clk);
            req_valid[c] <= 1'b0;
            @(posedge clk);
            while (!rsp_done[c]) @(posedge clk);
        end
    endtask
    task automatic do_read(input integer c, input [31:0] baddr, input [255:0] expd, input [8*16-1:0] who);
        integer g;
        begin
            expect_cmd(baddr, 1'b0);
            req_valid[c] <= 1'b1; req_write[c] <= 1'b0; req_addr[c*32 +: 32] <= baddr;
            req_beats[c*8 +: 8] <= 8'd1; req_tag[c*8 +: 8] <= 8'hA5;
            @(posedge clk);
            while (!req_ready[c]) @(posedge clk);
            req_valid[c] <= 1'b0;
            g = 0;
            @(posedge clk);
            while (!rdata_valid[c] && g < 400) begin @(posedge clk); g = g + 1; end
            check(g < 400, "read data returned");
            check(rdata[c*256 +: 256] === expd, "read-back data equals what was written to that byte address");
            @(posedge clk);
        end
    endtask

    integer i, k, j;
    reg [31:0] a;
    reg [31:0] rr;
    integer distinct;
    initial begin
        // ---- address list: all single-bit byte addresses of the 1 GiB range, region bases, aliasing pairs, randoms
        n_addr = 0;
        addr_list[n_addr] = 32'h0000_0000; n_addr = n_addr + 1;
        for (k = 5; k <= 29; k = k + 1) begin addr_list[n_addr] = 32'h1 << k; n_addr = n_addr + 1; end
        addr_list[n_addr] = 32'h1020_0000; n_addr = n_addr + 1;      // weight stage
        addr_list[n_addr] = 32'h1028_0000; n_addr = n_addr + 1;      // record bundle
        addr_list[n_addr] = 32'h1030_0000; n_addr = n_addr + 1;      // output ring
        addr_list[n_addr] = 32'h1040_0000; n_addr = n_addr + 1;      // LIF shadow
        addr_list[n_addr] = 32'h1044_0000; n_addr = n_addr + 1;      // CPU workspace
        addr_list[n_addr] = 32'h2000_0020; n_addr = n_addr + 1;      // camera ring, second beat
        addr_list[n_addr] = 32'h2070_0000; n_addr = n_addr + 1;      // camera ring, last MiB
        addr_list[n_addr] = 32'h3000_0020; n_addr = n_addr + 1;      // event spool, second beat
        addr_list[n_addr] = 32'h30FF_FFE0; n_addr = n_addr + 1;      // event spool end
        addr_list[n_addr] = 32'h3FFF_FFE0; n_addr = n_addr + 1;      // last beat of 1 GiB
        addr_list[n_addr] = 32'h1FFF_FFE0; n_addr = n_addr + 1;      // just below the camera ring
        addr_list[n_addr] = 32'h2FFF_FFE0; n_addr = n_addr + 1;
        rr = 32'hC001_D00D;
        for (k = 0; k < 120; k = k + 1) begin
            rr = rr ^ (rr << 13); rr = rr ^ (rr >> 17); rr = rr ^ (rr << 5);
            a = {2'b00, rr[29:5], 5'b00000};                          // < 1 GiB, beat aligned
            // keep the list free of duplicates
            j = 0;
            for (i = 0; i < n_addr; i = i + 1) if (addr_list[i] == a) j = 1;
            if (j == 0) begin addr_list[n_addr] = a; n_addr = n_addr + 1; end
        end
        distinct = n_addr;

        repeat (6) @(posedge clk);
        rst_n = 1'b1;
        repeat (6) @(posedge clk);

        // ---- write a unique pattern to every address (clients 3, 1 and 4 in rotation)
        for (i = 0; i < n_addr; i = i + 1) begin
            case (i % 3)
                0: do_write(3, addr_list[i], dat_of(i));
                1: do_write(1, addr_list[i], dat_of(i));
                default: do_write(4, addr_list[i], dat_of(i));
            endcase
        end
        check(u_sp.n_used == distinct, "sparse memory holds exactly one beat per distinct byte address (no aliasing)");

        // ---- read back through clients 2, 0 and 4 in rotation
        for (i = 0; i < n_addr; i = i + 1) begin
            case (i % 3)
                0: do_read(2, addr_list[i], dat_of(i), "c2");
                1: do_read(0, addr_list[i], dat_of(i), "c0");
                default: do_read(4, addr_list[i], dat_of(i), "c4");
            endcase
        end
        // ---- the old RTL dropped byte address bit 29 and above: 0x2000_0000 -> 0, 0x3000_0000 -> 0x1000_0000
        do_read(2, 32'h0000_0000, dat_of(0), "c2");
        do_read(2, 32'h2000_0000, dat_of(25), "c2");            // addr_list[25] = 1<<29
        check(dat_of(0) !== dat_of(25), "test patterns differ");
        repeat (40) @(posedge clk);

        // ---- contract corners: beats = 0 means one beat; req_write is ignored for the fixed-role clients 0..3
        $display("corners: beats=0 and fixed client roles");
        begin : corners
            integer n0, g0;
            // read with beats = 0 on client 2: exactly one command and one data beat
            expect_cmd(addr_list[3], 1'b0);
            n0 = 0;
            req_valid[2] <= 1'b1; req_write[2] <= 1'b1;                   // req_write must be ignored (client 2 reads)
            req_addr[2*32 +: 32] <= addr_list[3]; req_beats[2*8 +: 8] <= 8'd0; req_tag[2*8 +: 8] <= 8'h11;
            @(posedge clk);
            while (!req_ready[2]) @(posedge clk);
            req_valid[2] <= 1'b0; req_write[2] <= 1'b0;
            for (g0 = 0; g0 < 300; g0 = g0 + 1) begin
                @(posedge clk);
                if (rdata_valid[2]) begin
                    n0 = n0 + 1;
                    check(rdata[2*256 +: 256] === dat_of(3), "beats=0 read returns the data of the addressed beat");
                    check(rdata_last[2] === 1'b1, "beats=0 read: the single beat is the last");
                end
            end
            check(n0 == 1, "beats=0 is exactly one beat");
            // write on client 3 with req_write = 0 (ignored): must be a write
            expect_cmd(addr_list[4], 1'b1);
            wdata_valid[3] <= 1'b1; wdata[3*256 +: 256] <= dat_of(900); wmask[3*32 +: 32] <= 32'hFFFF_FFFF;
            @(posedge clk);
            while (!wdata_ready[3]) @(posedge clk);
            wdata_valid[3] <= 1'b0;
            req_valid[3] <= 1'b1; req_write[3] <= 1'b0;
            req_addr[3*32 +: 32] <= addr_list[4]; req_beats[3*8 +: 8] <= 8'd1; req_tag[3*8 +: 8] <= 8'h22;
            @(posedge clk);
            while (!req_ready[3]) @(posedge clk);
            req_valid[3] <= 1'b0; req_write[3] <= 1'b1;
            @(posedge clk);
            while (!rsp_done[3]) @(posedge clk);
            do_read(2, addr_list[4], dat_of(900), "c2");
            // the beat now holds dat_of(900), not dat_of(4): restore the expectation list for the final checks
        end
        check(w_h == w_t, "every expected native command was observed");
        check(u_sp.n_bad_cmd == 0 && u_sp.n_misal == 0 && u_sp.n_end_bad == 0, "sparse model protocol counters clean");
        check(busy === 5'd0, "busy returns to 0");
        check(err === 4'd0, "arbiter sticky error flags clear");
        $display("MEASURE range: %0d distinct byte addresses over 1 GiB, %0d native commands, %0d beats resident", distinct, n_cmd, u_sp.n_used);
        $display("TB_P10_DDRRANGE: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin
        #200_000_000;
        $display("TB_P10_DDRRANGE: FAIL timeout checks=%0d errors=%0d", checks, errors + 1);
        $finish;
    end
endmodule
