// eits_ddr_h_term - V0 terminator for the AE350 DDR_H* (customised data memory) AHB64 master.
// V0 has no DDR3 behind it: every transfer is answered with a two-cycle AHB ERROR so a stray
// firmware access to 0x0000_0000.. fails closed instead of hanging the CPU. V1 replaces this block
// with the AHB64 -> DDR3 bridge.
module eits_ddr_h_term (
    input  wire        hclk,
    input  wire        hresetn,
    input  wire [31:0] haddr,
    input  wire [1:0]  htrans,
    output wire [63:0] hrdata,
    output wire        hready,
    output wire        hresp
);
    reg        hready_q, hresp_q;
    reg [1:0]  st;
    assign hrdata = 64'd0;
    assign hready = hready_q;
    assign hresp  = hresp_q;
    always @(posedge hclk) begin
        if (!hresetn) begin
            hready_q <= 1'b1;
            hresp_q  <= 1'b0;
            st       <= 2'd0;
        end else begin
            case (st)
                2'd0: if (htrans[1] && hready_q && !hresp_q) begin
                          hready_q <= 1'b0; hresp_q <= 1'b1; st <= 2'd1;   // error cycle 1
                      end
                2'd1: begin hready_q <= 1'b1; st <= 2'd2; end              // error cycle 2
                default: begin hresp_q <= 1'b0; st <= 2'd0; end
            endcase
        end
    end
endmodule
