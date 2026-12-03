// EyeInTheSky project-owned DVI TX boundary.
//
// Public contract (13 ports, matching the legacy and exact Gowin templates):
//   * I_rgb_clk     = 74.25 MHz pixel clock.
//   * I_serial_clk  = 371.25 MHz phase-related serializer clock (5:1).
//   * I_rst_n       = asynchronous run request, already qualified by board
//                     reset and the common TMDS PLL lock indication.
//   * RGB, DE, HS and VS receive one and only one pixel-clock register stage.
//
// The protected generated core remains opaque.  In particular, this wrapper
// makes no assumption about its pixel-to-symbol latency.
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

    // Observe clean edges in both PLL-derived domains before release.  The
    // serial-ready level is synchronized back to the pixel domain, where the
    // final release also waits for a blanking pixel (DE low).
    (* ASYNC_REG = "TRUE" *) reg [2:0] rgb_release_pipe;
    (* ASYNC_REG = "TRUE" *) reg [2:0] serial_release_pipe;
    (* ASYNC_REG = "TRUE" *) reg [1:0] serial_ready_rgb_pipe;
    reg core_release;

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            rgb_release_pipe <= 3'b000;
        else
            rgb_release_pipe <= {rgb_release_pipe[1:0], 1'b1};
    end

    always @(posedge I_serial_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            serial_release_pipe <= 3'b000;
        else
            serial_release_pipe <= {serial_release_pipe[1:0], 1'b1};
    end

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            serial_ready_rgb_pipe <= 2'b00;
        else
            serial_ready_rgb_pipe <= {
                serial_ready_rgb_pipe[0], serial_release_pipe[2]
            };
    end

    always @(posedge I_rgb_clk or negedge I_rst_n) begin
        if (!I_rst_n)
            core_release <= 1'b0;
        else if (rgb_release_pipe[2] && serial_ready_rgb_pipe[1] && !I_rgb_de)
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
