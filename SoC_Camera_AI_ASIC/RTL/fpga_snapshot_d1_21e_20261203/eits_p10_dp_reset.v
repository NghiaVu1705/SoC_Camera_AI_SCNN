// eits_p10_dp_reset - datapath reset generator of the Phase 12 engine (contract S1.3, work package WP4).
//
//   dp_rst_n = rst_n & ~(soft reset stretched to >= STRETCH cycles, also STRETCH cycles after power-up)
//
// dp_rst_n resets every block of the engine datapath (node_exec, loaders, writers, parent, tile controller, hub,
// bank, numeric domain, output store, the flags of LIF/non-conv, record loader) but NOT the sequencer/CSR, the
// DDR mux and the performance counters.  CTRL.SOFT_RESET is the only recovery from the sticky faults of the canonical
// blocks, which latch them until a common reset; the DDR mux sees the same event as its abort input.
//
// Single clock clk, synchronous active-low reset rst_n (global, already synchronised to clk).
//   soft_reset   CTRL.SOFT_RESET pulse (a level is accepted too: the stretch counts from its last cycle)
//   dp_rst_n     registered active-low datapath reset (high fan-out: the physical flow may replicate the register)
//   dp_rst       registered active-high copy (soft_reset port of eits_p10_record_loader)
//   dp_rst_busy  dp_rst | soft_reset: the reset is active or starts in this very cycle ("dp reset inactive" term of
//                engine_quiescent, S1.3)
//
// Timing (cycle c: the cycle in which the event is sampled by the clock edge that ends it):
//   soft_reset = 1 in cycle c              -> dp_rst_n = 0 in cycles c+1 .. c+STRETCH (STRETCH cycles), 1 in c+STRETCH+1
//   soft_reset = 1 again in cycle d <= c+STRETCH -> the low interval is extended to d+STRETCH
//   rst_n = 0 in cycle c (last reset cycle) -> dp_rst_n = 0 from c+1 on, and for STRETCH cycles after rst_n went high
//   (the power-up stretch: dp_rst_n = 0 in cycles c+1 .. c+STRETCH, rst_n = 1 from c+1 on)
// Only control state is reset (data registers of the datapath are never reset, contract S3 common).

`default_nettype none

module eits_p10_dp_reset #(
    parameter integer STRETCH = 8                 // minimum low time of dp_rst_n in cycles (contract: >= 8)
) (
    input  wire clk,
    input  wire rst_n,
    input  wire soft_reset,
    output wire dp_rst_n,
    output wire dp_rst,
    output wire dp_rst_busy
);

    function integer clog2;
        input integer v;
        integer i;
        begin
            clog2 = 0;
            for (i = v - 1; i > 0; i = i >> 1) clog2 = clog2 + 1;
        end
    endfunction

    localparam integer CW = clog2(STRETCH + 1);
    localparam [31:0]  STRETCH_32 = STRETCH;
    localparam [CW-1:0] STRETCH_C = STRETCH_32[CW-1:0];
    localparam [CW-1:0] ONE_C     = 1;

    reg [CW-1:0] cnt_q;                           // remaining cycles of reset after this one
    reg          n_q;                             // dp_rst_n
    reg          p_q;                             // dp_rst (active high), kept as its own register

    // next counter value: reload on soft_reset, otherwise count down to zero
    wire [CW-1:0] cnt_nx = soft_reset ? STRETCH_C : ((cnt_q != {CW{1'b0}}) ? (cnt_q - ONE_C) : {CW{1'b0}});
    wire          rel_nx = (cnt_nx == {CW{1'b0}});  // the reset is released in the next cycle

    always @(posedge clk) begin
        if (!rst_n) begin
            cnt_q <= STRETCH_C;                   // power-up / global reset: STRETCH more cycles after release
            n_q   <= 1'b0;
            p_q   <= 1'b1;
        end else begin
            cnt_q <= cnt_nx;
            n_q   <= rel_nx;
            p_q   <= ~rel_nx;
        end
    end

    assign dp_rst_n    = n_q;
    assign dp_rst      = p_q;
    assign dp_rst_busy = p_q | soft_reset;

endmodule

`default_nettype wire
