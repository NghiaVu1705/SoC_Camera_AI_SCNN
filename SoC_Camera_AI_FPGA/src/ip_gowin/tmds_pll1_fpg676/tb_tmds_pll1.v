`timescale 1ns/1fs
// tb_tmds_pll1 - measures CLKOUT0 / CLKOUT1 of the generated EITS_TMDS_PLL1_MOD against the Gowin behavioural model of the PLL primitive
// (<IDE>/simlib/gw5a/prim_sim.v, module PLL). Evidence of the frequency arithmetic as the vendor models it, not of the silicon.
// The model rounds its half periods to the precision of its own timescale, so it is compiled here with 1 fs precision:
//   GW=/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE
//   { echo '`timescale 1ns/1fs'; sed -n '/^module PLL (/,/^endmodule/p' $GW/simlib/gw5a/prim_sim.v; } > /tmp/pll_model_fs.v
//   iverilog -g2012 -s tb_tmds_pll1 -o /tmp/tb_tmds_pll1.vvp tb_tmds_pll1.v eits_tmds_pll1_mod.v /tmp/pll_model_fs.v && vvp -n /tmp/tb_tmds_pll1.vvp
// The model keeps its outputs low until it has seen 2,500 clkin cycles (50 us), then raises LOCK. Expected: CLKOUT0 2.696629 ns (370.8333 MHz),
// CLKOUT1 13.483146 ns (74.1667 MHz), ratio 5.
module tb_tmds_pll1;
    reg clkin = 1'b0;
    always #10 clkin = ~clkin;                  // 50 MHz
    wire lock, c0, c1;
    EITS_TMDS_PLL1_MOD dut (.lock(lock), .clkout0(c0), .clkout1(c1), .clkin(clkin), .reset(1'b0),
                            .icpsel(6'd0), .lpfres(3'd0), .lpfcap(2'b00));
    realtime t0_last = 0.0, t1_last = 0.0, p0, p1, p0_min = 1.0e9, p0_max = 0.0, p1_min = 1.0e9, p1_max = 0.0;
    realtime first_lock = 0.0;
    integer n0 = 0, n1 = 0, c0_edges = 0, c1_edges = 0;
    reg meas = 1'b0;
    always @(posedge c0) begin
        if (meas) begin
            c0_edges = c0_edges + 1;
            if (t0_last != 0.0) begin p0 = $realtime - t0_last; n0 = n0 + 1; if (p0 < p0_min) p0_min = p0; if (p0 > p0_max) p0_max = p0; end
            t0_last = $realtime;
        end
    end
    always @(posedge c1) begin
        if (meas) begin
            c1_edges = c1_edges + 1;
            if (t1_last != 0.0) begin p1 = $realtime - t1_last; n1 = n1 + 1; if (p1 < p1_min) p1_min = p1; if (p1 > p1_max) p1_max = p1; end
            t1_last = $realtime;
        end
    end
    initial begin
        wait (lock === 1'b1);
        first_lock = $realtime;
        $display("lock rose at %0.1f ns (%0d CLKIN cycles)", first_lock, $rtoi(first_lock / 20.0));
        #100;
        meas = 1'b1;
        #5000;                                  // 5 us measurement window
        meas = 1'b0;
        $display("CLKOUT0: %0d edges, %0d periods, min %0.6f max %0.6f ns -> %0.4f MHz", c0_edges, n0, p0_min, p0_max, 1000.0 / ((p0_min + p0_max) / 2.0));
        $display("CLKOUT1: %0d edges, %0d periods, min %0.6f max %0.6f ns -> %0.4f MHz", c1_edges, n1, p1_min, p1_max, 1000.0 / ((p1_min + p1_max) / 2.0));
        $display("period ratio CLKOUT1/CLKOUT0 = %0.6f (expect 5)", ((p1_min + p1_max) / (p0_min + p0_max)));
        $display("expected: VCO 1112.5 MHz, CLKOUT0 370.8333 MHz (2.696629 ns), CLKOUT1 74.1667 MHz (13.483146 ns)");
        $finish;
    end
    initial begin #400000; $display("TIMEOUT: lock never rose"); $finish; end
endmodule
