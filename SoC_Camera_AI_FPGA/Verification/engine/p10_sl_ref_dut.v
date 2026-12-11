// p10_sl_ref_dut - contract-derived BEHAVIOURAL reference of the P10 source loader, written by the DV engineer
// from Spec D.12 and contract S3.2 only (never from the author RTL).  Purpose: control run and mutation test of the
// independent testbench tb_p10_source_loader.v (run_source_loader_tb.sh --reference / --mutants).  It is slow, not
// synthesizable and takes one job at a time (the request generator accepts the next job only after the commit);
// it implements every protocol rule the testbench checks:
//   job channel, free pulses (a job waits for its pool), flags/generation protocol, one load beat per cycle with distinct
//   units and ascending rows per unit, per-segment DDR requests in the order of S3.2.1, 2 x 1024 reset sweep, faults
//   0x02 (geometry) 0x07 (DDR error / timeout) 0x09 (load_ready low), sticky, first cause wins, in-order dones (depth 2),
//   sl_busy, progress pulses.
// MUT = n (macro P10_SL_MUT) plants one deliberate bug (see the case list in 'mut_hook' comments); MUT = 0 is the control.
`timescale 1ns/1ps
`ifndef P10_SL_MUT
`define P10_SL_MUT 0
`endif
module p10_sl_ref_dut #(
    parameter integer SLOTS       = 12,
    parameter integer MAXW        = 20,
    parameter integer INIT_SWEEP  = 1,
    parameter integer DMA_TIMEOUT = 1024,
    parameter integer MUT         = `P10_SL_MUT
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          sl_req_valid,
    output reg           sl_req_ready,
    input  wire [2:0]    sl_layout,
    input  wire          sl_pool,
    input  wire [63:0]   sl_gen,
    input  wire [31:0]   sl_src_base,
    input  wire [9:0]    sl_in_h,
    input  wire [9:0]    sl_in_w,
    input  wire [7:0]    sl_cbase,
    input  wire [7:0]    sl_nchan,
    input  wire [5:0]    sl_hp,
    input  wire [5:0]    sl_wp,
    input  wire [15:0]   sl_oy,
    input  wire [15:0]   sl_ox,
    output reg           sl_done_valid,
    input  wire          sl_done_ready,
    input  wire [1:0]    sl_pool_free_pulse,
    output reg           sl_init_done,
    output reg           sl_busy,
    output reg           fault,
    output reg  [7:0]    fault_code,
    output reg           progress,
    output reg  [1:0]    pool_mode_known,
    output reg  [1:0]    pool_mode_load,
    output reg  [1:0]    pool_lease_active,
    output reg  [1:0]    pool_loaded,
    output reg  [127:0]  pool_generation,
    output reg           load_valid,
    input  wire          load_ready,
    output reg           load_pool,
    output reg  [63:0]   load_lease,
    output reg  [63:0]   load_a_ce,
    output reg  [639:0]  load_a_row,
    output reg  [127:0]  load_a_byte_enable,
    output reg  [1023:0] load_a_write_data,
    output reg           rq_valid,
    input  wire          rq_ready,
    output reg  [31:0]   rq_addr,
    output reg  [7:0]    rq_beats,
    input  wire          rd_valid,
    output reg           rd_ready,
    input  wire [255:0]  rd_data,
    input  wire          rd_last,
    input  wire          rd_error
);
    localparam [3:0] ST_SWEEP = 0, ST_IDLE = 1, ST_FETCH = 2, ST_WAITFREE = 3, ST_STREAM = 4, ST_TAIL = 5, ST_DEAD = 6;
    reg [3:0] st;
    // job
    reg [2:0]  j_layout;
    reg        j_pool;
    reg [63:0] j_gen;
    reg [31:0] j_base;
    integer    j_inh, j_inw, j_cbase, j_nch, j_hp, j_wp, j_oy, j_ox;
    // segment list
    integer    seg_c [0:2047];
    integer    seg_y [0:2047];
    integer    seg_a [0:2047];
    integer    seg_n [0:2047];
    integer    seg_b [0:2047];
    integer    nseg, req_i, proc_i, outst, done_req, beat_n, to_cnt;
    reg        seg_bad;
    reg [255:0] beat0, beat1;
    // per unit streams
    reg [15:0] ub_word [0:32*1024-1];
    reg [9:0]  ub_row  [0:32*1024-1];
    integer    ucnt [0:31];
    integer    fcnt [0:31];              // final word count per unit (geometry only)
    integer    strm_t, strm_max, sw_i;
    reg [1:0]  free_q;
    integer    dq_cnt;
    reg        job_busy;
    reg        act_done, fetch_done;     // pool activated / all segments fetched and processed
    reg [7:0]  prow [0:127];
    integer    mrow;

    // ---------------------------------------------------------------- helpers
    function integer sext16(input [15:0] v);
        begin sext16 = v[15] ? (v - 65536) : v; end
    endfunction
    function integer beats_of(input integer a, input integer n);
        begin beats_of = ((a + n - 1) >> 5) - (a >> 5) + 1; end
    endfunction

    task set_fault(input [7:0] code);
        begin
            if (!fault) begin
                fault <= 1'b1; fault_code <= code;
            end else if (MUT == 25) fault_code <= code;           // mut_hook 25: a later cause overwrites the code
            st = ST_DEAD;
        end
    endtask

    // geometry check at accept: returns 1 when the job is outside what this reference supports
    function integer bad_geometry(input [2:0] lay, input integer inh, input integer inw, input integer nch, input integer hp,
                                  input integer wp, input integer ox);
        integer wr, planew, wdmax;
        begin
            bad_geometry = 0;
            if (lay > 6) bad_geometry = 1;
            if (hp > 24 || wp > 2 * MAXW || nch > 128 || hp == 0 || wp == 0 || nch == 0) bad_geometry = 1;
            if (ox < -2) bad_geometry = 1;
            if (lay == 2 && nch > 12) bad_geometry = 1;
            if (lay == 3 && !(hp == 17 && wp == 33 && nch == 3)) bad_geometry = 1;
            if (lay == 4 && !(hp == 17 && wp == 33 && nch == 1)) bad_geometry = 1;
            if (lay == 5 && !(hp == 1 && wp == 20)) bad_geometry = 1;
            if (lay == 6 && !(hp == 1 && wp == 12)) bad_geometry = 1;
            if (lay == 1 && (inw % 8 != 0 || wp % 8 != 0 || ox % 8 != 0 || ox < 0)) bad_geometry = 1;
            if (lay <= 1) begin
                wr = (lay == 1) ? (wp + 15) / 16 : (wp + 1) / 2;
                planew = hp * wr;
                wdmax = ((nch - 1) / 8) * planew + planew - 1;
                if (wdmax >= 1024) bad_geometry = 1;
            end
        end
    endfunction

    // one element of the patch (0 outside the plane); byte or spike bit
    function [7:0] elem_of(input integer yp, input integer xp, input integer si);
        integer y, x, i, b0, o, a;
        reg [7:0] bv;
        begin
            y = j_oy + yp; x = j_ox + xp;
            elem_of = 8'd0;
            if (!(y < 0 || y >= j_inh || x < 0 || x >= j_inw) && seg_b[si] != 0) begin
                a = seg_a[si];
                o = a & 31;
                if (j_layout == 1) i = (x >> 3) - ((j_ox < 0 ? 0 : j_ox) >> 3);
                else i = x - ((j_ox < 0 ? 0 : j_ox));
                b0 = o + i;
                bv = (b0 < 32) ? beat0[8 * b0 +: 8] : beat1[8 * (b0 - 32) +: 8];
                if (j_layout == 1) elem_of = {7'd0, bv[x & 7]};
                else elem_of = bv;
            end
        end
    endfunction

    task push_word(input integer unit, input integer row, input [15:0] w);
        begin
            ub_word[unit * 1024 + ucnt[unit]] = w;
            ub_row[unit * 1024 + ucnt[unit]] = row[9:0];
            ucnt[unit] = ucnt[unit] + 1;
        end
    endtask

    // convert the segment si (beat0/beat1 hold its data) into pool words
    task process_seg(input integer si);
        integer c, yp, k, wr, planew, ww, wd, unit, row, b, xp;
        reg [15:0] w;
        reg [7:0] lo, hi;
        begin
            c = seg_c[si]; yp = seg_y[si];
            if (j_layout == 0) begin
                wr = (j_wp + 1) / 2; planew = j_hp * wr;
                for (k = 0; k < wr; k = k + 1) begin
                    lo = elem_of(yp, 2 * k, si);
                    hi = (2 * k + 1 < j_wp) ? elem_of(yp, 2 * k + 1, si) : 8'd0;
                    w = {hi, lo};
                    if (MUT == 2) w = {lo, hi};                                    // mut_hook 2: bytes swapped in the word
                    wd = (c >> 3) * planew + yp * wr + k;
                    unit = 4 * (c & 7) + (wd >> 10); row = wd & 1023;
                    if (!(MUT == 1 && 2 * k >= 0 && lo == 0 && hi == 0 && elem_pad(yp, 2 * k, si))) push_word(unit, row, w);   // mut_hook 1: padding words not written
                end
            end else if (j_layout == 1) begin
                wr = (j_wp + 15) / 16; planew = j_hp * wr;
                for (k = 0; k < wr; k = k + 1) begin
                    w = 16'd0;
                    for (b = 0; b < 16; b = b + 1)
                        if (16 * k + b < j_wp) w = w | (elem_of(yp, 16 * k + b, si) << ((MUT == 7) ? (15 - b) : b));   // mut_hook 7: bit order
                    wd = (c >> 3) * planew + yp * wr + k;
                    unit = 4 * (c & 7) + (wd >> 10); row = wd & 1023;
                    push_word(unit, row, w);
                end
            end else if (j_layout == 2) begin
                ww = (j_wp + 1) / 2;
                for (k = 0; k < ww; k = k + 1) begin
                    lo = elem_of(yp, 2 * k, si);
                    hi = (2 * k + 1 < j_wp) ? elem_of(yp, 2 * k + 1, si) : 8'd0;
                    w = {hi, lo};
                    unit = 2 * (c - j_cbase) + ((MUT == 3) ? ((yp + 1) & 1) : (yp & 1));             // mut_hook 3: wrong DW unit parity
                    row = ((MUT == 4) ? yp : (yp >> 1)) * ww + k;                                   // mut_hook 4: DW row without >>1
                    push_word(unit, row, w);
                end
            end else if (j_layout == 3 || j_layout == 4) begin
                for (k = 0; k < (j_wp + 1) / 2; k = k + 1) begin
                    lo = elem_of(yp, 2 * k, si);
                    hi = (2 * k + 1 < j_wp) ? elem_of(yp, 2 * k + 1, si) : 8'd0;
                    w = {hi, lo};
                    push_word(4 * c, ((MUT == 5) ? 16 : 17) * yp + k, w);                          // mut_hook 5: STEM row stride 16
                end
            end else begin
                ww = (j_wp + 1) / 2;
                for (k = 0; k < ww; k = k + 1) begin
                    lo = elem_of(0, 2 * k, si);
                    hi = (2 * k + 1 < j_wp) ? elem_of(0, 2 * k + 1, si) : 8'd0;
                    w = {hi, lo};
                    push_word(4 * (c & 7) + ((MUT == 6) ? 1 : 0), (c >> 3) * ww + k, w);           // mut_hook 6: OCR unit offset
                end
            end
        end
    endtask

    // padding test for mut_hook 1: the word is made of columns outside the plane (or of a zero row)
    function elem_pad(input integer yp, input integer xp, input integer si);
        integer y, x0_, x1_;
        begin
            y = j_oy + yp; x0_ = j_ox + xp; x1_ = j_ox + xp + 1;
            elem_pad = (y < 0 || y >= j_inh || (x0_ < 0 && x1_ < 0) || (x0_ >= j_inw)) ? 1'b1 : 1'b0;
        end
    endfunction

    // build the request list of the accepted job in the order of S3.2.1
    task build_segments;
        integer gp, py, lane, ys, c, y, x0, x1, n, a, pitch, k, nplane;
        begin
            nseg = 0; seg_bad = 1'b0;
            pitch = j_inw / 8;
            nplane = (j_nch + 7) / 8;
            if (j_layout <= 1) begin
                if (MUT == 9) begin
                    for (py = 0; py < j_hp; py = py + 1) for (gp = 0; gp < nplane; gp = gp + 1) for (lane = 0; lane < 8; lane = lane + 1) begin   // mut_hook 9: loop order
                        c = 8 * gp + lane; if (c < j_nch) begin seg_c[nseg] = c; seg_y[nseg] = py; nseg = nseg + 1; end
                    end
                end else
                for (gp = 0; gp < nplane; gp = gp + 1) for (py = 0; py < j_hp; py = py + 1) for (lane = 0; lane < 8; lane = lane + 1) begin
                    c = 8 * gp + lane; if (c < j_nch) begin seg_c[nseg] = c; seg_y[nseg] = py; nseg = nseg + 1; end
                end
            end else if (j_layout == 2) begin
                for (ys = 0; ys < j_hp; ys = ys + 1) for (lane = 0; lane < j_nch; lane = lane + 1) begin
                    seg_c[nseg] = j_cbase + lane; seg_y[nseg] = ys; nseg = nseg + 1;
                end
            end else if (j_layout <= 4) begin
                for (ys = 0; ys < j_hp; ys = ys + 1) for (c = 0; c < j_nch; c = c + 1) begin
                    seg_c[nseg] = c; seg_y[nseg] = ys; nseg = nseg + 1;
                end
            end else begin
                for (c = 0; c < j_nch; c = c + 1) begin seg_c[nseg] = c; seg_y[nseg] = 0; nseg = nseg + 1; end
            end
            for (k = 0; k < nseg; k = k + 1) begin
                c = seg_c[k]; y = j_oy + seg_y[k];
                seg_b[k] = 0; seg_a[k] = 0; seg_n[k] = 0;
                x0 = (j_ox < 0) ? 0 : j_ox;
                x1 = (j_ox + j_wp < j_inw) ? (j_ox + j_wp) : j_inw;
                if (!(y < 0 || y >= j_inh) && x1 > x0) begin
                    if (j_layout == 1) begin
                        a = j_base + c * j_inh * pitch + y * pitch + (x0 >> 3);
                        n = ((x1 + 7) >> 3) - (x0 >> 3);
                        if (MUT == 32) begin a = j_base + c * j_inh * (j_inw / 8) + y * j_inw + (x0 >> 3); end   // mut_hook 32: S1 pitch
                    end else begin
                        a = j_base + c * j_inh * j_inw + y * j_inw + x0;
                        n = x1 - x0;
                    end
                    seg_a[k] = a; seg_n[k] = n;
                    seg_b[k] = (MUT == 10) ? 1 : beats_of(a, n);                   // mut_hook 10: always one beat
                    if (beats_of(a, n) > 2) seg_bad = 1'b1;                          // a 64 B window cannot hold a three-beat segment
                end
            end
        end
    endtask

    // final number of stream words of every unit of the accepted job (geometry only)
    task compute_counts;
        integer cc, uu, wr, ww, plane;
        begin
            for (uu = 0; uu < 32; uu = uu + 1) fcnt[uu] = 0;
            if (j_layout <= 1) begin
                wr = (j_layout == 1) ? (j_wp + 15) / 16 : (j_wp + 1) / 2;
                plane = j_hp * wr;
                for (cc = 0; cc < j_nch; cc = cc + 1) fcnt[4 * (cc % 8)] = fcnt[4 * (cc % 8)] + plane;
            end else if (j_layout == 2) begin
                ww = (j_wp + 1) / 2;
                for (cc = 0; cc < j_nch; cc = cc + 1) begin
                    fcnt[2 * cc]     = fcnt[2 * cc]     + ((j_hp + 1) / 2) * ww;
                    fcnt[2 * cc + 1] = fcnt[2 * cc + 1] + (j_hp / 2) * ww;
                end
            end else if (j_layout <= 4) begin
                wr = (j_wp + 1) / 2;
                for (cc = 0; cc < j_nch; cc = cc + 1) fcnt[4 * cc] = fcnt[4 * cc] + j_hp * wr;
            end else begin
                ww = (j_wp + 1) / 2;
                for (cc = 0; cc < j_nch; cc = cc + 1) fcnt[4 * (cc % 8)] = fcnt[4 * (cc % 8)] + ww;
            end
            strm_max = 0;
            for (uu = 0; uu < 32; uu = uu + 1) if (fcnt[uu] > strm_max) strm_max = fcnt[uu];
        end
    endtask

    // one load beat of the stream when every word it writes is already in ub_*
    task stream_step;
        integer uu, t;
        reg [63:0] ce_v;
        reg [639:0] row_v;
        reg [1023:0] dat_v;
        reg [127:0] be_v;
        reg rdy;
        begin
            rdy = 1'b1;
            for (uu = 0; uu < 32; uu = uu + 1)
                if (fcnt[uu] > strm_t && ucnt[uu] <= strm_t) rdy = 1'b0;
            if (strm_t < strm_max && rdy) begin
                ce_v = 64'd0; row_v = 640'd0; dat_v = 1024'd0; be_v = 128'd0;
                t = (MUT == 29) ? (strm_max - 1 - strm_t) : strm_t;
                for (uu = 0; uu < 32; uu = uu + 1) begin
                    if (t < ucnt[uu] && !(MUT == 17 && uu == 0 && t == ucnt[0] - 1)) begin
                        ce_v[j_pool * 32 + uu] = 1'b1;
                        row_v[(j_pool * 32 + uu) * 10 +: 10] = ub_row[uu * 1024 + t];
                        dat_v[(j_pool * 32 + uu) * 16 +: 16] = ub_word[uu * 1024 + t];
                        be_v[(j_pool * 32 + uu) * 2 +: 2] = (MUT == 20 && strm_t == 0) ? 2'b01 : 2'b11;
                    end
                end
                if (MUT == 21 && strm_t == 0) ce_v = ce_v | (j_pool ? 64'h1 : 64'h8000000000000000);
                if (ce_v == 64'd0) begin
                    load_valid <= 1'b0; load_a_ce <= 64'd0;
                end else begin
                    load_valid <= 1'b1; load_pool <= j_pool; load_lease <= (MUT == 12) ? {32'd0, j_gen[31:0]} : j_gen;
                    load_a_ce <= ce_v; load_a_row <= row_v; load_a_write_data <= dat_v; load_a_byte_enable <= be_v;
                end
                strm_t = strm_t + 1;
                if (MUT == 11 && strm_t == strm_max) begin
                    pool_mode_load[j_pool] <= 1'b0; pool_loaded[j_pool] <= 1'b1;
                end
            end else begin
                load_valid <= 1'b0; load_a_ce <= 64'd0;
            end
        end
    endtask

    task activate_job;
        begin
            free_q[j_pool] = 1'b0;
            pool_loaded[j_pool] <= 1'b0; pool_mode_load[j_pool] <= 1'b1;
            pool_generation[j_pool * 64 +: 64] <= (MUT == 12) ? {32'd0, j_gen[31:0]} : j_gen;
            if (MUT == 15) pool_mode_known[j_pool] <= 1'b0;
            act_done = 1'b1;
            strm_t = 0;
            if (MUT == 14) begin dq_cnt = dq_cnt + 1; end
        end
    endtask

    // ---------------------------------------------------------------- main clocked process
    integer u, p, k, kk, t, nbeat_units;
    reg acc_req, acc_job, pop_ev, commit_ev, ev, rq_acc, rd_acc, act_ev;
    integer dq_n;
    reg [63:0] ce_v;
    reg [639:0] row_v;
    reg [1023:0] dat_v;
    reg [127:0] be_v;
    integer slot_i;
    reg [1:0] sweep_pool_mask;
    integer fault_hold;
    reg hold_done;

    initial begin
        st = ST_SWEEP;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            st = (INIT_SWEEP != 0) ? ST_SWEEP : ST_IDLE;
            sw_i = 0; free_q = 2'b00; dq_cnt = 0; job_busy = 1'b0; outst = 0; done_req = 0; beat_n = 0; to_cnt = 0; nseg = 0;
            req_i = 0; proc_i = 0; fault_hold = 0; act_done = 1'b0; fetch_done = 1'b0;
            sl_req_ready <= 1'b0; sl_done_valid <= 1'b0; sl_init_done <= (INIT_SWEEP == 0); sl_busy <= 1'b0;
            fault <= 1'b0; fault_code <= 8'h00; progress <= 1'b0;
            pool_mode_known <= 2'b11; pool_lease_active <= 2'b11; pool_loaded <= 2'b00;
            pool_mode_load <= (INIT_SWEEP != 0) ? 2'b11 : 2'b00;
            pool_generation <= {64'h1, 64'h1};
            load_valid <= 1'b0; load_pool <= 1'b0; load_lease <= 64'h1; load_a_ce <= 64'd0; load_a_row <= 640'd0;
            load_a_byte_enable <= 128'd0; load_a_write_data <= 1024'd0;
            rq_valid <= 1'b0; rq_addr <= 32'd0; rq_beats <= 8'd0; rd_ready <= 1'b1;
            for (u = 0; u < 32; u = u + 1) ucnt[u] = 0;
        end else begin
            ev = 1'b0;
            rq_acc = rq_valid && rq_ready;
            rd_acc = rd_valid && rd_ready;
            acc_job = sl_req_valid && sl_req_ready;
            pop_ev = sl_done_valid && sl_done_ready;
            commit_ev = 1'b0; act_ev = 1'b0;
            for (p = 0; p < 2; p = p + 1) if (sl_pool_free_pulse[p]) free_q[p] = 1'b1;
            if (MUT == 24 && fault) begin                                  // mut_hook 24: fault not sticky (drops after 8 cycles)
                fault_hold = fault_hold + 1;
                if (fault_hold == 8) fault <= 1'b0;
            end
            // ---------------------------------------------------------------- faults from the environment
            if (load_valid && !load_ready && (!fault || MUT == 25) && MUT != 33) set_fault(8'h09);
            if (rd_acc && rd_error && (!fault || MUT == 25) && MUT != 22) set_fault(8'h07);
            if (outst > 0 && !rd_acc) to_cnt = to_cnt + 1; else to_cnt = 0;
            if (to_cnt >= ((MUT == 23) ? 2 * DMA_TIMEOUT : DMA_TIMEOUT) && (!fault || MUT == 25)) set_fault(8'h07);
            if (rq_acc) begin ev = 1'b1; outst = outst + 1; end
            if (rd_acc) ev = 1'b1;
            if (load_valid) ev = 1'b1;
            if (acc_job) ev = 1'b1;
            case (st)
                // ------------------------------------------------------------ reset sweep: pool 0 rows 0..1023, then pool 1
                ST_SWEEP: begin
                    if (sw_i < 2048) begin
                        p = sw_i >> 10;
                        ce_v = (p == 0) ? 64'h00000000FFFFFFFF : 64'hFFFFFFFF00000000;
                        row_v = 640'd0; dat_v = 1024'd0; be_v = 128'd0;
                        for (u = 0; u < 32; u = u + 1) begin
                            row_v[(p * 32 + u) * 10 +: 10] = (MUT == 18 && sw_i[9:0] == 10'd1023) ? 10'd1022 : sw_i[9:0];   // mut_hook 18: row 1023 never swept
                            be_v[(p * 32 + u) * 2 +: 2] = 2'b11;
                            dat_v[(p * 32 + u) * 16 +: 16] = (MUT == 19 && sw_i == 77) ? 16'h0001 : 16'h0000;                // mut_hook 19: a nonzero sweep word
                        end
                        load_valid <= 1'b1; load_pool <= p[0]; load_lease <= 64'h1; load_a_ce <= ce_v; load_a_row <= row_v;
                        load_a_byte_enable <= (MUT == 20) ? {64{2'b01}} : be_v; load_a_write_data <= dat_v;
                        sw_i = sw_i + 1;
                        ev = 1'b1;
                    end else begin
                        load_valid <= 1'b0; load_a_ce <= 64'd0;
                        pool_mode_load <= 2'b00; sl_init_done <= 1'b1; st = ST_IDLE; sl_req_ready <= 1'b1;
                    end
                end
                ST_IDLE: begin
                    load_valid <= 1'b0; load_a_ce <= 64'd0;
                    if (!sl_init_done) begin sl_init_done <= 1'b1; end
                    if (acc_job) begin
                        // latch the job
                        j_layout = sl_layout; j_pool = sl_pool; j_gen = sl_gen; j_base = sl_src_base;
                        j_inh = sl_in_h; j_inw = sl_in_w; j_cbase = sl_cbase; j_nch = sl_nchan; j_hp = sl_hp; j_wp = sl_wp;
                        j_oy = sext16(sl_oy); j_ox = sext16(sl_ox);
                        if (MUT == 8 && j_ox < 0) j_ox = 0;                     // mut_hook 8: left padding ignored
                        sl_req_ready <= 1'b0;
                        job_busy = 1'b1;
                        if (bad_geometry(sl_layout, sl_in_h, sl_in_w, sl_nchan, sl_hp, sl_wp, sext16(sl_ox))) begin
                            set_fault(8'h02);
                        end else begin
                            for (u = 0; u < 32; u = u + 1) ucnt[u] = 0;
                            build_segments;
                            if (seg_bad) set_fault(8'h02);
                            compute_counts;
                            req_i = 0; proc_i = 0; outst = 0; done_req = 0; beat_n = 0; to_cnt = 0;
                            act_done = 1'b0; fetch_done = 1'b0;
                            st = ST_FETCH;
                            if (MUT == 13) free_q[j_pool] = 1'b1;               // mut_hook 13: activation without the free pulse
                        end
                    end else if (!job_busy && !fault) sl_req_ready <= 1'b1;
                end
                ST_FETCH: begin
                    // request issue
                    if (rq_acc) rq_valid <= 1'b0;
                    if (!rq_valid || rq_acc) begin
                        while (req_i < nseg && seg_b[req_i] == 0) req_i = req_i + 1;
                        if (req_i < nseg && outst < 20) begin
                            rq_addr <= (MUT == 31) ? {j_base[31:12], seg_a[req_i][11:0] & 12'hFE0} : (seg_a[req_i] & ~31);   // mut_hook 31: 12-bit address wrap
                            rq_beats <= seg_b[req_i];
                            rq_valid <= 1'b1;
                            req_i = req_i + 1;
                        end else if (rq_acc) rq_valid <= 1'b0;
                    end
                    // receive
                    if (rd_acc) begin
                        if (beat_n == 0) beat0 = rd_data; else beat1 = rd_data;
                        beat_n = beat_n + 1;
                        if (rd_last) begin
                            while (proc_i < nseg && seg_b[proc_i] == 0) begin process_seg(proc_i); proc_i = proc_i + 1; end
                            process_seg(proc_i); proc_i = proc_i + 1;
                            beat_n = 0; done_req = done_req + 1; outst = outst - 1;
                        end
                    end
                    // all requests issued and returned: zero rows at the tail
                    if (!fault && req_i >= nseg && !rq_valid && !rq_acc && outst == 0) begin
                        while (proc_i < nseg && seg_b[proc_i] == 0) begin process_seg(proc_i); proc_i = proc_i + 1; end
                    end
                    fetch_done = (!fault && proc_i >= nseg && req_i >= nseg && !rq_valid && !rq_acc && outst == 0);
                    // overlap: activate as soon as the pool is free and stream rows whose data has arrived
                    if (!fault) begin
                        if (!act_done && free_q[j_pool]) activate_job;
                        else if (act_done) stream_step;
                    end
                    if (fetch_done) st = act_done ? ST_STREAM : ST_WAITFREE;
                end
                ST_WAITFREE: begin
                    if (free_q[j_pool]) begin
                        // activation in ONE cycle
                        activate_job;
                        act_ev = 1'b1;
                        st = ST_STREAM;
                    end
                end
                ST_STREAM: begin
                    if (MUT == 15) pool_mode_known[j_pool] <= 1'b1;
                    if (strm_t >= strm_max) begin
                        if (MUT == 16 && strm_t == strm_max) begin strm_t = strm_t + 1; end    // mut_hook 16: last beat repeated (valid stays)
                        else begin
                            load_valid <= 1'b0; load_a_ce <= 64'd0;
                            st = ST_TAIL;
                        end
                    end else stream_step;
                end
                ST_TAIL: begin
                    // commit: mode_load 0 + loaded 1 in one cycle, done queued
                    pool_mode_load[j_pool] <= 1'b0; pool_loaded[j_pool] <= 1'b1;
                    if (MUT != 14) dq_cnt = dq_cnt + 1;
                    commit_ev = 1'b1; ev = 1'b1;
                    job_busy = 1'b0;
                    st = ST_IDLE;
                    sl_req_ready <= 1'b0;
                end
                ST_DEAD: begin
                    rq_valid <= 1'b0; load_valid <= 1'b0; load_a_ce <= 64'd0; sl_req_ready <= 1'b0;
                end
                default: ;
            endcase
            if (act_ev) ev = 1'b1;
            // ---------------------------------------------------------------- done queue / busy / progress
            if (pop_ev) dq_cnt = dq_cnt - 1;
            sl_done_valid <= (dq_cnt > 0) && !(MUT == 28 && sl_done_valid && !sl_done_ready);     // mut_hook 28: done dropped while not popped
            sl_busy <= (job_busy || dq_cnt > 0) && !(MUT == 26 && !job_busy);                       // mut_hook 26: busy low while a done is pending
            progress <= (MUT == 27) ? 1'b1 : ev;                                                    // mut_hook 27: progress stuck high
            if (fault && st != ST_DEAD) st = ST_DEAD;
            if (MUT == 30 && st == ST_SWEEP && !fault) sl_req_ready <= 1'b1;      // mut_hook 30: ready during the reset sweep
        end
    end
endmodule
