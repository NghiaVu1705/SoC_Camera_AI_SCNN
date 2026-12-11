// Self-test helper (NOT a testbench): a tb_*.v file whose only module has ports is a model, resolved on demand.
module st_helper_model (
    input  wire [7:0] a,
    output wire [7:0] y
);
    assign y = a ^ 8'hFF;
endmodule
