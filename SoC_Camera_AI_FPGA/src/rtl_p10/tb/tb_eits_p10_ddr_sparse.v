`timescale 1ns/1ps
// tb_ddr_sparse_ui - TB-local sparse model of the Gowin DDR3 native UI.
//
// WHY: Verification/soc_sim/models/ddr3_native_model.v is the executable
// standard, but it hard-codes a 6 MiB window (addr >= 0x180000 words is
// dropped), so it cannot show that byte addresses up to 1 GiB map to distinct
// native addresses.  This model implements the same Spec D.6 contract with a
// sparse memory so the whole 29-bit native address space can be exercised:
//   cmd 3'b000 write / 3'b001 read, addr = byte address >> 2 (beat = addr[28:3]),
//   mask bit 1 = byte not written, write command and write data are independent
//   in-order handshakes, a read returns exactly one beat after LAT cycles, in
//   command order, and reads capture the memory at command acceptance.
// It is a second, independent implementation derived from the Spec text (not
// from the DUT); the official model remains the reference for all in-window
// data-integrity tests.
module tb_ddr_sparse_ui #(
    parameter integer LAT   = 12,
    parameter integer P_CMD = 256,      // ready probability per cycle, x/256
    parameter integer P_DAT = 256,
    parameter [31:0]  SEED  = 32'hC0FFEE11
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output reg          cmd_ready,
    output reg          wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire         wr_data_end,
    input  wire [31:0]  wr_data_mask,
    output reg  [255:0] rd_data,
    output reg          rd_data_valid,
    output wire         rd_data_end
);
    localparam integer SLOTS = 8192;
    reg [25:0]  m_tag  [0:SLOTS-1];
    reg         m_used [0:SLOTS-1];
    reg [255:0] m_dat  [0:SLOTS-1];

    integer n_used = 0;
    integer n_wr = 0, n_rd = 0, n_bad_cmd = 0, n_misal = 0, n_end_bad = 0;

    // queues
    reg [28:0]  wc_a [0:63];
    reg [255:0] wd_d [0:63];
    reg [31:0]  wd_m [0:63];
    integer wc_h = 0, wc_t = 0, wd_h = 0, wd_t = 0;
    reg [255:0] rq_d [0:255];
    integer     rq_due [0:255];
    integer rq_h = 0, rq_t = 0, last_due = 0, cyc = 0;
    reg [31:0] rnd = SEED;

    assign rd_data_end = rd_data_valid;

    integer i, b, s;
    reg [25:0] bi;
    reg found;
    reg [255:0] cur;
    reg [31:0] t;

    function integer slot_of(input [25:0] tag);   // returns slot index, or -1 if absent
        integer h, n;
        reg done;
        begin
            h = ((tag * 32'h9E3779B1) >> 7) % SLOTS;
            slot_of = -1;
            done = 1'b0;
            for (n = 0; n < SLOTS; n = n + 1) begin
                if (!done) begin
                    if (!m_used[h]) begin
                        done = 1'b1;
                    end else if (m_tag[h] == tag) begin
                        slot_of = h;
                        done = 1'b1;
                    end else begin
                        h = (h + 1) % SLOTS;
                    end
                end
            end
        end
    endfunction

    task automatic mem_read(input [25:0] tag, output [255:0] d);
        integer sl;
        begin
            sl = slot_of(tag);
            d = (sl >= 0) ? m_dat[sl] : 256'd0;
        end
    endtask

    task automatic mem_write(input [25:0] tag, input [255:0] d, input [31:0] mask);
        integer h, n, sl;
        reg done;
        reg [255:0] base;
        begin
            sl = slot_of(tag);
            if (sl < 0) begin
                // insert
                h = ((tag * 32'h9E3779B1) >> 7) % SLOTS;
                done = 1'b0;
                for (n = 0; n < SLOTS; n = n + 1) begin
                    if (!done) begin
                        if (!m_used[h]) begin
                            m_used[h] = 1'b1; m_tag[h] = tag; m_dat[h] = 256'd0;
                            n_used = n_used + 1; sl = h; done = 1'b1;
                        end else h = (h + 1) % SLOTS;
                    end
                end
            end
            base = m_dat[sl];
            for (b = 0; b < 32; b = b + 1)
                if (!mask[b]) base[8*b +: 8] = d[8*b +: 8];
            m_dat[sl] = base;
        end
    endtask

    // backdoor access (testbench)
    task automatic peek(input [25:0] tag, output [255:0] d);
        begin mem_read(tag, d); end
    endtask

    initial begin
        for (i = 0; i < SLOTS; i = i + 1) m_used[i] = 1'b0;
    end

    reg acc_cmd, acc_dat;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cmd_ready <= 1'b0; wr_data_rdy <= 1'b0; rd_data_valid <= 1'b0;
            wc_h = 0; wc_t = 0; wd_h = 0; wd_t = 0; rq_h = 0; rq_t = 0; last_due = 0;
        end else begin
            cyc = cyc + 1;
            t = rnd ^ (rnd << 13); t = t ^ (t >> 17); t = t ^ (t << 5); rnd = t;
            acc_cmd = cmd_en && cmd_ready;
            acc_dat = wr_data_en && wr_data_rdy;
            if (wr_data_en && (wr_data_end !== 1'b1)) n_end_bad = n_end_bad + 1;
            if (cmd_en && (cmd[2:1] != 2'b00)) n_bad_cmd = n_bad_cmd + 1;
            if (acc_cmd) begin
                if (addr[2:0] != 3'b000) n_misal = n_misal + 1;
                if (cmd == 3'b000) begin
                    wc_a[wc_t % 64] = addr; wc_t = wc_t + 1;
                end else begin
                    bi = addr[28:3];
                    mem_read(bi, cur);
                    rq_d[rq_t % 256] = cur;
                    rq_due[rq_t % 256] = (cyc + LAT - 1 > last_due) ? (cyc + LAT - 1) : (last_due + 1);
                    last_due = rq_due[rq_t % 256];
                    rq_t = rq_t + 1;
                    n_rd = n_rd + 1;
                end
            end
            if (acc_dat) begin
                wd_d[wd_t % 64] = wr_data; wd_m[wd_t % 64] = wr_data_mask; wd_t = wd_t + 1;
            end
            while (wc_h != wc_t && wd_h != wd_t) begin
                bi = wc_a[wc_h % 64][28:3];
                mem_write(bi, wd_d[wd_h % 64], wd_m[wd_h % 64]);
                n_wr = n_wr + 1;
                wc_h = wc_h + 1; wd_h = wd_h + 1;
            end
            if (rq_h != rq_t && rq_due[rq_h % 256] <= cyc) begin
                rd_data_valid <= 1'b1; rd_data <= rq_d[rq_h % 256]; rq_h = rq_h + 1;
            end else begin
                rd_data_valid <= 1'b0;
            end
            cmd_ready   <= (rnd[7:0] < P_CMD) && (wc_t - wc_h < 32) && (rq_t - rq_h < 200);
            wr_data_rdy <= (rnd[31:24] < P_DAT) && (wd_t - wd_h < 32);
        end
    end
endmodule
