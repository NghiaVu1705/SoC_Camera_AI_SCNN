// eits_engine_stub - register-only stand-in for eits_engine_top (same ports) used for routability bisection:
// ID + three scratch registers in the clk_neural domain, no compute array. NOT part of any product build.
module eits_engine_stub (
    input  wire        clk_neural, input wire rst_n,
    input  wire        psel, input wire penable, input wire pwrite,
    input  wire [11:0] paddr, input wire [31:0] pwdata,
    output wire [31:0] prdata, output wire pready, output wire pslverr,
    output wire        irq, output wire busy_o, output wire done_o, output wire fault_o
);
    reg [31:0] s0, s1, s2, rd_q;
    reg        err_q;
    wire setup = psel & ~penable, access = psel & penable;
    always @(posedge clk_neural) begin
        if (!rst_n) begin s0 <= 32'd0; s1 <= 32'd0; s2 <= 32'd0; end
        else if (access && pwrite) begin
            if (paddr == 12'h100) s0 <= pwdata;
            if (paddr == 12'h104) s1 <= pwdata;
            if (paddr == 12'h108) s2 <= pwdata;
        end
        if (setup) begin
            err_q <= 1'b0;
            case (paddr)
                12'h000: rd_q <= 32'h4549_5453;
                12'h100: rd_q <= s0;
                12'h104: rd_q <= s1;
                12'h108: rd_q <= s2;
                default: begin rd_q <= 32'd0; err_q <= 1'b1; end
            endcase
        end
    end
    assign prdata = rd_q; assign pready = 1'b1; assign pslverr = err_q;
    assign irq = 1'b0; assign busy_o = 1'b0; assign done_o = |s0; assign fault_o = 1'b0;
endmodule
