// EyeInTheSky project-owned DVI TX boundary, V2 edition without serial-clock fabric flops (ARCH_fast 5.2).
//
// Edited copy of the predecessor's wrapper PRED/src/dvi_tx/eits_dvi_tx_wrapper.v (113 lines, sha256
// 665a530a6a76fa279b929f97ba072cfbfc8c07911db2170199a37d91cd5f108b, see SHA256_MANIFEST.txt; the byte-exact
// copy is rtl_variants/eits_dvi_tx_wrapper_pred.v).
// The MODULE NAME (eits_dvi_tx_wrapper) and the 13 PORTS are unchanged, so exactly one of the two files may be
// compiled; the V2 flow (flow/run_soc.sh, rtl/vid/*.v) compiles THIS one. It instantiates the vendor module
// EITS_DVI_TX_720P60 (Gowin DVI TX 3.0, TLVDS, RGB888 + HS/VS/DE; hardware/fpga/ip/gowin/dvi_tx_720p60_fpg676).
//
// What was removed (every remaining code line is the predecessor's, unchanged; some comments were adapted):
//   * serial_release_pipe[2:0]     three flip-flops clocked by I_serial_clk (371 MHz class)
//   * serial_ready_rgb_pipe[1:0]   its synchroniser into the pixel clock
//   * the serial_ready_rgb_pipe[1] term of the core_release condition
// What was kept: the three-edge pixel release pipe (rgb_release_pipe), the blanking-pixel condition (release only
// while I_rgb_de is low) and the single register stage with its reset fill.
// Why: the TMDS PLL lock is qualified for 2 ms (eits_lock_qual) before I_rst_n is released, so the serial-domain
// pipe added no information. I_serial_clk now feeds only the vendor DVI TX instance.
// Measured (07/11/2026, Gowin P&R): with the byte-exact predecessor wrapper every V2 run reports a failing
// minimum-pulse-width check on the three serial_release_pipe flip-flops (clock clk_tmds_5x, 370.8 MHz class; slack
// -3.37 ... -3.57 ns (high pulse), -3.25 ... -3.47 ns (low pulse) against a 0.225 ns requirement); the same chain with THIS file reports a clean table. The saving
// does NOT include a global buffer: serial_clk takes one PRIMARY and one HCLK with either wrapper (the vendor core
// clocks its own OSER10 serialisers), so the choice is about the pulse-width check and about one fewer clock-domain
// crossing, not about clock resources.
//
// Public contract (13 ports, matching the legacy and exact Gowin templates):
//   * I_rgb_clk     = pixel clock (74.1667 MHz in the V2 image; 74.25 MHz nominal for 720p60).
//   * I_serial_clk  = serializer clock, 5x the pixel clock, phase-related (370.8333 MHz in the V2 image).
//   * I_rst_n       = asynchronous run request, already qualified by board reset and the TMDS PLL lock
//                     qualifier: the V2 top drives it with por_ok & tmds_lock_q.
//   * RGB, DE, HS and VS receive one and only one pixel-clock register stage.
// Reset / release: I_rst_n low acts at once (asynchronous clear of the pipe, core_release and the register stage,
// and of the vendor core through core_rst_n). After I_rst_n rises, core_release is set at the first I_rgb_clk
// edge that follows three edges with I_rst_n high and sees I_rgb_de low (edge 4 at the earliest); the register
// stage and the vendor core leave reset at that blanking pixel. Latency of each of RGB/DE/HS/VS: one I_rgb_clk edge.
// Checked in zero-delay simulation against the predecessor's wrapper with a phase-related 5x serial clock
// (scratch testbench): the release instant and the data path were identical in 24 of 24 trials, i.e. the removed
// serial-domain pipe was never the limiting term while the serial clock runs.
//
// The protected generated core remains opaque.  In particular, this wrapper
// makes no assumption about its pixel-to-symbol latency.
//
// Port clock domains: I_rgb_clk for I_rgb_*; I_serial_clk for the vendor core only; I_rst_n and the O_tmds_*
// pins are not synchronous to anything seen here.
/* verilator lint_off DECLFILENAME */
module eits_dvi_tx_wrapper (
    input  wire       I_rst_n,
    input  wire       I_serial_clk,
    input  wire       I_rgb_clk,
    input  wire       I_rgb_vs,
    input  wire       I_rgb_hs,
    input  wire       I_rgb_de,
    input  wire [7:0] I_rgb_r,
    input  wire [7:0] I_rgb_g,
    input  wire [7:0] I_rgb_b,
    output wire       O_tmds_clk_p,
    output wire       O_tmds_clk_n,
    output wire [2:0] O_tmds_data_p,
    output wire [2:0] O_tmds_data_n
);
/* verilator lint_on DECLFILENAME */

    // Observe clean edges of the pixel domain before release.  The final release
    // also waits for a blanking pixel (DE low).
    (* ASYNC_REG = "TRUE" *) reg [2:0] rgb_release_pipe;
    reg core_release;

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            rgb_release_pipe <= 3'b000;
        else
            rgb_release_pipe <= {rgb_release_pipe[1:0], 1'b1};
    end

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            core_release <= 1'b0;
        else if (rgb_release_pipe[2] && !I_rgb_de)
            core_release <= 1'b1;
    end

    // I_rst_n provides immediate assertion on board reset or PLL lock loss;
    // core_release permits deassertion only at the qualified blanking point.
    wire core_rst_n = I_rst_n & core_release;

    // Preserve the existing one-pixel timing cut and reset fill.  Every timing
    // qualifier is registered with its corresponding RGB value.
    reg       rgb_vs_q;
    reg       rgb_hs_q;
    reg       rgb_de_q;
    reg [7:0] rgb_r_q;
    reg [7:0] rgb_g_q;
    reg [7:0] rgb_b_q;

    always @(posedge I_rgb_clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
            rgb_vs_q <= 1'b1;
            rgb_hs_q <= 1'b1;
            rgb_de_q <= 1'b0;
            rgb_r_q  <= 8'h00;
            rgb_g_q  <= 8'h00;
            rgb_b_q  <= 8'h00;
        end else begin
            rgb_vs_q <= I_rgb_vs;
            rgb_hs_q <= I_rgb_hs;
            rgb_de_q <= I_rgb_de;
            rgb_r_q  <= I_rgb_r;
            rgb_g_q  <= I_rgb_g;
            rgb_b_q  <= I_rgb_b;
        end
    end

    EITS_DVI_TX_720P60 u_exact_dvi_tx (
        .I_rst_n       (core_rst_n),
        .I_serial_clk  (I_serial_clk),
        .I_rgb_clk     (I_rgb_clk),
        .I_rgb_vs      (rgb_vs_q),
        .I_rgb_hs      (rgb_hs_q),
        .I_rgb_de      (rgb_de_q),
        .I_rgb_r       (rgb_r_q),
        .I_rgb_g       (rgb_g_q),
        .I_rgb_b       (rgb_b_q),
        .O_tmds_clk_p  (O_tmds_clk_p),
        .O_tmds_clk_n  (O_tmds_clk_n),
        .O_tmds_data_p (O_tmds_data_p),
        .O_tmds_data_n (O_tmds_data_n)
    );

endmodule
