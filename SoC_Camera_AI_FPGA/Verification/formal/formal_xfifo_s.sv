// Formal SVA wrapper for eits_p10_xfifo_s (STYLE=0 or STYLE=1 selected via -DFORMAL_STYLE=0/1).
// With -DFORMAL_SCOREBOARD: BMC proves full 4-entry circular data integrity & ordering from reset.
// Always proves inductive transition invariants (no-overflow, no-underflow, level conservation, reset, handshake flags).
`ifndef FORMAL_STYLE
`define FORMAL_STYLE 0
`endif
module formal_xfifo_s (
    input wire       clk,
    input wire       rst_n,
    input wire       wr_valid,
    input wire [1:0] wr_data,
    input wire       rd_ready
);
    localparam integer W = 2;
    localparam integer AW = 2;

    wire         wr_ready, rd_valid, empty, full;
    wire [W-1:0] rd_data;
    wire [AW:0]  level;

    eits_p10_xfifo_s #(
        .WIDTH(W), .AW(AW), .STYLE(`FORMAL_STYLE), .HEAD_REG(0)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data),
        .level(level), .empty(empty), .full(full)
    );

    reg f_past_valid = 1'b0;
    wire wr = wr_valid && wr_ready;
    wire rd = rd_valid && rd_ready;

    always @(posedge clk) f_past_valid <= 1'b1;

    always @(*) begin
        if (!f_past_valid) assume (!rst_n);
        assert (wr_ready == ~full);
        assert (rd_valid == ~empty);
        assert (!(full && wr));
        assert (!(empty && rd));
        if (f_past_valid) begin
            // Inductive structural state invariants
            assert (level <= 3'd4);
            assert (empty == (level == 3'd0));
            assert (full  == (level == 3'd4));
        end
    end

    always @(posedge clk) begin
        if (f_past_valid) begin
            if (!$past(rst_n)) begin
                assert (level == 3'd0 && empty && !full);
            end else begin
                case ({$past(wr), $past(rd)})
                    2'b10:   assert (level == ($past(level) + 3'd1));
                    2'b01:   assert (level == ($past(level) - 3'd1));
                    default: assert (level == $past(level));
                endcase
            end
        end
    end

`ifdef FORMAL_SCOREBOARD
    reg [W-1:0] g_mem [0:3];
    reg [1:0]   g_wp = 2'd0, g_rp = 2'd0;
    reg [2:0]   g_cnt = 3'd0;
    always @(posedge clk) begin
        if (!rst_n) begin
            g_wp  <= 2'd0;
            g_rp  <= 2'd0;
            g_cnt <= 3'd0;
        end else begin
            if (wr) begin
                g_mem[g_wp] <= wr_data;
                g_wp        <= g_wp + 2'd1;
            end
            if (rd) begin
                g_rp <= g_rp + 2'd1;
            end
            case ({wr, rd})
                2'b10:   g_cnt <= g_cnt + 3'd1;
                2'b01:   g_cnt <= g_cnt - 3'd1;
                default: g_cnt <= g_cnt;
            endcase
        end
    end
    always @(*) begin
        if (f_past_valid) begin
            assert (level == g_cnt);
            if (rd_valid)
                assert (rd_data == g_mem[g_rp]);
        end
    end
`endif
endmodule
