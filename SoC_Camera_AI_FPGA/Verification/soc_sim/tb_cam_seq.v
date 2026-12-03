`timescale 1ns/1ps
// tb_cam_seq - the power sequencer with the REAL (SIM_FAST=0) delays of the hardware build.
// 250_001 / 1_000_001 / 1_000_001 clocks of PWDN / RESET / SETTLE at 50 MHz (5.00 / 20.02 / 20.02 ms), then RUN.
// No camera: only the sequencer, the SCCB master (held in reset until RUN) and the CAM registers are exercised.
// Run: sim/run_cam_sim.sh OUTDIR seq
module tb_cam_seq;
    reg hclk = 1'b0;
    always #10 hclk = ~hclk;
    reg hresetn = 1'b0;
    reg xclk_ok = 1'b0;

    reg         d_rd = 1'b0;
    reg  [15:0] d_addr = 16'd0;
    wire [31:0] cam_rdata;
    wire        cam_ready, cam_err;
    wire        cmos_rst_n, cmos_pwdn;
    wire [2:0]  i2c_sel;
    tri1        cmos_scl, cmos_sda;
    wire        cam_cfg_done, cam_pclk_alive;

    eits_cam_sub #(.SIM_FAST(0), .I2C_SEL(3'b101)) dut (
        .hclk(hclk), .hresetn(hresetn), .xclk_ok(xclk_ok),
        .cam_wr(1'b0), .cam_rd(d_rd), .cam_addr(d_addr), .cam_wdata(32'd0),
        .cam_rdata(cam_rdata), .cam_ready(cam_ready), .cam_err(cam_err),
        .cmos_pclk(1'b0), .cmos_vsync(1'b0), .cmos_href(1'b0), .cmos_db(8'd0),
        .cmos_rst_n(cmos_rst_n), .cmos_pwdn(cmos_pwdn), .cmos_scl(cmos_scl), .cmos_sda(cmos_sda),
        .i2c_sel(i2c_sel), .cam_cfg_done(cam_cfg_done), .cam_pclk_alive(cam_pclk_alive)
    );

    integer errors = 0, checks = 0;
    task check(input [8*40-1:0] name, input integer got, input integer exp);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("MISMATCH %0s got=%0d exp=%0d t=%0t", name, got, exp, $time);
            end
        end
    endtask

    time t_xclk, t_pwdn_fall, t_rst_rise, t_run;
    always @(negedge cmos_pwdn) t_pwdn_fall = $time;
    always @(posedge cmos_rst_n) t_rst_rise = $time;
    always @(posedge dut.run)    t_run      = $time;

    reg [31:0] st;
    task rd_status;
        begin
            @(posedge hclk); #1; d_addr = 16'h0008; d_rd = 1'b1;
            @(posedge hclk); #1; d_rd = 1'b0;
            repeat (3) @(posedge hclk);
            st = cam_rdata;
        end
    endtask

    initial begin
        repeat (10) @(posedge hclk);
        #1 hresetn = 1'b1;
        repeat (5) @(posedge hclk);
        rd_status;  check("STATUS_before_xclk_ok", st, 0);
        @(posedge hclk); #1 xclk_ok = 1'b1; t_xclk = $time;
        #(21_000_000);                                                // 21 ms: PWDN is over, RESET is running
        rd_status;  check("POWER_STATE_RESET_at_21ms", (st >> 2) & 3, 1);
        #(30_000_000);                                                // 51 ms: SETTLE is over
        rd_status;  check("POWER_STATE_RUN_at_51ms", (st >> 2) & 3, 3);
        check("PWDN_clocks_250k",     (t_pwdn_fall - t_xclk) / 20 >= 250000 && (t_pwdn_fall - t_xclk) / 20 <= 250010, 1);
        check("RESET_clocks_1000001", (t_rst_rise - t_pwdn_fall) / 20, 1000001);
        check("SETTLE_clocks_1000000_to_run", (t_run - t_rst_rise) / 20, 1000000);
        check("pin_pwdn_low_in_run",  cmos_pwdn, 0);
        check("pin_rst_n_high_in_run", cmos_rst_n, 1);
        $display("INFO t_pwdn_fall=%0t ns  t_rst_rise=%0t ns  t_run=%0t ns", t_pwdn_fall, t_rst_rise, t_run);
        $display("TB_CAM_SEQ: %0s checks=%0d errors=%0d", (errors == 0) ? "PASS" : "FAIL", checks, errors);
        $finish;
    end
    initial begin
        #200_000_000;
        $display("TB_CAM_SEQ: FAIL watchdog");
        $finish;
    end
endmodule
