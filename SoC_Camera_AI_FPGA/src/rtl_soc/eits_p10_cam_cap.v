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
module eits_p10_cam_cap #(parameter integer SNAP_AW = 4) (   // P10 copy: V1 snapshot RAM address width (13 = V2, product 4, D-14)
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
    // Local fabric input stage cuts cross-die IOB124 -> u_px/pdata_o/CE path on cmos_pclk.
    // All three DVP inputs shift uniformly by +1 PCLK cycle, preserving vs/href/px alignment.
    reg        vs_in_q = 1'b0;
    reg        vs_s1 = 1'b0, vs_s2 = 1'b0, vs_s3 = 1'b0;
    reg        vs_tog_q = 1'b0;
    reg [19:0] pc_bin = 20'd0;
    reg [19:0] pc_gray_q = 20'd0;

    // VSYNC is source-synchronous data (same as the predecessor: counted inside the PCLK domain).
    // vs_s2 / ~vs_s3 is aligned with the pixel stream of cmos_8_16bit (px_valid / line start): both
    // appear two PCLK cycles after the corresponding input cycle.
    wire vs_rise = vs_s2 & ~vs_s3;

    // 4-bit nibble lookahead incrementer keeps pc_bin + 1 at <=5 LUT levels before Gray XOR.
    wire       pc_p0 = &pc_bin[3:0];
    wire       pc_p1 = &pc_bin[7:4];
    wire       pc_p2 = &pc_bin[11:8];
    wire       pc_p3 = &pc_bin[15:12];
    wire [3:0] pc_cin = {
        pc_p0 & pc_p1 & pc_p2 & pc_p3,
        pc_p0 & pc_p1 & pc_p2,
        pc_p0 & pc_p1,
        pc_p0
    };
    wire [3:0] pc_n0 = pc_bin[3:0]   + 4'd1;
    wire [3:0] pc_n1 = pc_cin[0] ? (pc_bin[7:4]   + 4'd1) : pc_bin[7:4];
    wire [3:0] pc_n2 = pc_cin[1] ? (pc_bin[11:8]  + 4'd1) : pc_bin[11:8];
    wire [3:0] pc_n3 = pc_cin[2] ? (pc_bin[15:12] + 4'd1) : pc_bin[15:12];
    wire [3:0] pc_n4 = pc_cin[3] ? (pc_bin[19:16] + 4'd1) : pc_bin[19:16];
    wire [19:0] pc_bin_nxt = {pc_n4, pc_n3, pc_n2, pc_n1, pc_n0};

    always @(posedge cmos_pclk or negedge rstn_a) begin
        if (!rstn_a) begin
            vs_in_q   <= 1'b0;
            vs_s1     <= 1'b0;
            vs_s2     <= 1'b0;
            vs_s3     <= 1'b0;
            vs_tog_q  <= 1'b0;
            pc_bin    <= 20'd0;
            pc_gray_q <= 20'd0;
        end else begin
            vs_in_q <= cmos_vsync;
            vs_s1 <= vs_in_q;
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
    reg        href_in_q;
    reg  [7:0] db_in_q;
    always @(posedge cmos_pclk or negedge rstn_b) begin
        if (!rstn_b) begin
            href_in_q <= 1'b0;
            db_in_q   <= 8'd0;
        end else begin
            href_in_q <= cmos_href;
            db_in_q   <= cmos_db;
        end
    end
    cmos_8_16bit u_px (
        .rst     (~rstn_b),
        .pclk    (cmos_pclk),
        .pdata_i (db_in_q),
        .de_i    (href_in_q),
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
    reg         lines_ffff_q;               // pre-registered (lines == 16'hFFFF)
    reg  [15:0] xcnt;                       // pixels so far in the current line (saturating)
    reg  [15:0] xcnt_p2_q;                  // always xcnt + 16'd2 when !xcnt_eq_max_q
    reg  [15:0] max_pix;                    // largest xcnt reached by any line of the frame
    reg         xcnt_eq_max_q;              // pre-registered (xcnt == max_pix); invariant xcnt <= max_pix
    reg         xcnt_p1_eq_max_q;           // pre-registered ((xcnt + 1) == max_pix)
    reg         xcnt_ffff_q;                // pre-registered (xcnt == 16'hFFFF)
    reg         xcnt_lo_ff_q;               // pre-registered (xcnt[7:0] == 8'hFF)
    reg         xcnt_p2_lo_ff_q;            // pre-registered (xcnt_p2_q[7:0] == 8'hFF)
    reg         max_z_q;                    // pre-registered (max_pix == 16'd0)
    reg         max_one_q;                  // pre-registered (max_pix == 16'd1)
    reg  [2:0]  x8, y8;                     // x mod 8, y mod 8 of the current pixel
    reg  [7:0]  xcol, yrow;                 // x/8, y/8 (saturating at 255)
    reg  [12:0] rowb;                       // yrow * 80 (index of the first word of the row)
    reg  [31:0] sum;
    reg  [5:0]  cnt_lo_q;
    reg  [4:0]  cnt_mid_q, cnt_hi_q;
    reg         cnt_c0_q, cnt_c1_q;
    wire [15:0] cnt = {cnt_hi_q, cnt_mid_q, cnt_lo_q};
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

    wire [7:0]  xcol_inc       = (xcol  == 8'hFF)   ? xcol  : xcol  + 8'd1;
    wire [7:0]  yrow_inc       = (yrow  == 8'hFF)   ? yrow  : yrow  + 8'd1;
    wire [7:0]  xcnt_lo_inc    = xcnt[7:0] + 8'd1;
    wire [7:0]  xcnt_hi_inc    = xcnt_lo_ff_q ? (xcnt[15:8] + 8'd1) : xcnt[15:8];
    wire [15:0] xcnt_inc       = xcnt_ffff_q ? xcnt : {xcnt_hi_inc, xcnt_lo_inc};
    // Keep the 8-bit increments independent of px_valid/max_pix_15_12 so Gowin maps
    // them to fast ALU chains rather than folding into an 8-stage LUT2 ripple chain.
    wire [7:0] xcnt_p2_lo_p1 = xcnt_p2_q[7:0]  + 8'd1;
    wire [7:0] xcnt_p2_hi_p1 = xcnt_p2_q[15:8] + 8'd1;
    wire [7:0]  xcnt_p2_lo_inc = xcnt_p2_lo_p1;
    wire [7:0]  xcnt_p2_hi_inc = xcnt_p2_lo_ff_q ? xcnt_p2_hi_p1 : xcnt_p2_q[15:8];
    wire [15:0] xcnt_p2_inc    = xcnt_ffff_q ? xcnt_p2_q : {xcnt_p2_hi_inc, xcnt_p2_lo_inc};
    wire [15:0] lines_inc      = lines_ffff_q ? lines : (lines + 16'd1);
    wire        cap_max_upd    = px_ok && xcnt_eq_max_q && !xcnt_ffff_q;
    wire        cap_max_z_nx   = cap_max_upd ? 1'b0 : max_z_q;
    wire        cap_max_one_nx = cap_max_upd ? (xcnt == 16'd0) : max_one_q;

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
            lines_ffff_q <= 1'b0;
            xcnt      <= 16'd0;
            xcnt_p2_q <= 16'd2;
            max_pix   <= 16'd0;
            xcnt_eq_max_q    <= 1'b1;
            xcnt_p1_eq_max_q <= 1'b0;
            xcnt_ffff_q      <= 1'b0;
            xcnt_lo_ff_q     <= 1'b0;
            xcnt_p2_lo_ff_q  <= 1'b0;
            max_z_q          <= 1'b1;
            max_one_q        <= 1'b0;
            x8        <= 3'd0;
            y8        <= 3'd0;
            xcol      <= 8'd0;
            yrow      <= 8'd0;
            rowb      <= 13'd0;
            sum       <= 32'd0;
            cnt_lo_q  <= 6'd0;
            cnt_mid_q <= 5'd0;
            cnt_hi_q  <= 5'd0;
            cnt_c0_q  <= 1'b0;
            cnt_c1_q  <= 1'b0;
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
            hr_q1 <= href_in_q;
            hr_q2 <= hr_q1;

            // ---- write pipeline stage 1 and accumulators (count / sum of exactly what is written)
            w_en_e <= store0 & ~xcol[0];
            w_en_o <= store0 &  xcol[0];
            w_any  <= store0;
            w_addr <= rowb + {6'd0, xcol[7:1]};
            w_data <= px_data;
            if (w_any) begin
                sum <= sum + {16'd0, w_data};
                cnt_lo_q <= cnt_lo_q + 6'd1;
                if (cnt_c0_q) begin
                    cnt_mid_q <= cnt_mid_q + 5'd1;
                    if (cnt_c1_q) cnt_hi_q <= cnt_hi_q + 5'd1;
                end
                cnt_c0_q <= (cnt_lo_q == 6'h3E);
                cnt_c1_q <= cnt_c0_q ? (cnt_mid_q == 5'h1E) : cnt_c1_q;
            end

            // ---- pixel / line bookkeeping while a frame is being captured
            if (st == S_CAPT) begin
                if (px_ok) begin
                    x8   <= x8 + 3'd1;
                    if (x8 == 3'd7) xcol <= xcol_inc;
                    xcnt <= xcnt_inc;
                    if (cap_max_upd) max_pix <= xcnt_inc;
                end
                if (ls) begin
                    lines            <= lines_inc;
                    lines_ffff_q     <= lines_ffff_q || (lines == 16'hFFFE);
                    x8               <= 3'd0;
                    xcol             <= 8'd0;
                    xcnt             <= 16'd0;
                    xcnt_p2_q        <= 16'd2;
                    xcnt_ffff_q      <= 1'b0;
                    xcnt_lo_ff_q     <= 1'b0;
                    xcnt_p2_lo_ff_q  <= 1'b0;
                    xcnt_eq_max_q    <= cap_max_z_nx;
                    xcnt_p1_eq_max_q <= cap_max_one_nx;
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
                end else if (px_ok) begin
                    xcnt_ffff_q     <= xcnt_ffff_q || (xcnt == 16'hFFFE);
                    xcnt_lo_ff_q    <= xcnt_ffff_q ? xcnt_lo_ff_q : (xcnt[7:0] == 8'hFE);
                    xcnt_p2_q       <= xcnt_p2_inc;
                    xcnt_p2_lo_ff_q <= xcnt_ffff_q ? xcnt_p2_lo_ff_q : (xcnt_p2_q[7:0] == 8'hFE);
                    if (xcnt_eq_max_q) begin
                        xcnt_eq_max_q    <= 1'b1;
                        xcnt_p1_eq_max_q <= 1'b0;
                    end else begin
                        xcnt_eq_max_q    <= xcnt_p1_eq_max_q;
                        xcnt_p1_eq_max_q <= (xcnt_p2_q == max_pix);
                    end
                end
                max_z_q   <= cap_max_z_nx;
                max_one_q <= cap_max_one_nx;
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
                        lines_ffff_q <= 1'b0;
                        xcnt      <= 16'd0;
                        xcnt_p2_q <= 16'd2;
                        max_pix   <= 16'd0;
                        xcnt_eq_max_q    <= 1'b1;
                        xcnt_p1_eq_max_q <= 1'b0;
                        xcnt_ffff_q      <= 1'b0;
                        xcnt_lo_ff_q     <= 1'b0;
                        xcnt_p2_lo_ff_q  <= 1'b0;
                        max_z_q          <= 1'b1;
                        max_one_q        <= 1'b0;
                        x8        <= 3'd0;
                        y8        <= 3'd0;
                        xcol      <= 8'd0;
                        yrow      <= 8'd0;
                        rowb      <= 13'd0;
                        sum       <= 32'd0;
                        cnt_lo_q  <= 6'd0;
                        cnt_mid_q <= 5'd0;
                        cnt_hi_q  <= 5'd0;
                        cnt_c0_q  <= 1'b0;
                        cnt_c1_q  <= 1'b0;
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
    eits_cam_ram #(.AW(SNAP_AW)) u_ram_e (
        .wclk(cmos_pclk), .we(w_en_e), .wa(w_addr[SNAP_AW-1:0]), .wd(w_data),
        .rclk(rd_clk),    .ra(rd_addr[SNAP_AW-1:0]), .rd(rd_e)
    );
    eits_cam_ram #(.AW(SNAP_AW)) u_ram_o (
        .wclk(cmos_pclk), .we(w_en_o), .wa(w_addr[SNAP_AW-1:0]), .wd(w_data),
        .rclk(rd_clk),    .ra(rd_addr[SNAP_AW-1:0]), .rd(rd_o)
    );
    assign rd_data = {rd_o, rd_e};
endmodule
