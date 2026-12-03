// OOC wrapper for the netlist-level equivalence run: eits_p10_fifo with the geometry of u_rsp2 265x32, STYLE = default (MR-3)
module mm_fifo_rsp2 (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             wr_valid,
    output wire             wr_ready,
    input  wire [264:0] wr_data,
    output wire             rd_valid,
    input  wire             rd_ready,
    output wire [264:0] rd_data,
    output wire [5:0]      level,
    output wire             empty,
    output wire             full
);
    eits_p10_fifo #(.WIDTH(265), .AW(5), .DEPTH(6'd32)) u_f (
        .clk(clk), .rst_n(rst_n), .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_data(wr_data),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .level(level), .empty(empty), .full(full));
endmodule
