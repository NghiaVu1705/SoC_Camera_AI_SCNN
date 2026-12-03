`timescale 1ns/1ps
// tb_p10_fifo_style - memory-style equivalence TB of eits_p10_fifo (WP-MEM, contract S3.1 MR-1..MR-6, D-24, D-38).
//
// ONE stimulus per geometry is applied, cycle by cycle, to
//   ref   an independent behavioural queue written in this file (the specification of the module: FWFT, level,
//         full/empty flags, not pop-aware wr_ready, reset clears the FIFO),
//   D0    eits_p10_fifo STYLE=0  (flip-flop array, "registers")
//   D1    eits_p10_fifo STYLE=1  (block RAM, synchronous read + look-ahead address + bypass of the previous write)
//   D2    eits_p10_fifo STYLE=2  (default, rule MR-3: block RAM iff W x D >= 380 x ceil(W/36)); the style it resolved
//         to is checked against the selection of contract S3.1 MR-5 for the six instances of the lane-D subsystem
//   D3    (geometries that MR-3 maps to block RAM: u_rsp2, u_rq and a 36 x 256 case) p10fs_cellfifo: the same FWFT FIFO built
//         around explicit vendor cells (SDPX9B, or SDPB 16 bit for W <= 16)
//         from $GOWIN/simlib/gw5a/prim_sim.v, connected exactly as GowinSynthesis connects the inferred array
//         (READ_MODE 0, CEB = 1, OCE = 0, RESET = 0, ADA = {wr_ptr, byte enables = 1}, ADB = {read address})
//   D4    (same geometries) p10fs_cellfifo with POISON = 1: the RAM output of every cycle in which the read collided with a write of the
//         same address is replaced by its complement.  Whatever a real cell returns for read-during-write (old
//         contents, new contents, garbage) must not matter: any collision that the bypass does not cover would leak
//         the poison into rd_data.
//   D5    (only with -DP10FS_OLD) the unmodified pre-WP-MEM module, renamed eits_p10_fifo_old: direct old/new check.
//   D6    (only with -DP10FS_NET -DP10FS_NETMOD=<module>, single-geometry top) a GowinSynthesis netlist (.vg) of an
//         eits_p10_fifo wrapper with the same port names, simulated with the same vendor cell models: proves that the
//         mapped design (LUT/ALU/DFF cells + SDPB/SDPX9B) behaves like the RTL.  run_p10_fifo_style.sh --netlist builds it.
// All outputs of every DUT are compared with the reference in every cycle (rd_data only while rd_valid = 1: the module
// does not define it otherwise).  The stimulus covers: empty -> write -> immediate read (read in the first visible
// cycle), one entry, pointer wrap, full (writes held while wr_ready = 0, read at full), simultaneous read and write at
// level 1 / middle / DEPTH-1, resets with data inside and with a simultaneous write, and 100,000 random cycles per
// geometry in 17 traffic profiles (+SCALE=<percent> shortens the random part for quick checks; the regression runs 100).  Coverage counters must all be non-zero.  A separate probe documents what the cell
// model does for read-during-write and that its read register only moves on CLKB.
// Fixed seeds.  Prints "TB_P10_FIFOSTYLE: PASS checks=N errors=0" or FAIL; exit status 1 on FAIL.
// Needs prim_sim.v (GSR instance below); never uses src/rtl_p10/sim/DPB.v.

// ------------------------------------------------------------------------------------------------ vendor-cell FIFO
module p10fs_cellfifo #(
    parameter integer WIDTH  = 265,
    parameter integer AW     = 5,       // 1 .. 8
    parameter integer POISON = 0
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [WIDTH-1:0] wr_data,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [WIDTH-1:0] rd_data,
    output wire [AW:0]      level,
    output wire             empty,
    output wire             full
);
    localparam integer DEPTH  = 1 << AW;
    localparam integer NARROW = (WIDTH <= 16) ? 1 : 0;
    localparam integer SW     = NARROW ? 16 : 36;                 // data bits per cell
    localparam integer NC     = (WIDTH + SW - 1) / SW;

    reg [AW-1:0] wr_ptr, rd_ptr;
    reg [AW:0]   count;
    assign wr_ready = (count != DEPTH);
    assign rd_valid = (count != 0);
    assign level    = count;
    assign empty    = (count == 0);
    assign full     = (count == DEPTH);
    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;
    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr <= {AW{1'b0}}; rd_ptr <= {AW{1'b0}}; count <= {(AW+1){1'b0}};
        end else begin
            if (do_wr) wr_ptr <= wr_ptr + 1'b1;
            if (do_rd) rd_ptr <= rd_ptr + 1'b1;
            case ({do_wr, do_rd})
                2'b10:   count <= count + 1'b1;
                2'b01:   count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end

    wire [AW-1:0]     ra = rd_ptr + do_rd;                       // read address = read pointer of the next cycle
    wire              we = rst_n && do_wr;
    wire [NC*SW-1:0]  di = {{(NC*SW-WIDTH){1'b0}}, wr_data};
    wire [NC*SW-1:0]  dq;
    wire [13:0]       ada, adb;
    generate
        if (NARROW) begin : g_n
            // SDPB, BIT_WIDTH 16: word address in [13:4], byte enables in [1:0]
            assign ada = {{(10-AW){1'b0}}, wr_ptr, 2'b00, 2'b11};
            assign adb = {{(10-AW){1'b0}}, ra,     4'b0000};
        end else begin : g_w
            // SDPX9B, BIT_WIDTH 36: word address in [13:5], byte enables in [3:0]
            assign ada = {{(9-AW){1'b0}}, wr_ptr, 1'b0, 4'b1111};
            assign adb = {{(9-AW){1'b0}}, ra,     5'b00000};
        end
    endgenerate
    genvar g;
    generate
        for (g = 0; g < NC; g = g + 1) begin : g_c
            if (NARROW) begin : g_sdpb
                wire [31:0] do32;
                SDPB #(.READ_MODE(1'b0), .BIT_WIDTH_0(16), .BIT_WIDTH_1(16), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000),
                       .RESET_MODE("SYNC")) u_c (
                    .DO(do32), .DI({16'd0, di[g*SW +: SW]}), .BLKSELA(3'b000), .BLKSELB(3'b000),
                    .ADA(ada), .ADB(adb), .CLKA(clk), .CLKB(clk), .CEA(we), .CEB(1'b1), .OCE(1'b0), .RESET(1'b0));
                assign dq[g*SW +: SW] = do32[15:0];
            end else begin : g_x9
                SDPX9B #(.READ_MODE(1'b0), .BIT_WIDTH_0(36), .BIT_WIDTH_1(36), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000),
                         .RESET_MODE("SYNC")) u_c (
                    .DO(dq[g*SW +: SW]), .DI(di[g*SW +: SW]), .BLKSELA(3'b000), .BLKSELB(3'b000),
                    .ADA(ada), .ADB(adb), .CLKA(clk), .CLKB(clk), .CEA(we), .CEB(1'b1), .OCE(1'b0), .RESET(1'b0));
            end
        end
    endgenerate

    reg [WIDTH-1:0] byp_d;
    reg             byp_v;
    always @(posedge clk) begin
        byp_d <= wr_data;
        if (!rst_n) byp_v <= 1'b0;
        else        byp_v <= do_wr && (wr_ptr == ra);
    end
    wire [WIDTH-1:0] ram_q = dq[WIDTH-1:0] ^ ((POISON != 0 && byp_v) ? {WIDTH{1'b1}} : {WIDTH{1'b0}});
    assign rd_data = byp_v ? byp_d : ram_q;
endmodule

// ------------------------------------------------------------------------------------------------ one geometry
module p10fs_bench #(
    parameter integer WIDTH      = 265,
    parameter integer AW         = 5,
    parameter integer EXP_BRAM   = 1,        // style that rule MR-3 / contract MR-5 selects for this geometry
    parameter integer CELLS      = 1,        // 1: also run the two explicit vendor-cell FIFOs (slow: one cell model per 36 bits)
    parameter integer NRAND      = 100000,   // random cycles
    parameter [31:0]  SEED       = 32'h2545F491
) (
    input  wire         clk,
    output reg          done,
    output reg [31:0]   checks,
    output reg [31:0]   errors,
    output reg [31:0]   cov_bad                // number of coverage items that stayed at zero
);
    localparam integer DEPTH = 1 << AW;
    localparam [AW:0]  DEPTHV = DEPTH;

    reg                 rst_n;
    reg                 wr_valid;
    reg  [WIDTH-1:0]    wr_data;
    reg                 rd_ready;

    // ---- DUTs
    wire        wr_ready_0, rd_valid_0, empty_0, full_0;  wire [WIDTH-1:0] rd_data_0;  wire [AW:0] level_0;
    wire        wr_ready_1, rd_valid_1, empty_1, full_1;  wire [WIDTH-1:0] rd_data_1;  wire [AW:0] level_1;
    wire        wr_ready_2, rd_valid_2, empty_2, full_2;  wire [WIDTH-1:0] rd_data_2;  wire [AW:0] level_2;
    wire        wr_ready_3, rd_valid_3, empty_3, full_3;  wire [WIDTH-1:0] rd_data_3;  wire [AW:0] level_3;
    wire        wr_ready_4, rd_valid_4, empty_4, full_4;  wire [WIDTH-1:0] rd_data_4;  wire [AW:0] level_4;

    eits_p10_fifo #(.WIDTH(WIDTH), .AW(AW), .DEPTH(DEPTHV), .STYLE(0)) d0 (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_0), .wr_data(wr_data),
        .rd_valid(rd_valid_0), .rd_ready(rd_ready), .rd_data(rd_data_0), .level(level_0), .empty(empty_0), .full(full_0));
    eits_p10_fifo #(.WIDTH(WIDTH), .AW(AW), .DEPTH(DEPTHV), .STYLE(1)) d1 (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_1), .wr_data(wr_data),
        .rd_valid(rd_valid_1), .rd_ready(rd_ready), .rd_data(rd_data_1), .level(level_1), .empty(empty_1), .full(full_1));
    eits_p10_fifo #(.WIDTH(WIDTH), .AW(AW), .DEPTH(DEPTHV)) d2 (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_2), .wr_data(wr_data),
        .rd_valid(rd_valid_2), .rd_ready(rd_ready), .rd_data(rd_data_2), .level(level_2), .empty(empty_2), .full(full_2));
    generate
        if (CELLS != 0) begin : g_cells
            p10fs_cellfifo #(.WIDTH(WIDTH), .AW(AW), .POISON(0)) d3 (
                .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_3), .wr_data(wr_data),
                .rd_valid(rd_valid_3), .rd_ready(rd_ready), .rd_data(rd_data_3), .level(level_3), .empty(empty_3), .full(full_3));
            p10fs_cellfifo #(.WIDTH(WIDTH), .AW(AW), .POISON(1)) d4 (
                .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_4), .wr_data(wr_data),
                .rd_valid(rd_valid_4), .rd_ready(rd_ready), .rd_data(rd_data_4), .level(level_4), .empty(empty_4), .full(full_4));
        end else begin : g_nocells
            assign {wr_ready_3, rd_valid_3, empty_3, full_3, rd_data_3, level_3} = {4'bzzzz, {WIDTH{1'bz}}, {(AW+1){1'bz}}};
            assign {wr_ready_4, rd_valid_4, empty_4, full_4, rd_data_4, level_4} = {4'bzzzz, {WIDTH{1'bz}}, {(AW+1){1'bz}}};
        end
    endgenerate
`ifdef P10FS_OLD
    wire        wr_ready_5, rd_valid_5, empty_5, full_5;  wire [WIDTH-1:0] rd_data_5;  wire [AW:0] level_5;
    eits_p10_fifo_old #(.WIDTH(WIDTH), .AW(AW), .DEPTH(DEPTHV)) d5 (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_5), .wr_data(wr_data),
        .rd_valid(rd_valid_5), .rd_ready(rd_ready), .rd_data(rd_data_5), .level(level_5), .empty(empty_5), .full(full_5));
