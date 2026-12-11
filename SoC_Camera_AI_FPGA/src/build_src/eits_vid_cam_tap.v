// eits_vid_cam_tap - PCLK-domain pixel tap that feeds eits_camera_vfb_line_bridge (EyeInTheSky V2, ARCH_fast 6).
//
// The verified camera snapshot block (eits_cam_sub / eits_cam_cap, 8,657-check testbench) stays bit-identical:
// this tap is a SECOND, independent copy of the pixel packer on the same camera nets (two loads per net), plus
// the two registers the predecessor keeps for the bridge. It is the structure of the predecessor top
// (PRED/src/top.v: cmos_8_16bit_m0, cmos_vsync_q, bridge_href_r), reset by a three-edge PCLK synchroniser.
//
// Ports (all synchronous to cmos_pclk except arst_n)
//   cmos_pclk        in   camera pixel clock (up to ~84 MHz), the only clock of this module
//   arst_n           in   active-low reset request, ASYNCHRONOUS assertion (any domain), e.g. the V2 top's bridge_arst_n = por_ok & tmds_lock_q & shell_run_q & cam_cfg_c
//                         & br_rel_q (cam_cfg_c = cam_cfg_done in the clk domain; br_rel_q: release only at a PCLK edge that sees HREF low, REV D1). Release is synchronised here.
//   cmos_db[7:0]     in   camera data (first byte of a pixel pair = high byte, {R5,G6,B5})
//   cmos_href        in   camera HREF
//   cmos_vsync       in   camera VSYNC
//   The three camera inputs are the signals the top delivers: in the V2 top they are the pin-registered copies
//   cmos_db_r / cmos_href_r / cmos_vsync_r (one plain flip-flop on cmos_pclk right after the pads, no reset, no
//   enable), the SAME nets that feed eits_cam_sub, so the tap and the snapshot path keep their relative alignment
//   (both see +1 PCLK). Nothing in this module depends on whether the pad register stage exists.
//   cam_frame_start  out  one-PCLK pulse, = (vs_q == 2'b01): VSYNC rising edge seen one PCLK ago
//   cam_href         out  HREF registered once (href_q)
//   cam_pixel_valid  out  one-PCLK pulse per assembled word (de_o of cmos_8_16bit): a clock ENABLE, never a clock
//   cam_rgb565[15:0] out  assembled word {first byte, second byte}; holds its value between words
//   These four outputs connect 1:1 to cam_frame_start / cam_href / cam_pixel_valid / cam_rgb565 of the bridge.
//
// Clock domain: cmos_pclk. Reset: arst_n through snn_reset_sync (STAGES = 3): asserts immediately (no PCLK
//   needed - the PCLK is off until the sensor is configured), releases three PCLK edges after arst_n goes high.
//   While in reset all outputs are 0.
//
// Behaviour and latency (cycles are PCLK edges; "sample" = value seen by a flip-flop at an edge)
//   vs_q   : {vs_q[0], cmos_vsync} shifted every PCLK. vs_q[0] = VSYNC delayed 1, vs_q[1] = delayed 2.
//   cam_frame_start = vs_q[0] & ~vs_q[1]: high during the cycle that follows the first edge that sampled VSYNC
//            high, i.e. ONE PCLK EARLIER than eits_cam_cap's own vs_rise (= vs_s2 & ~vs_s3). The bridge needs this
//            margin before the first HREF of the frame (the snapshot block's vs_rise would be one cycle late).
//   cam_href = cmos_href delayed 1. cmos_8_16bit registers its word and de_o together (one PCLK after the second
//            byte), so cam_pixel_valid = 1 implies cam_href = 1 in the same cycle, as the bridge expects, and
//            the last word of a line is still qualified when raw HREF has already fallen.
//   Word k of a line (bytes 2k, 2k+1 sampled at edges t, t+1) is visible, with cam_pixel_valid = 1, in the cycle
//   after edge t+1; cam_href rose one cycle after the first byte was sampled.
//   Release: after arst_n rises, rstn rises after edge 3; vs_q/href_q start to follow the pins at edge 4.
//   The first line seen after a mid-line release is NOT ignored: href_q is 0 during reset, so the bridge arms itself at its first live edge and sees a false HREF rise one edge later,
//   captures a truncated line and raises cam_line_bad (STICKY[2], LED4; REV D1). The V2 top therefore requests the release only at a PCLK edge that sees cmos_href_r = 0 (br_rel_q); a line whose HREF rises within the next three edges is still truncated. A release in the middle of a VSYNC pulse produces one early cam_frame_start.
//
// Other modules: cmos_8_16bit is instantiated from the shared camera sources (rtl/cam/cmos_8_16bit.v, verbatim
// predecessor file, NOT copied) and snn_reset_sync from this directory.
module eits_vid_cam_tap (
    input  wire        cmos_pclk,
    input  wire        arst_n,
    input  wire [7:0]  cmos_db,
    input  wire        cmos_href,
    input  wire        cmos_vsync,
    output wire        cam_frame_start,
    output wire        cam_href,
    output wire        cam_pixel_valid,
    output wire [15:0] cam_rgb565
);
    // Three-edge synchronous release of the common asynchronous reset in the PCLK domain.
    wire rstn;
    snn_reset_sync #(.STAGES(3)) u_rs (
        .clk    (cmos_pclk),
        .arst_n (arst_n),
        .srst_n (rstn)
    );

    // VSYNC / HREF registers (declaration initialisers = FPGA power-up values, kept next to the asynchronous clear).
    /* verilator lint_off PROCASSINIT */
    reg [1:0] vs_q   = 2'b00;
    reg       href_q = 1'b0;
    /* verilator lint_on PROCASSINIT */

    always @(posedge cmos_pclk or negedge rstn) begin
        if (!rstn) begin
            vs_q   <= 2'b00;
            href_q <= 1'b0;
        end else begin
            vs_q   <= {vs_q[0], cmos_vsync};
            href_q <= cmos_href;
        end
    end

    assign cam_frame_start = (vs_q == 2'b01);
    assign cam_href        = href_q;

    // Second pixel packer (the snapshot path in eits_cam_cap owns the first one). hblank is not used.
    /* verilator lint_off PINCONNECTEMPTY */
    cmos_8_16bit u_px (
        .rst     (~rstn),
        .pclk    (cmos_pclk),
        .pdata_i (cmos_db),
        .de_i    (cmos_href),
        .pdata_o (cam_rgb565),
        .hblank  (),
        .de_o    (cam_pixel_valid)
    );
    /* verilator lint_on PINCONNECTEMPTY */
endmodule
