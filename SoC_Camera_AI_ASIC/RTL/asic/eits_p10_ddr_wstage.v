// eits_p10_ddr_wstage - write-data staging buffer of the DDR arbiter (DEPTH = 1 or 2 beats).
//
// One instance per write-capable arbiter client (VFB camera write, engine ODMA,
// CPU).  The client side is a plain valid/ready stream; `wr_ready` is
// pop-aware (a full buffer still accepts a beat in the cycle its head is
// consumed), so a client that streams one beat per cycle is never throttled
// with DEPTH = 2.  DEPTH = 1 is enough for a client that issues single beats
// (the CPU bridge): it halves the area but sustains only one beat every two cycles.
//
// `pop` consumes the head and must only be asserted while `count != 0`.  The
// consume strobe is a registered signal of the arbiter (the beat was granted
// in the previous cycle), which keeps every handshake path short.
module eits_p10_ddr_wstage #(
    parameter integer W     = 288,
    parameter integer DEPTH = 2
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         wr_valid,
    output wire         wr_ready,
    input  wire [W-1:0] wr_data,
    input  wire         pop,
    output wire [W-1:0] head,
    output wire [1:0]   count
);
    reg [W-1:0] e0;
    reg [1:0]   cnt;
    assign head  = e0;
    assign count = cnt;

    generate
        if (DEPTH == 1) begin : g_d1
            assign wr_ready = (cnt == 2'd0) || pop;
            wire do_wr = wr_valid && wr_ready;
            always @(posedge clk) begin
                if (!rst_n) cnt <= 2'd0;
                else        cnt <= do_wr ? 2'd1 : (pop ? 2'd0 : cnt);
            end
            // data register carries no reset: it is only observed while cnt != 0
            always @(posedge clk) begin
                if (do_wr) e0 <= wr_data;
            end
        end else begin : g_d2
            reg [W-1:0] e1;
            assign wr_ready = (cnt != 2'd2) || pop;
            wire do_wr = wr_valid && wr_ready;
            always @(posedge clk) begin
                if (!rst_n) begin
                    cnt <= 2'd0;
                end else begin
                    case ({do_wr, pop})
                        2'b10:   cnt <= cnt + 2'd1;
                        2'b01:   cnt <= cnt - 2'd1;
                        default: cnt <= cnt;
                    endcase
                end
            end
            // data registers carry no reset: they are only observed while cnt != 0
            always @(posedge clk) begin
                case ({do_wr, pop})
                    2'b10: begin
                        if (cnt == 2'd0) e0 <= wr_data;
                        else             e1 <= wr_data;
                    end
                    2'b01: begin
                        e0 <= e1;
                    end
                    2'b11: begin
                        if (cnt == 2'd1) begin
                            e0 <= wr_data;
                        end else begin
                            e0 <= e1;
                            e1 <= wr_data;
                        end
                    end
                    default: begin
                    end
                endcase
            end
        end
    endgenerate
endmodule
