// eits_p10_source_loader_slot - one lane-bound word-stream slot of
// eits_p10_source_loader (RTL Plan P12-04, contract S3.2).
//
// A slot holds ONE aligned patch row (up to MAXW 16-bit pool words, byte
// 2k = x even in the low byte of word k, bytes outside the live columns are
// zero) and streams it to the hub at one word per cycle:
//
//   ld   : load the row (ld_data), the row-base index of the first word,
//          the number of words ld_nw (1..MAXW) and the lane attributes.
//          A load is legal in any cycle in which the slot is idle or the
//          word selected in that cycle is the last one (last = 1): the new
//          row's first word is then selected in the very next cycle (just-in-
//          time hand-off, no bubble).
//   word : the word selected this cycle (one-hot AND-OR select, 0 when idle);
//   row  : pool row of that word (ld_row + word index);
//   busy : the slot holds words that have not been streamed yet;
//   last : the word selected this cycle is the final word of the row.
//
// Control state (busy, one-hot select) is reset; data registers are never
// reset (contract S3 common).  The one-hot select register is cleared when the
// last word has been streamed, so an idle slot presents word = 0.
//
// Single clock, synchronous active-low reset, no vendor primitive.
module eits_p10_source_loader_slot #(
    parameter integer MAXW = 20
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 ld,
    input  wire [16*MAXW-1:0]   ld_data,
    input  wire [9:0]           ld_row,
    input  wire [4:0]           ld_nw,
    input  wire                 ld_par,
    input  wire                 ld_dw,
    input  wire                 ld_hi,
    output wire                 busy,
    output wire                 last,
    output wire [15:0]          word,
    output wire [9:0]           row,
    output wire                 par,
    output wire                 dw,
    output wire                 hi
);
    reg                 v_q;
    reg [4:0]           rem_q;
    reg [MAXW-1:0]      jo_q;
    reg [16*MAXW-1:0]   dat_q;
    reg [9:0]           row_q;
    reg                 par_q;
    reg                 dw_q;
    reg                 hi_q;

    assign busy = v_q;
    assign last = v_q && (rem_q == 5'd1);
    assign row  = row_q;
    assign par  = par_q;
    assign dw   = dw_q;
    assign hi   = hi_q;

    // one-hot AND-OR word select (jo_q = 0 when idle -> word = 0)
    reg [15:0] w;
    integer    k;
    always @* begin
        w = 16'h0000;
        for (k = 0; k < MAXW; k = k + 1)
            w = w | (dat_q[16*k +: 16] & {16{jo_q[k]}});
    end
    assign word = w;

    always @(posedge clk) begin
        if (!rst_n) begin
            v_q  <= 1'b0;
            jo_q <= {MAXW{1'b0}};
        end else if (ld) begin
            v_q  <= 1'b1;
            jo_q <= {{(MAXW-1){1'b0}}, 1'b1};
        end else if (last) begin
            v_q  <= 1'b0;
            jo_q <= {MAXW{1'b0}};
        end else if (v_q) begin
            jo_q <= {jo_q[MAXW-2:0], 1'b0};
        end
    end

    always @(posedge clk) begin
        if (ld) begin
            dat_q <= ld_data;
            row_q <= ld_row;
            rem_q <= ld_nw;
            par_q <= ld_par;
            dw_q  <= ld_dw;
            hi_q  <= ld_hi;
        end else if (v_q) begin
            rem_q <= rem_q - 5'd1;
            row_q <= row_q + 10'd1;
        end
    end
endmodule
