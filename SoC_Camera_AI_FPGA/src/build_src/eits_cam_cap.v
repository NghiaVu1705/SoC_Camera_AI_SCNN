// eits_cam_cap - camera PCLK-domain front-end: pixel assembly, decimated one-frame capture into two
// BSRAM banks, VSYNC event source, PCLK edge counter (Gray) and the published capture results.
//
// Capture rule (CAM_CSR_V1.md): after ARM, the frame starts at the next VSYNC rising edge and ends at
// the VSYNC rising edge after that. Pixel (x, y) of the frame (x = pixel index inside the HREF line,
// y = HREF line index since the frame-start VSYNC) is stored iff x%8==0 && y%8==0 && x/8<160 &&
// y/8<90, at buffer index (y/8)*160 + x/8. The index parity selects the bank (even / odd) and
// index>>1 the address, so bank_even[k] / bank_odd[k] = pixels 2k / 2k+1 and the CPU reads
// {bank_odd[k], bank_even[k]} as one 32-bit word on the hclk read port.
//
// Clock domains and reset
//   cmos_pclk   all logic here, except the read side of the two RAMs (rd_clk = hclk).
//   rstn_a      = hresetn, asynchronous assertion, synchronous release in PCLK (eits_cam_rsync). Clears the
//               always-on measurement logic (VSYNC edge detector + toggle, PCLK edge counter).
//   rstn_b      = hresetn & camera-in-RUN (cap_arst_n, a hclk flip-flop), same idiom. Clears the capture
//               engine (ARM toggle receiver, FSM, counters, results, valid). Asserting it aborts an armed
//               or running capture even when the PCLK is stopped (the sensor emits no PCLK before it has
//               been configured, or while it is power-cycled); the hclk side clears CAP_BUSY on the same
//               condition.
//   All flip-flops use the reset as an asynchronous clear (reset assertion needs no clock edge).
//
// Crossings
//   hclk -> pclk  arm_tog      toggle (hclk flip-flop), 2-FF synchronised + edge detect here.
//   pclk -> hclk  vs_tog       toggle per VSYNC rising edge (hclk side counts the events: FRAME_CNT)
//                 pclk_gray    20-bit Gray PCLK edge counter (hclk side: eits_cam_pmeas)
//                 res_valid    level, set one full PCLK cycle after res_* are loaded at frame end (so the data
//                              are stable before the flag), cleared when the next ARM request is received
//                              (or on abort): the hclk side copies res_* only after it has seen res_valid
//                              rise through its 2-FF synchroniser, i.e. while they are stable.
//                 res_*        multi-bit results, loaded only at frame end while res_valid = 0.
//
// Assumptions about the sensor timing: at least 2 PCLK cycles between the last HREF-high cycle of a
// frame and the VSYNC rising edge that ends it, and between a VSYNC rising edge and the first HREF
// cycle of the next frame (the OV5640 has many lines of blanking on both sides).
module eits_cam_cap (
    input  wire        cmos_pclk,
    input  wire        hresetn,        // system reset (active low)
    input  wire        cap_arst_n,     // hresetn & camera-in-RUN, registered in hclk
    input  wire        cmos_vsync,
    input  wire        cmos_href,
    input  wire [7:0]  cmos_db,

    input  wire        arm_tog,        // from hclk: toggles for every accepted ARM

    output wire [19:0] pclk_gray,
    output wire        vs_tog,
    output wire        res_valid,
    output wire [15:0] res_maxpix,
    output wire [15:0] res_lines,
    output wire [15:0] res_count,
    output wire [31:0] res_sum,

    input  wire        rd_clk,         // hclk
    input  wire [12:0] rd_addr,
    output wire [31:0] rd_data
);
    // ------------------------------------------------------------------ resets
    wire rstn_a, rstn_b;
    eits_cam_rsync u_rs_a (.clk(cmos_pclk), .arst_n(hresetn),    .srst_n(rstn_a));
    eits_cam_rsync u_rs_b (.clk(cmos_pclk), .arst_n(cap_arst_n), .srst_n(rstn_b));

    // ------------------------------------------------------------------ group A: always-on
    reg        vs_s1 = 1'b0, vs_s2 = 1'b0, vs_s3 = 1'b0;
    reg        vs_tog_q = 1'b0;
    reg [19:0] pc_bin = 20'd0;
    reg [19:0] pc_gray_q = 20'd0;

    // VSYNC is source-synchronous data (same as the predecessor: counted inside the PCLK domain).
    // vs_s2 / ~vs_s3 is aligned with the pixel stream of cmos_8_16bit (px_valid / line start): both
    // appear two PCLK cycles after the corresponding input cycle.
    wire vs_rise = vs_s2 & ~vs_s3;

    wire [19:0] pc_bin_nxt = pc_bin + 20'd1;

    always @(posedge cmos_pclk or negedge rstn_a) begin
        if (!rstn_a) begin
            vs_s1     <= 1'b0;
            vs_s2     <= 1'b0;
            vs_s3     <= 1'b0;
            vs_tog_q  <= 1'b0;
            pc_bin    <= 20'd0;
            pc_gray_q <= 20'd0;
        end else begin
            vs_s1 <= cmos_vsync;
            vs_s2 <= vs_s1;
            vs_s3 <= vs_s2;
            if (vs_rise) vs_tog_q <= ~vs_tog_q;
            pc_bin    <= pc_bin_nxt;
            pc_gray_q <= pc_bin_nxt ^ (pc_bin_nxt >> 1);
        end
    end

    assign vs_tog    = vs_tog_q;
    assign pclk_gray = pc_gray_q;

    // ------------------------------------------------------------------ pixel assembly (byte pairs)
    wire        px_valid;          // one PCLK pulse per assembled RGB565 word
    wire [15:0] px_data;           // {first byte, second byte}
    /* verilator lint_off PINCONNECTEMPTY */
    cmos_8_16bit u_px (
        .rst     (~rstn_b),
        .pclk    (cmos_pclk),
        .pdata_i (cmos_db),
        .de_i    (cmos_href),
        .pdata_o (px_data),
        .hblank  (),
        .de_o    (px_valid)
    );
    /* verilator lint_on PINCONNECTEMPTY */

    // ------------------------------------------------------------------ group B: capture engine
    localparam [1:0] S_IDLE = 2'd0, S_ARMED = 2'd1, S_CAPT = 2'd2;

    reg  [1:0]  st;
    reg         a1, a2, a3;                 // ARM toggle synchroniser + previous value
    reg         hr_q1, hr_q2;               // HREF delayed (line start detection)
    reg         have_line;                  // at least one line started in this frame
    reg  [15:0] lines;                      // lines started in this frame (saturating)
    reg  [15:0] xcnt;                       // pixels so far in the current line (saturating)
    reg  [15:0] max_pix;                    // largest xcnt reached by any line of the frame
    reg  [2:0]  x8, y8;                     // x mod 8, y mod 8 of the current pixel
    reg  [7:0]  xcol, yrow;                 // x/8, y/8 (saturating at 255)
    reg  [12:0] rowb;                       // yrow * 80 (index of the first word of the row)
    reg  [31:0] sum;
    reg  [15:0] cnt;
    // write pipeline stage 1 (registered store decision + RAM write port)
    reg         w_en_e, w_en_o, w_any;
    reg  [12:0] w_addr;
    reg  [15:0] w_data;
    // published results
    reg         pub;                        // results loaded this cycle -> raise rv next cycle
    reg         rv;
    reg  [15:0] r_maxpix, r_lines, r_count;
    reg  [31:0] r_sum;

    wire arm_req = a2 ^ a3;
    wire ls      = hr_q1 & ~hr_q2;          // line start, aligned with px_valid of the first pair
    wire px_ok   = px_valid & (st == S_CAPT) & have_line;

    wire [7:0]  xcol_inc  = (xcol  == 8'hFF)   ? xcol  : xcol  + 8'd1;
    wire [7:0]  yrow_inc  = (yrow  == 8'hFF)   ? yrow  : yrow  + 8'd1;
    wire [15:0] xcnt_inc  = (xcnt  == 16'hFFFF) ? xcnt  : xcnt  + 16'd1;
    wire [15:0] lines_inc = (lines == 16'hFFFF) ? lines : lines + 16'd1;

    wire store0 = px_ok & (x8 == 3'd0) & (y8 == 3'd0) & (xcol < 8'd160) & (yrow < 8'd90);

    always @(posedge cmos_pclk or negedge rstn_b) begin
        if (!rstn_b) begin
            st        <= S_IDLE;
            a1        <= 1'b0;
            a2        <= 1'b0;
            a3        <= 1'b0;
            hr_q1     <= 1'b0;
            hr_q2     <= 1'b0;
            have_line <= 1'b0;
            lines     <= 16'd0;
            xcnt      <= 16'd0;
            max_pix   <= 16'd0;
            x8        <= 3'd0;
            y8        <= 3'd0;
            xcol      <= 8'd0;
            yrow      <= 8'd0;
            rowb      <= 13'd0;
            sum       <= 32'd0;
            cnt       <= 16'd0;
            w_en_e    <= 1'b0;
            w_en_o    <= 1'b0;
            w_any     <= 1'b0;
            w_addr    <= 13'd0;
            w_data    <= 16'd0;
            pub       <= 1'b0;
            rv        <= 1'b0;
            r_maxpix  <= 16'd0;
            r_lines   <= 16'd0;
            r_count   <= 16'd0;
            r_sum     <= 32'd0;
        end else begin
            a1    <= arm_tog;
            a2    <= a1;
            a3    <= a2;
            hr_q1 <= cmos_href;
            hr_q2 <= hr_q1;

            // ---- write pipeline stage 1 and accumulators (count / sum of exactly what is written)
            w_en_e <= store0 & ~xcol[0];
            w_en_o <= store0 &  xcol[0];
            w_any  <= store0;
            w_addr <= rowb + {6'd0, xcol[7:1]};
            w_data <= px_data;
            if (w_any) begin
                sum <= sum + {16'd0, w_data};
                cnt <= cnt + 16'd1;
            end

            // ---- pixel / line bookkeeping while a frame is being captured
            if (st == S_CAPT) begin
                if (px_ok) begin
                    x8   <= x8 + 3'd1;
                    if (x8 == 3'd7) xcol <= xcol_inc;
                    xcnt <= xcnt_inc;
                    if (xcnt_inc > max_pix) max_pix <= xcnt_inc;
                end
                if (ls) begin
                    lines <= lines_inc;
                    x8    <= 3'd0;
                    xcol  <= 8'd0;
                    xcnt  <= 16'd0;
                    if (!have_line) begin
                        have_line <= 1'b1;
                        y8        <= 3'd0;
                        yrow      <= 8'd0;
                        rowb      <= 13'd0;
                    end else begin
                        y8 <= y8 + 3'd1;
                        if (y8 == 3'd7) begin
                            yrow <= yrow_inc;
                            rowb <= rowb + 13'd80;
                        end
                    end
                end
            end

            // ---- result flag follows the result registers by one cycle
            if (pub) begin
                pub <= 1'b0;
                rv  <= 1'b1;
            end

            // ---- capture FSM
            case (st)
                S_IDLE: begin
                    if (arm_req) begin
                        st  <= S_ARMED;
                        rv  <= 1'b0;                // results of the previous frame are being replaced
                        pub <= 1'b0;
                    end
                end
                S_ARMED: begin
                    if (vs_rise) begin
                        st        <= S_CAPT;        // frame start
                        have_line <= 1'b0;
                        lines     <= 16'd0;
                        xcnt      <= 16'd0;
                        max_pix   <= 16'd0;
                        x8        <= 3'd0;
                        y8        <= 3'd0;
                        xcol      <= 8'd0;
                        yrow      <= 8'd0;
                        rowb      <= 13'd0;
                        sum       <= 32'd0;
                        cnt       <= 16'd0;
                    end
                end
                S_CAPT: begin
                    if (vs_rise) begin              // frame end: publish
                        st       <= S_IDLE;
                        r_maxpix <= max_pix;
                        r_lines  <= lines;
                        r_count  <= cnt;
                        r_sum    <= sum;
                        pub      <= 1'b1;
                    end
                end
                default: st <= S_IDLE;
            endcase
        end
    end

    assign res_valid  = rv;
    assign res_maxpix = r_maxpix;
    assign res_lines  = r_lines;
    assign res_count  = r_count;
    assign res_sum    = r_sum;

    // ------------------------------------------------------------------ the two BSRAM banks
    wire [15:0] rd_e, rd_o;
    eits_cam_ram u_ram_e (
        .wclk(cmos_pclk), .we(w_en_e), .wa(w_addr), .wd(w_data),
        .rclk(rd_clk),    .ra(rd_addr), .rd(rd_e)
    );
    eits_cam_ram u_ram_o (
        .wclk(cmos_pclk), .we(w_en_o), .wa(w_addr), .wd(w_data),
        .rclk(rd_clk),    .ra(rd_addr), .rd(rd_o)
    );
    assign rd_data = {rd_o, rd_e};
endmodule
