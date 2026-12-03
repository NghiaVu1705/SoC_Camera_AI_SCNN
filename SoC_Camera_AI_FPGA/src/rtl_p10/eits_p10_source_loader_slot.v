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
    parameter integer MAXW       = 20,
    parameter integer HI_W       = 1,
    parameter integer CHUNK_LOAD = 0
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 ld,
    input  wire [16*MAXW-1:0]   ld_data,
    input  wire                 ld_chunk,
    input  wire [2:0]           ld_ph,
    input  wire [63:0]          ld_data64,
    input  wire                 ld_zero,
    input  wire [9:0]           ld_row,
    input  wire [4:0]           ld_nw,
    input  wire                 ld_par,
    input  wire                 ld_dw,
    input  wire [HI_W-1:0]      ld_hi,
    output wire                 busy,
    output wire                 last,
    output wire [15:0]          word,
    output wire [9:0]           row,
    output wire                 par,
    output wire                 dw,
    output wire [HI_W-1:0]      hi
);
    reg                 v_q;
    reg                 zero_q;
    reg [4:0]           rem_q;
    reg [4:0]           ridx_q;
    (* syn_ramstyle = "registers" *) reg [16*MAXW-1:0] dat_q;
    reg [9:0]           row_q;
    reg                 par_q;
    reg                 dw_q;
    reg [HI_W-1:0]      hi_q;

    integer wi;
    reg [15:0] rd_word_w;
    always @* begin
        rd_word_w = 16'h0000;
        for (wi = 0; wi < MAXW; wi = wi + 1) begin
            if ({27'd0, ridx_q} == wi) rd_word_w = dat_q[wi*16 +: 16];
        end
    end

    assign busy = v_q;
    assign last = v_q && (rem_q == 5'd1);
    assign row  = row_q;
    assign par  = par_q;
    assign dw   = dw_q;
    assign hi   = hi_q;
    assign word = (v_q && !(CHUNK_LOAD != 0 && zero_q)) ? rd_word_w : 16'h0000;

    always @(posedge clk) begin
        if (!rst_n) begin
            v_q    <= 1'b0;
            zero_q <= 1'b0;
        end else if (ld) begin
            v_q    <= 1'b1;
            zero_q <= (CHUNK_LOAD != 0) ? ld_zero : 1'b0;
        end else if (last) begin
            v_q <= 1'b0;
        end
    end

    genvar gp;
    generate
        if (CHUNK_LOAD != 0) begin : g_chunk_ld
            localparam integer NPH = (16 * MAXW + 63) / 64;
            for (gp = 0; gp < NPH; gp = gp + 1) begin : g_ph
                localparam integer LO = gp * 64;
                localparam integer HI = ((gp + 1) * 64 > 16 * MAXW) ? (16 * MAXW - 1) : ((gp + 1) * 64 - 1);
                always @(posedge clk) begin
                    if (ld_chunk && (ld_ph == gp[2:0]))
                        dat_q[HI:LO] <= ld_data64[HI-LO:0];
                end
            end
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_cl = &{1'b0, ld_data};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_full_ld
            always @(posedge clk) begin
                if (ld) begin
                    dat_q <= ld_data;
                end
            end
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_fl = &{1'b0, ld_chunk, ld_ph, ld_data64, ld_zero};
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    always @(posedge clk) begin
        if (ld) begin
            ridx_q <= 5'd0;
            row_q  <= ld_row;
            rem_q  <= ld_nw;
            par_q  <= ld_par;
            dw_q   <= ld_dw;
            hi_q   <= ld_hi;
        end else if (v_q) begin
            if (MAXW > 1) ridx_q <= ridx_q + 5'd1;
            rem_q <= rem_q - 5'd1;
            row_q <= row_q + 10'd1;
        end
    end
endmodule