`endif
`ifdef P10FS_NET
    wire        wr_ready_6, rd_valid_6, empty_6, full_6;  wire [WIDTH-1:0] rd_data_6;  wire [AW:0] level_6;
    `P10FS_NETMOD d6 (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready_6), .wr_data(wr_data),
        .rd_valid(rd_valid_6), .rd_ready(rd_ready), .rd_data(rd_data_6), .level(level_6), .empty(empty_6), .full(full_6));
`endif

    // ---- reference model (blocking assignments; sampled with the same inputs as the DUTs at every posedge)
    reg [WIDTH-1:0] rmem [0:DEPTH-1];
    integer rcount, rhead, rtail;
    reg     armed;                       // first reset seen
    reg     prev_acc;                    // an accepted write happened in the previous cycle
    reg     rw_acc, rr_acc;

    // ---- coverage
    integer cv_empty_wr, cv_imm_read, cv_collide, cv_collide_pop, cv_wrap_w, cv_wrap_r, cv_full, cv_full_rej, cv_full_rd;
    integer cv_sim_l1, cv_sim_mid, cv_sim_dm1, cv_rst_data, cv_rst_wr, cv_one, cv_bypass_idle;
    integer cv_wr_acc, cv_rd_acc;

    integer rnext;                       // reference "next read index"
    always @(posedge clk) begin
        if (!rst_n) begin
            if (rcount > 0)  cv_rst_data = cv_rst_data + 1;
            if (wr_valid)    cv_rst_wr   = cv_rst_wr + 1;
            rcount = 0; rhead = 0; rtail = 0; prev_acc = 1'b0; armed = 1'b1;
        end else if (armed) begin
            rw_acc = wr_valid && (rcount != DEPTH);
            rr_acc = (rcount != 0) && rd_ready;
            // coverage (all computed from the reference state, before the update)
            if (rw_acc && rcount == 0)                         cv_empty_wr = cv_empty_wr + 1;
            if (rr_acc && prev_acc && rcount == 1)             cv_imm_read = cv_imm_read + 1;
            rnext = (rhead + (rr_acc ? 1 : 0)) % DEPTH;
            if (rw_acc && rtail == rnext)                      cv_collide  = cv_collide + 1;
            if (rw_acc && rtail == rnext && rr_acc)            cv_collide_pop = cv_collide_pop + 1;
            if (rw_acc && rtail == rnext && !rr_acc && rcount == 0) cv_bypass_idle = cv_bypass_idle + 1;
            if (rw_acc && rtail == DEPTH-1)                    cv_wrap_w = cv_wrap_w + 1;
            if (rr_acc && rhead == DEPTH-1)                    cv_wrap_r = cv_wrap_r + 1;
            if (rcount == DEPTH)                               cv_full = cv_full + 1;
            if (wr_valid && rcount == DEPTH)                   cv_full_rej = cv_full_rej + 1;
            if (rr_acc && rcount == DEPTH)                     cv_full_rd = cv_full_rd + 1;
            if (rw_acc && rr_acc && rcount == 1)               cv_sim_l1 = cv_sim_l1 + 1;
            if (rw_acc && rr_acc && rcount == DEPTH/2 && DEPTH > 2) cv_sim_mid = cv_sim_mid + 1;
            if (rw_acc && rr_acc && rcount == DEPTH-1 && DEPTH > 2) cv_sim_dm1 = cv_sim_dm1 + 1;
            if (rw_acc && rcount == 0 && !rd_ready)            cv_one = cv_one + 1;
            if (rw_acc) cv_wr_acc = cv_wr_acc + 1;
            if (rr_acc) cv_rd_acc = cv_rd_acc + 1;
            // update
            if (rw_acc) begin rmem[rtail] = wr_data; rtail = (rtail + 1) % DEPTH; end
            if (rr_acc) rhead = (rhead + 1) % DEPTH;
            rcount = rcount + (rw_acc ? 1 : 0) - (rr_acc ? 1 : 0);
            prev_acc = rw_acc;
        end
    end

    // ---- comparison at every falling edge (the outputs depend on state only)
    task automatic cmp_dut(input integer id, input w_rdy, input r_vld, input [AW:0] lvl, input emp, input ful, input [WIDTH-1:0] dat);
        reg e_wr, e_rv, e_emp, e_ful;
        reg [AW:0] e_lvl;
        begin
            e_wr  = (rcount != DEPTH);
            e_rv  = (rcount != 0);
            e_lvl = rcount;
            e_emp = (rcount == 0);
            e_ful = (rcount == DEPTH);
            checks = checks + 5;
            if (w_rdy !== e_wr)  begin errors = errors + 1; if (errors < 20) $display("FAIL: D%0d wr_ready  %b exp %b (W=%0d AW=%0d t=%0t)", id, w_rdy, e_wr, WIDTH, AW, $time); end
            if (r_vld !== e_rv)  begin errors = errors + 1; if (errors < 20) $display("FAIL: D%0d rd_valid  %b exp %b (W=%0d AW=%0d t=%0t)", id, r_vld, e_rv, WIDTH, AW, $time); end
            if (lvl   !== e_lvl) begin errors = errors + 1; if (errors < 20) $display("FAIL: D%0d level    %0d exp %0d (W=%0d AW=%0d t=%0t)", id, lvl, e_lvl, WIDTH, AW, $time); end
            if (emp   !== e_emp) begin errors = errors + 1; if (errors < 20) $display("FAIL: D%0d empty    %b exp %b (W=%0d AW=%0d t=%0t)", id, emp, e_emp, WIDTH, AW, $time); end
            if (ful   !== e_ful) begin errors = errors + 1; if (errors < 20) $display("FAIL: D%0d full     %b exp %b (W=%0d AW=%0d t=%0t)", id, ful, e_ful, WIDTH, AW, $time); end
            if (rcount != 0) begin                // rd_data is only defined while rd_valid = 1
                checks = checks + 1;
                if (dat !== rmem[rhead]) begin
                    errors = errors + 1;
                    if (errors < 20) $display("FAIL: D%0d rd_data  mismatch at head %0d (W=%0d AW=%0d t=%0t) got %h exp %h", id, rhead, WIDTH, AW, $time, dat, rmem[rhead]);
                end
            end
        end
    endtask
    always @(negedge clk) begin
        if (armed) begin
            cmp_dut(0, wr_ready_0, rd_valid_0, level_0, empty_0, full_0, rd_data_0);
            cmp_dut(1, wr_ready_1, rd_valid_1, level_1, empty_1, full_1, rd_data_1);
            cmp_dut(2, wr_ready_2, rd_valid_2, level_2, empty_2, full_2, rd_data_2);
            if (CELLS != 0) begin
                cmp_dut(3, wr_ready_3, rd_valid_3, level_3, empty_3, full_3, rd_data_3);
                cmp_dut(4, wr_ready_4, rd_valid_4, level_4, empty_4, full_4, rd_data_4);
            end
