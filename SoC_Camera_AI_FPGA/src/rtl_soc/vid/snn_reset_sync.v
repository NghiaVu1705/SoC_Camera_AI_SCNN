// snn_reset_sync — asynchronous assertion, synchronous deassertion per clock domain.
// The destination stays in reset until STAGES clean destination-clock edges have
// occurred; this prevents recovery/removal violations and partial FSM release.
module snn_reset_sync #(
    parameter integer STAGES = 3
)(
    input  wire clk,
    input  wire arst_n,
    output wire srst_n
);
    // srst_n intentionally becomes an asynchronous-reset source for downstream
    // state while sync_ff itself has asynchronous assertion. Verilator's
    // SYNCASYNCNET heuristic flags this canonical reset-synchronizer topology.
    /* verilator lint_off SYNCASYNCNET */
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [STAGES-1:0] sync_ff;

    generate
        if (STAGES < 2) begin : g_bad_stages
            initial begin
                $display("ERROR: snn_reset_sync STAGES must be >= 2");
                $finish;
            end
        end
    endgenerate

    always @(posedge clk or negedge arst_n) begin
        if (!arst_n)
            sync_ff <= {STAGES{1'b0}};
        else
            sync_ff <= {sync_ff[STAGES-2:0], 1'b1};
    end

    assign srst_n = sync_ff[STAGES-1];
    /* verilator lint_on SYNCASYNCNET */
endmodule