`ifdef P10FS_OLD
            cmp_dut(5, wr_ready_5, rd_valid_5, level_5, empty_5, full_5, rd_data_5);
`endif
`ifdef P10FS_NET
            cmp_dut(6, wr_ready_6, rd_valid_6, level_6, empty_6, full_6, rd_data_6);
`endif
        end
    end

    // ---- PRNG (xorshift32, simulator independent)
    reg [31:0] rng;
    task automatic rnd(output [31:0] v);
        reg [31:0] x;
        begin
            x = rng; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rng = x; v = x;
        end
    endtask
    task automatic rnd_word(output [WIDTH-1:0] w);
        integer k;
        reg [31:0] v;
        begin
            w = {WIDTH{1'b0}};
            for (k = 0; k < WIDTH; k = k + 32) begin
                rnd(v);
                w = w ^ ({{(WIDTH > 32 ? WIDTH - 32 : 1){1'b0}}, v} << k);
            end
        end
    endtask

    // ---- stimulus
    reg [WIDTH-1:0] hold_data;
    reg             hold_pending;
    task automatic cycle(input w, input r, input fresh);     // fresh = 0: a source that holds the data of a refused write
        reg [WIDTH-1:0] nd;
        begin
            rnd_word(nd);
            if (w && !fresh && hold_pending) nd = hold_data;
            wr_valid = w;
            wr_data  = nd;
            rd_ready = r;
            hold_pending = w && (rcount == DEPTH);           // refused at the coming edge (the reference state is that of the edge)
            hold_data    = nd;
            @(posedge clk);
            #1;
        end
    endtask
    task automatic do_reset(input integer ncyc, input w, input r);
        integer k;
        begin
            rst_n = 1'b0;
            for (k = 0; k < ncyc; k = k + 1) cycle(w, r, 1);
            rst_n = 1'b1;
        end
    endtask
    task automatic idle(input integer n);
        integer k;
        begin for (k = 0; k < n; k = k + 1) cycle(0, 0, 1); end
    endtask
    task automatic profile(input integer pw, input integer pr, input integer n, input integer fresh, input integer rstperm);
        integer k;
        reg [31:0] a, b, c;
        begin
            for (k = 0; k < n; k = k + 1) begin
                rnd(a); rnd(b); rnd(c);
                cycle(((a >> 3) % 100) < pw, ((b >> 3) % 100) < pr, fresh);
                if (rstperm > 0 && ((c >> 3) % rstperm) == 0) do_reset(1 + (c >> 20) % 3, ((a >> 9) % 2), ((b >> 9) % 2));
            end
        end
    endtask

    integer ph, i, j;
    integer nleft;
    integer nrand_eff, scale_pct;
    integer pw_t [0:16];
    integer pr_t [0:16];
    integer n_t  [0:16];
    initial begin
        done = 1'b0; checks = 0; errors = 0; cov_bad = 0;
        rst_n = 1'b0; wr_valid = 1'b0; wr_data = {WIDTH{1'b0}}; rd_ready = 1'b0;
        armed = 1'b0; prev_acc = 1'b0; rcount = 0; rhead = 0; rtail = 0; rw_acc = 1'b0; rr_acc = 1'b0;
        hold_pending = 1'b0; hold_data = {WIDTH{1'b0}};
        rng = SEED;
        cv_empty_wr = 0; cv_imm_read = 0; cv_collide = 0; cv_collide_pop = 0; cv_wrap_w = 0; cv_wrap_r = 0; cv_full = 0; cv_full_rej = 0; cv_full_rd = 0;
        cv_sim_l1 = 0; cv_sim_mid = 0; cv_sim_dm1 = 0; cv_rst_data = 0; cv_rst_wr = 0; cv_one = 0; cv_bypass_idle = 0; cv_wr_acc = 0; cv_rd_acc = 0;
        @(posedge clk); #1;
        do_reset(3, 0, 0);

        // ---------------- directed
        // D-a: empty -> write -> immediate read (the word is read in the first cycle in which it is visible)
        cycle(1, 0, 1);                 // write into the empty FIFO
        cycle(0, 1, 1);                 // read it immediately
        cycle(0, 0, 1);
        cycle(0, 1, 1);                 // read of an empty FIFO: nothing happens
        // D-b: same-cycle write + read pairs back to back (write of A, then read A while writing B, ...)
        cycle(1, 0, 1);
        for (i = 0; i < 3 * DEPTH + 5; i = i + 1) cycle(1, 1, 1);
        cycle(0, 1, 1); cycle(0, 1, 1); cycle(0, 1, 1);
        // D-c: one entry that waits several cycles, then goes out together with a new write
        cycle(1, 0, 1); idle(3); cycle(1, 1, 1); idle(2); cycle(0, 1, 1);
        // D-d: fill to full with continuous writes, keep writing (refused), then read at full with a write pending
        for (i = 0; i < DEPTH + 4; i = i + 1) cycle(1, 0, 0);
        cycle(1, 1, 0);                 // read at full with a write offered in the same cycle (refused: not pop-aware)
        cycle(1, 1, 0);                 // now accepted together with a read
        for (i = 0; i < 2 * DEPTH; i = i + 1) cycle(0, 1, 1);
        // D-e: wrap: one-in-one-out for several times the depth, with idle gaps of 0..3
        for (i = 0; i < 4 * DEPTH + 3; i = i + 1) begin
            cycle(1, 0, 1); for (j = 0; j < (i % 4); j = j + 1) cycle(0, 0, 1); cycle(0, 1, 1);
        end
        // D-f: simultaneous read/write held at level 1, in the middle and at DEPTH-1
        for (i = 0; i < 4; i = i + 1) cycle(1, 0, 1);
        for (i = 0; i < 12; i = i + 1) cycle(1, 1, 1);          // level stays at 4 (or DEPTH if smaller)
        for (i = 0; i < DEPTH; i = i + 1) cycle(1, 0, 1);       // to full
        for (i = 0; i < 3; i = i + 1) cycle(0, 1, 1);           // DEPTH-3 or so
        for (i = 0; i < 16; i = i + 1) cycle(1, 1, 1);
        cycle(0, 1, 1); cycle(0, 1, 1);
        for (i = 0; i < DEPTH; i = i + 1) cycle(0, 1, 1);       // drain
        // D-h: simultaneous read/write held at half full and at DEPTH-1 (scale-independent coverage of those levels)
        for (i = 0; i < DEPTH/2; i = i + 1) cycle(1, 0, 1);
        for (i = 0; i < 12; i = i + 1) cycle(1, 1, 1);
        for (i = DEPTH/2; i < DEPTH-1; i = i + 1) cycle(1, 0, 1);
        for (i = 0; i < 12; i = i + 1) cycle(1, 1, 1);
        for (i = 0; i < DEPTH; i = i + 1) cycle(0, 1, 1);
        // D-g: reset with data inside, reset with a simultaneous write, then the first write after reset read at once
        for (i = 0; i < 5; i = i + 1) cycle(1, 0, 1);
        do_reset(1, 1, 0);
        cycle(1, 0, 1); cycle(0, 1, 1); idle(2);
        for (i = 0; i < DEPTH; i = i + 1) cycle(1, 0, 1);
        do_reset(2, 1, 1);
        cycle(1, 1, 1); cycle(1, 1, 1); cycle(0, 1, 1); cycle(0, 1, 1);
        idle(2);

        // ---------------- random: NRAND cycles in 17 profiles (write %, read %, cycles)
        pw_t[0] = 100; pr_t[0] = 100; pw_t[1] = 100; pr_t[1] = 0;   pw_t[2] = 0;  pr_t[2] = 100; pw_t[3] = 50; pr_t[3] = 50;
        pw_t[4] = 90;  pr_t[4] = 30;  pw_t[5] = 30;  pr_t[5] = 90;  pw_t[6] = 10; pr_t[6] = 10;  pw_t[7] = 70; pr_t[7] = 70;
        pw_t[8] = 1;   pr_t[8] = 100; pw_t[9] = 100; pr_t[9] = 1;   pw_t[10] = 60; pr_t[10] = 60; pw_t[11] = 20; pr_t[11] = 80;
        pw_t[12] = 80; pr_t[12] = 20; pw_t[13] = 40; pr_t[13] = 100; pw_t[14] = 100; pr_t[14] = 40; pw_t[15] = 5; pr_t[15] = 50;
        pw_t[16] = 55; pr_t[16] = 45;
        // +SCALE=<percent> shortens the random part (default 100 = NRAND cycles per geometry; quick checks only)
        scale_pct = 100;
        if ($value$plusargs("SCALE=%d", scale_pct)) begin
            if (scale_pct < 1) scale_pct = 1;
        end
        nrand_eff = (NRAND / 100) * scale_pct;
        nleft = nrand_eff;
        for (ph = 0; ph < 17; ph = ph + 1) begin
            n_t[ph] = (ph == 16) ? nleft : (nrand_eff / 17);
            nleft = nleft - n_t[ph];
        end
        for (ph = 0; ph < 17; ph = ph + 1) begin
            // even profiles: a source that holds its data while a write is refused, odd profiles: new data every cycle
            // (a refused word is dropped); every third profile also issues random resets
            profile(pw_t[ph], pr_t[ph], n_t[ph], (ph % 2), (ph % 3 == 2) ? 700 : 0);
        end
        do_reset(1, 0, 0);
        idle(DEPTH + 3);

        // ---------------- coverage: every item must have been exercised
        cov_bad = 0;
        if (cv_empty_wr == 0)   begin cov_bad = cov_bad + 1; $display("COVER-MISS: empty->write (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_imm_read == 0)   begin cov_bad = cov_bad + 1; $display("COVER-MISS: immediate read of the word written in the previous cycle (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_collide == 0)    begin cov_bad = cov_bad + 1; $display("COVER-MISS: read/write address collision (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_collide_pop == 0) begin cov_bad = cov_bad + 1; $display("COVER-MISS: collision with a simultaneous pop (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_bypass_idle == 0) begin cov_bad = cov_bad + 1; $display("COVER-MISS: collision into an empty FIFO without pop (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_wrap_w == 0)     begin cov_bad = cov_bad + 1; $display("COVER-MISS: write pointer wrap (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_wrap_r == 0)     begin cov_bad = cov_bad + 1; $display("COVER-MISS: read pointer wrap (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_full == 0)       begin cov_bad = cov_bad + 1; $display("COVER-MISS: full (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_full_rej == 0)   begin cov_bad = cov_bad + 1; $display("COVER-MISS: write refused at full (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_full_rd == 0)    begin cov_bad = cov_bad + 1; $display("COVER-MISS: read at full (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_sim_l1 == 0)     begin cov_bad = cov_bad + 1; $display("COVER-MISS: simultaneous read/write at level 1 (W=%0d AW=%0d)", WIDTH, AW); end
        if (DEPTH > 2 && cv_sim_mid == 0) begin cov_bad = cov_bad + 1; $display("COVER-MISS: simultaneous read/write at mid level (W=%0d AW=%0d)", WIDTH, AW); end
        if (DEPTH > 2 && cv_sim_dm1 == 0) begin cov_bad = cov_bad + 1; $display("COVER-MISS: simultaneous read/write at DEPTH-1 (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_rst_data == 0)   begin cov_bad = cov_bad + 1; $display("COVER-MISS: reset with data inside (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_rst_wr == 0)     begin cov_bad = cov_bad + 1; $display("COVER-MISS: reset with a write offered (W=%0d AW=%0d)", WIDTH, AW); end
        if (cv_one == 0)        begin cov_bad = cov_bad + 1; $display("COVER-MISS: single entry waiting (W=%0d AW=%0d)", WIDTH, AW); end
        $display("BENCH W=%0d AW=%0d: wr_acc=%0d rd_acc=%0d empty_wr=%0d imm_read=%0d collide=%0d (with_pop=%0d idle=%0d) wrapW=%0d wrapR=%0d full=%0d refused=%0d rd_at_full=%0d sim(l1/mid/dm1)=%0d/%0d/%0d rst(data/wr)=%0d/%0d one=%0d checks=%0d errors=%0d",
                 WIDTH, AW, cv_wr_acc, cv_rd_acc, cv_empty_wr, cv_imm_read, cv_collide, cv_collide_pop, cv_bypass_idle, cv_wrap_w, cv_wrap_r, cv_full, cv_full_rej, cv_full_rd,
                 cv_sim_l1, cv_sim_mid, cv_sim_dm1, cv_rst_data, cv_rst_wr, cv_one, checks, errors);
        done = 1'b1;
    end

    // ---- the style that D2 resolved to must be the one the contract selects for this instance (MR-3 / MR-5)
    initial begin
        #1;
        checks = checks + 1;
        if (d2.USE_BRAM !== EXP_BRAM) begin
            errors = errors + 1;
            $display("FAIL: STYLE=2 resolved to USE_BRAM=%0d, contract selects %0d (W=%0d AW=%0d)", d2.USE_BRAM, EXP_BRAM, WIDTH, AW);
        end
        checks = checks + 1;
        if (d0.USE_BRAM !== 0 || d1.USE_BRAM !== 1) begin
            errors = errors + 1;
            $display("FAIL: explicit STYLE did not select its branch (d0=%0d d1=%0d)", d0.USE_BRAM, d1.USE_BRAM);
        end
    end
endmodule

// ------------------------------------------------------------------------------------------------ cell probe
// What the vendor cell model does: read latency, READ_MODE 0 output register only moves on CLKB, and the outcome of a
// read of the address that is written in the same cycle.  The FIFO does not depend on that outcome (bypass); the
// probe fixes it down so that a different library revision is noticed.
module p10fs_cellprobe (
    input  wire clk,
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors
);
    reg         we;
    reg  [8:0]  wa, ra;
    reg  [35:0] di;
    wire [35:0] dq;
    wire [13:0] adaw = {wa, 1'b0, 4'b1111};
    wire [13:0] adbr = {ra, 5'b00000};
    SDPX9B #(.READ_MODE(1'b0), .BIT_WIDTH_0(36), .BIT_WIDTH_1(36), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000), .RESET_MODE("SYNC")) u_c (
        .DO(dq), .DI(di), .BLKSELA(3'b000), .BLKSELB(3'b000), .ADA(adaw), .ADB(adbr),
        .CLKA(clk), .CLKB(clk), .CEA(we), .CEB(1'b1), .OCE(1'b0), .RESET(1'b0));
    task automatic chk(input cond, input [8*64-1:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: cell probe: %0s", msg); end
        end
    endtask
    reg [35:0] before_edge, after_edge;
    reg [35:0] old_val, new_val;
    initial begin
        done = 1'b0; checks = 0; errors = 0; we = 1'b0; wa = 9'd0; ra = 9'd0; di = 36'd0;
        repeat (3) @(posedge clk);
        #1;
        // (a) write 0x1_2345_6789 at address 7, read it back one cycle later: latency 1, data intact (all 36 bits)
        we = 1'b1; wa = 9'd7; di = 36'h1_2345_6789; ra = 9'd9;
        @(posedge clk); #1;
        we = 1'b0; ra = 9'd7;
        @(posedge clk); #1;                              // the edge samples address 7
        chk(dq === 36'h1_2345_6789, "read after write: data of address 7 after one clock");
        // (b) the output register only moves on the clock: change the read address, DO must hold until the next edge
        before_edge = dq;
        ra = 9'd9; #3;
        chk(dq === before_edge, "READ_MODE 0 output does not follow ADB combinationally");
        @(posedge clk); #1;
        chk(dq === 36'd0, "address 9 holds the reset contents (INIT = 0)");
        // (c) collision: write NEW at address 7 while reading address 7 in the same cycle: model returns the OLD contents,
        //     the next cycle's read returns NEW
        old_val = 36'h1_2345_6789; new_val = 36'h0_DEAD_BEEF;
        we = 1'b1; wa = 9'd7; di = new_val; ra = 9'd7;
        @(posedge clk); #1;
        we = 1'b0; ra = 9'd7;
        after_edge = dq;
        $display("PROBE: read of the address written in the same cycle returns %s (old=%h new=%h got=%h)",
                 (after_edge === old_val) ? "the OLD contents (read-first)" : (after_edge === new_val) ? "the NEW contents (write-through)" : "OTHER", old_val, new_val, after_edge);
        chk((after_edge === old_val) || (after_edge === new_val), "collision returns old or new contents, never garbage/X");
        @(posedge clk); #1;
        chk(dq === new_val, "read in the cycle after the collision returns the new contents");
        done = 1'b1;
    end
endmodule

// ------------------------------------------------------------------------------------------------ top
module tb_p10_fifo_style;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));                              // vendor cells are gated by GSR.GSRO

    // geometry: (WIDTH, AW, expected style by contract MR-5):
    //   u_rsp2 265 x 32 -> BSRAM, u_rq 12 x 64 -> BSRAM, u_rsp4 265 x 2, u_cq 45 x 4, DMA u_ld_fifo 257 x 8 and u_st_fifo 256 x 8 -> flip-flops
    wire        d0, d1, d2, d3, d4, d5, d6;
    wire [31:0] c0, c1, c2, c3, c4, c5, c6, e0, e1, e2, e3, e4, e5, e6, v0, v1, v2, v3, v4, v5, v6;
    p10fs_bench #(.WIDTH(265), .AW(5), .EXP_BRAM(1), .CELLS(1), .SEED(32'h2545F491)) g0 (.clk(clk), .done(d0), .checks(c0), .errors(e0), .cov_bad(v0));  // u_rsp2
    p10fs_bench #(.WIDTH(12),  .AW(6), .EXP_BRAM(1), .CELLS(1), .SEED(32'h1B873593)) g1 (.clk(clk), .done(d1), .checks(c1), .errors(e1), .cov_bad(v1));  // u_rq
    p10fs_bench #(.WIDTH(265), .AW(1), .EXP_BRAM(0), .CELLS(0), .SEED(32'h9E3779B9)) g2 (.clk(clk), .done(d2), .checks(c2), .errors(e2), .cov_bad(v2));  // u_rsp4
    p10fs_bench #(.WIDTH(45),  .AW(2), .EXP_BRAM(0), .CELLS(0), .SEED(32'h85EBCA6B)) g3 (.clk(clk), .done(d3), .checks(c3), .errors(e3), .cov_bad(v3));  // u_cq
    p10fs_bench #(.WIDTH(257), .AW(3), .EXP_BRAM(0), .CELLS(0), .SEED(32'hC2B2AE35)) g4 (.clk(clk), .done(d4), .checks(c4), .errors(e4), .cov_bad(v4));  // DMA u_ld_fifo
    p10fs_bench #(.WIDTH(256), .AW(3), .EXP_BRAM(0), .CELLS(0), .SEED(32'h27D4EB2F)) g5 (.clk(clk), .done(d5), .checks(c5), .errors(e5), .cov_bad(v5));  // DMA u_st_fifo
    p10fs_bench #(.WIDTH(36),  .AW(8), .EXP_BRAM(1), .CELLS(1), .SEED(32'h165667B1)) g6 (.clk(clk), .done(d6), .checks(c6), .errors(e6), .cov_bad(v6));  // deep: 36 x 256 -> BSRAM
    wire        pdone;
    wire [31:0] pc, pe;
    p10fs_cellprobe probe (.clk(clk), .done(pdone), .checks(pc), .errors(pe));

    integer tot_c, tot_e, tot_v;
    initial begin
        wait (d0 && d1 && d2 && d3 && d4 && d5 && d6 && pdone);
        #20;
        tot_c = c0 + c1 + c2 + c3 + c4 + c5 + c6 + pc;
        tot_e = e0 + e1 + e2 + e3 + e4 + e5 + e6 + pe;
        tot_v = v0 + v1 + v2 + v3 + v4 + v5 + v6;
        // every coverage item that stayed at zero is one error
        tot_c = tot_c + 1;
        tot_e = tot_e + tot_v;
        $display("geometries: u_rsp2 265x32 (c=%0d e=%0d)  u_rq 12x64 (c=%0d e=%0d)  u_rsp4 265x2 (c=%0d e=%0d)  u_cq 45x4 (c=%0d e=%0d)  dma 257x8 (c=%0d e=%0d)  dma 256x8 (c=%0d e=%0d)  36x256 (c=%0d e=%0d)  cell probe (c=%0d e=%0d)  coverage misses=%0d",
                 c0, e0, c1, e1, c2, e2, c3, e3, c4, e4, c5, e5, c6, e6, pc, pe, tot_v);
        $display("TB_P10_FIFOSTYLE: %0s checks=%0d errors=%0d", (tot_e == 0) ? "PASS" : "FAIL", tot_c, tot_e);
        if (tot_e != 0) $fatal(1, "TB_P10_FIFOSTYLE: %0d error(s)", tot_e);
        $finish;
    end
    initial begin
        #200_000_000;                                    // 200 ms of simulated time; the run needs about 1.2 ms
        $display("TB_P10_FIFOSTYLE: FAIL timeout checks=0 errors=1");
        $fatal(1, "TB_P10_FIFOSTYLE: global timeout");
    end
endmodule
