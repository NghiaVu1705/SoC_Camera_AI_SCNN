`default_nettype none

// Camera-byte-domain to VFB-word-domain line bridge.
//
// Complete RGB565 lines are captured into one of two exact-part SDP banks and
// published with per-bank toggle handshakes.  Only complete descriptors are
// replayed, so the VFB sees a word clock and continuous line DE.
module eits_camera_vfb_line_bridge #(
    parameter integer LINE_PIXELS     = 1280,
    parameter integer VS_PULSE_CYCLES = 4
) (
    input  wire        arst_n,

    input  wire        cam_clk,
    input  wire        cam_frame_start,
    input  wire        cam_href,
    input  wire        cam_pixel_valid,
    input  wire [15:0] cam_rgb565,

    input  wire        vfb_clk,
    output wire        vfb_vs,
    output wire        vfb_de,
    output wire [15:0] vfb_rgb565,

    output wire        cam_line_bad_pulse,
    output wire        cam_overflow_pulse
);

    localparam [1:0] CAM_IDLE    = 2'd0;
    localparam [1:0] CAM_CAPTURE = 2'd1;
    localparam [1:0] CAM_DROP    = 2'd2;

    localparam [2:0] VFB_IDLE      = 3'd0;
    localparam [2:0] VFB_VS        = 3'd1;
    localparam [2:0] VFB_PREFETCH  = 3'd2;
    localparam [2:0] VFB_LOAD_FIRST = 3'd3;
    localparam [2:0] VFB_STREAM    = 3'd4;
    localparam [2:0] VFB_GAP       = 3'd5;

    // The public integer parameter is legal only in the 1..2048 range.  Use
    // explicit counter-width views for datapath comparisons so no implicit
    // 32-bit promotion changes the intended unsigned arithmetic.
    localparam [11:0] LINE_PIXELS_COUNT = LINE_PIXELS[11:0];
    localparam [10:0] LINE_LAST_INDEX   =
        LINE_PIXELS_COUNT[10:0] - 11'd1;

    // A legal positive pulse count only visits 0..VS_PULSE_CYCLES-1.
    // Keep one bit for P=1, and retain the legacy 32-bit counter for P<=0.
    // The guarded clog2 argument is always positive, including that fallback.
    localparam integer VS_COUNT_WIDTH = (VS_PULSE_CYCLES <= 0) ? 32 :
        $clog2((VS_PULSE_CYCLES > 1) ? VS_PULSE_CYCLES : 2);
    localparam [31:0] VS_LAST_COUNT = VS_PULSE_CYCLES - 1;

    // Common asynchronous assertion with independent three-edge synchronous
    // release in the two clock domains.
    (* ASYNC_REG = "TRUE" *) reg [2:0] cam_reset_pipe;
    (* ASYNC_REG = "TRUE" *) reg [2:0] vfb_reset_pipe;
    wire cam_resetn;
    wire vfb_resetn;

    always @(posedge cam_clk or negedge arst_n) begin
        if (!arst_n)
            cam_reset_pipe <= 3'b000;
        else
            cam_reset_pipe <= {cam_reset_pipe[1:0], 1'b1};
    end

    always @(posedge vfb_clk or negedge arst_n) begin
        if (!arst_n)
            vfb_reset_pipe <= 3'b000;
        else
            vfb_reset_pipe <= {vfb_reset_pipe[1:0], 1'b1};
    end

    assign cam_resetn = cam_reset_pipe[2];
    assign vfb_resetn = vfb_reset_pipe[2];

    // Per-bank publication and acknowledgement toggles.  Each receiving
    // domain uses two explicit synchronizer stages.
    reg [1:0] publish_toggle_cam;
    reg [1:0] acknowledge_toggle_vfb;

    (* ASYNC_REG = "TRUE" *) reg [1:0] acknowledge_sync_cam_s1;
    (* ASYNC_REG = "TRUE" *) reg [1:0] acknowledge_sync_cam_s2;
    (* ASYNC_REG = "TRUE" *) reg [1:0] publish_sync_vfb_s1;
    (* ASYNC_REG = "TRUE" *) reg [1:0] publish_sync_vfb_s2;

    always @(posedge cam_clk or negedge arst_n) begin
        if (!arst_n) begin
            acknowledge_sync_cam_s1 <= 2'b00;
            acknowledge_sync_cam_s2 <= 2'b00;
        end else if (!cam_resetn) begin
            acknowledge_sync_cam_s1 <= 2'b00;
            acknowledge_sync_cam_s2 <= 2'b00;
        end else begin
            acknowledge_sync_cam_s1 <= acknowledge_toggle_vfb;
            acknowledge_sync_cam_s2 <= acknowledge_sync_cam_s1;
        end
    end

    always @(posedge vfb_clk or negedge arst_n) begin
        if (!arst_n) begin
            publish_sync_vfb_s1 <= 2'b00;
            publish_sync_vfb_s2 <= 2'b00;
        end else if (!vfb_resetn) begin
            publish_sync_vfb_s1 <= 2'b00;
            publish_sync_vfb_s2 <= 2'b00;
        end else begin
            publish_sync_vfb_s1 <= publish_toggle_cam;
            publish_sync_vfb_s2 <= publish_sync_vfb_s1;
        end
    end

    // Bundled descriptor metadata is written a full cam_clk before its publish
    // toggle and remains unchanged until the matching acknowledgement returns.
    reg [1:0] bank_frame_marker_cam;
    reg [1:0] bank_sequence_cam;

    reg [1:0] cam_state;
    reg       cam_href_d;
    reg       cam_line_armed;
    reg       capture_bank_cam;
    reg [11:0] capture_pixel_count_cam;
    reg       capture_too_long_cam;
    reg       frame_marker_pending_cam;
    reg       bank_preference_cam;
    reg       next_sequence_cam;

    reg [1:0] bank_reserved_cam;
    reg       publish_pending_cam;
    reg       publish_bank_cam;

    reg       cam_line_bad_reg;
    reg       cam_overflow_reg;

    wire cam_href_rise;
    wire cam_href_fall;
    wire bank0_free_cam;
    wire bank1_free_cam;
    wire any_bank_free_cam;
    wire selected_start_bank_cam;
    wire start_capture_cam;
    wire start_pixel_accept_cam;
    wire capture_pixel_accept_cam;

    assign cam_href_rise = cam_href && !cam_href_d;
    assign cam_href_fall = !cam_href && cam_href_d;

    assign bank0_free_cam =
        (publish_toggle_cam[0] == acknowledge_sync_cam_s2[0]) &&
        !bank_reserved_cam[0];
    assign bank1_free_cam =
        (publish_toggle_cam[1] == acknowledge_sync_cam_s2[1]) &&
        !bank_reserved_cam[1];
    assign any_bank_free_cam = bank0_free_cam || bank1_free_cam;

    assign selected_start_bank_cam =
        (bank0_free_cam && bank1_free_cam) ? bank_preference_cam :
        bank0_free_cam ? 1'b0 : 1'b1;

    assign start_capture_cam =
        (cam_state == CAM_IDLE) && cam_line_armed && cam_href_rise &&
        any_bank_free_cam;
    assign start_pixel_accept_cam =
        start_capture_cam && cam_href && cam_pixel_valid;
    assign capture_pixel_accept_cam =
        (cam_state == CAM_CAPTURE) && !cam_frame_start && cam_href &&
        cam_pixel_valid &&
        (capture_pixel_count_cam < LINE_PIXELS_COUNT);

    assign cam_line_bad_pulse = cam_resetn && cam_line_bad_reg;
    assign cam_overflow_pulse = cam_resetn && cam_overflow_reg;

    // Exact SDP write port.  Invalid/overflowed lines may leave uncommitted RAM
    // contents, but no publication toggle is generated for them.
    wire        mem_wr_en;
    wire [11:0] mem_wr_addr;
    wire [15:0] mem_wr_data;

    assign mem_wr_en = cam_resetn &&
                       (start_pixel_accept_cam || capture_pixel_accept_cam);
    assign mem_wr_addr = start_pixel_accept_cam ?
                         {selected_start_bank_cam, 11'd0} :
                         {capture_bank_cam,
                          capture_pixel_count_cam[10:0]};
    assign mem_wr_data = cam_rgb565;

    // 4-bit chunked prefix +1 for capture_pixel_count_cam keeps increment under 4 LUT levels
    wire cap_c0 = &capture_pixel_count_cam[3:0];
    wire cap_c1 = cap_c0 & (&capture_pixel_count_cam[7:4]);
    wire [3:0] cap_n0 = capture_pixel_count_cam[3:0] + 4'd1;
    wire [3:0] cap_n1 = cap_c0 ? (capture_pixel_count_cam[7:4]  + 4'd1) : capture_pixel_count_cam[7:4];
    wire [3:0] cap_n2 = cap_c1 ? (capture_pixel_count_cam[11:8] + 4'd1) : capture_pixel_count_cam[11:8];
    wire [11:0] cap_pix_p1_w = {cap_n2, cap_n1, cap_n0};

    always @(posedge cam_clk or negedge arst_n) begin
        if (!arst_n) begin
            publish_toggle_cam      <= 2'b00;
            bank_frame_marker_cam   <= 2'b00;
            bank_sequence_cam       <= 2'b00;
            cam_state               <= CAM_IDLE;
            cam_href_d              <= 1'b0;
            cam_line_armed          <= 1'b0;
            capture_bank_cam        <= 1'b0;
            capture_pixel_count_cam <= 12'd0;
            capture_too_long_cam    <= 1'b0;
            frame_marker_pending_cam <= 1'b0;
            bank_preference_cam     <= 1'b0;
            next_sequence_cam       <= 1'b0;
            bank_reserved_cam       <= 2'b00;
            publish_pending_cam     <= 1'b0;
            publish_bank_cam        <= 1'b0;
            cam_line_bad_reg        <= 1'b0;
            cam_overflow_reg        <= 1'b0;
        end else if (!cam_resetn) begin
            publish_toggle_cam      <= 2'b00;
            bank_frame_marker_cam   <= 2'b00;
            bank_sequence_cam       <= 2'b00;
            cam_state               <= CAM_IDLE;
            cam_href_d              <= 1'b0;
            cam_line_armed          <= 1'b0;
            capture_bank_cam        <= 1'b0;
            capture_pixel_count_cam <= 12'd0;
            capture_too_long_cam    <= 1'b0;
            frame_marker_pending_cam <= 1'b0;
            bank_preference_cam     <= 1'b0;
            next_sequence_cam       <= 1'b0;
            bank_reserved_cam       <= 2'b00;
            publish_pending_cam     <= 1'b0;
            publish_bank_cam        <= 1'b0;
            cam_line_bad_reg        <= 1'b0;
            cam_overflow_reg        <= 1'b0;
        end else begin
            cam_href_d       <= cam_href;
            cam_line_bad_reg <= 1'b0;
            cam_overflow_reg <= 1'b0;

            if (!cam_href)
                cam_line_armed <= 1'b1;

            if (cam_frame_start)
                frame_marker_pending_cam <= 1'b1;

            // Metadata was staged on the prior clock.  Publishing now makes
            // the selected bank non-free until the read-side acknowledgement.
            if (publish_pending_cam) begin
                publish_toggle_cam[publish_bank_cam] <=
                    ~publish_toggle_cam[publish_bank_cam];
                bank_reserved_cam[publish_bank_cam] <= 1'b0;
                publish_pending_cam <= 1'b0;
            end

            case (cam_state)
                CAM_IDLE: begin
                    capture_pixel_count_cam <= 12'd0;
                    capture_too_long_cam    <= 1'b0;

                    if (cam_line_armed && cam_href_rise) begin
                        if (!any_bank_free_cam) begin
                            cam_overflow_reg <= 1'b1;
                            cam_state <= CAM_DROP;
                        end else begin
                            capture_bank_cam <= selected_start_bank_cam;
                            bank_preference_cam <=
                                ~selected_start_bank_cam;
                            capture_pixel_count_cam <=
                                cam_pixel_valid ? 12'd1 : 12'd0;
                            cam_state <= CAM_CAPTURE;
                        end
                    end
                end

                CAM_CAPTURE: begin
                    // A sampled HREF fall completes the old line first.  A
                    // simultaneous frame-start pulse is retained for the next
                    // successfully published line.
                    if (cam_href_fall) begin
                        if ((capture_pixel_count_cam == LINE_PIXELS_COUNT) &&
                            !capture_too_long_cam) begin
                            bank_frame_marker_cam[capture_bank_cam] <=
                                frame_marker_pending_cam;
                            bank_sequence_cam[capture_bank_cam] <=
                                next_sequence_cam;
                            bank_reserved_cam[capture_bank_cam] <= 1'b1;
                            publish_bank_cam <= capture_bank_cam;
                            publish_pending_cam <= 1'b1;
                            next_sequence_cam <= ~next_sequence_cam;
                            if (frame_marker_pending_cam &&
                                !cam_frame_start)
                                frame_marker_pending_cam <= 1'b0;
                        end else begin
                            cam_line_bad_reg <= 1'b1;
                        end

                        capture_pixel_count_cam <= 12'd0;
                        capture_too_long_cam <= 1'b0;
                        cam_state <= CAM_IDLE;
                    end else if (cam_frame_start) begin
                        // A frame marker while HREF remains active aborts the
                        // partial line and remains pending for a later line.
                        cam_line_bad_reg <= 1'b1;
                        capture_pixel_count_cam <= 12'd0;
                        capture_too_long_cam <= 1'b0;
                        cam_state <= CAM_DROP;
                    end else if (cam_href && cam_pixel_valid) begin
                        if (capture_pixel_count_cam < LINE_PIXELS_COUNT)
                            capture_pixel_count_cam <= cap_pix_p1_w;
                        else
                            capture_too_long_cam <= 1'b1;
                    end
                end

                CAM_DROP: begin
                    if (!cam_href)
                        cam_state <= CAM_IDLE;
                end

                default: begin
                    cam_state <= CAM_IDLE;
                    capture_pixel_count_cam <= 12'd0;
                    capture_too_long_cam <= 1'b0;
                end
            endcase
        end
    end

    // VFB-side descriptor selection is ordered by a one-bit publication
    // sequence.  At most two bank tokens can be outstanding, so consecutive
    // descriptors always have distinct sequence values.
    reg [2:0]  vfb_state;
    reg        expected_sequence_vfb;
    reg        active_bank_vfb;
    reg        active_publish_toggle_vfb;
    reg [10:0] stream_pixel_index_vfb;
    reg [VS_COUNT_WIDTH-1:0] vs_edge_count_vfb;
    reg [15:0] vfb_pixel_reg;

    wire bank0_pending_vfb;
    wire bank1_pending_vfb;
    wire bank0_expected_vfb;
    wire bank1_expected_vfb;
    wire descriptor_available_vfb;
    wire selected_descriptor_bank_vfb;

    assign bank0_pending_vfb =
        publish_sync_vfb_s2[0] != acknowledge_toggle_vfb[0];
    assign bank1_pending_vfb =
        publish_sync_vfb_s2[1] != acknowledge_toggle_vfb[1];
    assign bank0_expected_vfb =
        bank0_pending_vfb &&
        (bank_sequence_cam[0] == expected_sequence_vfb);
    assign bank1_expected_vfb =
        bank1_pending_vfb &&
        (bank_sequence_cam[1] == expected_sequence_vfb);
    assign descriptor_available_vfb =
        bank0_expected_vfb || bank1_expected_vfb;
    assign selected_descriptor_bank_vfb =
        bank0_expected_vfb ? 1'b0 : 1'b1;

    assign vfb_vs = vfb_resetn && (vfb_state == VFB_VS);
    assign vfb_de = vfb_resetn && (vfb_state == VFB_STREAM);
    assign vfb_rgb565 = (vfb_resetn && (vfb_state == VFB_STREAM)) ?
                        vfb_pixel_reg : 16'h0000;

    // Exact SDP read port.  VFB_PREFETCH requests pixel 0.  VFB_LOAD_FIRST
    // captures it while requesting pixel 1, and streaming stays one request
    // ahead of the registered public output.
    wire        mem_rd_en;
    wire        mem_rd_reset;
    wire [11:0] mem_rd_addr;
    wire [15:0] mem_dout;
    wire [11:0] stream_index_plus_two_vfb;

    assign stream_index_plus_two_vfb =
        {1'b0, stream_pixel_index_vfb} + 12'd2;
    assign mem_rd_en = vfb_resetn &&
        ((vfb_state == VFB_PREFETCH) ||
         ((vfb_state == VFB_LOAD_FIRST) && (LINE_PIXELS > 1)) ||
         ((vfb_state == VFB_STREAM) &&
          (stream_index_plus_two_vfb < LINE_PIXELS_COUNT)));
    assign mem_rd_addr = (vfb_state == VFB_PREFETCH) ?
                         {active_bank_vfb, 11'd0} :
                         (vfb_state == VFB_LOAD_FIRST) ?
                         {active_bank_vfb, 11'd1} :
                         {active_bank_vfb,
                          stream_index_plus_two_vfb[10:0]};
    assign mem_rd_reset = ~vfb_resetn;

    always @(posedge vfb_clk or negedge arst_n) begin
        if (!arst_n) begin
            acknowledge_toggle_vfb    <= 2'b00;
            vfb_state                 <= VFB_IDLE;
            expected_sequence_vfb     <= 1'b0;
            active_bank_vfb           <= 1'b0;
            active_publish_toggle_vfb <= 1'b0;
            stream_pixel_index_vfb    <= 11'd0;
            vs_edge_count_vfb         <= {VS_COUNT_WIDTH{1'b0}};
            vfb_pixel_reg             <= 16'h0000;
        end else if (!vfb_resetn) begin
            acknowledge_toggle_vfb    <= 2'b00;
            vfb_state                 <= VFB_IDLE;
            expected_sequence_vfb     <= 1'b0;
            active_bank_vfb           <= 1'b0;
            active_publish_toggle_vfb <= 1'b0;
            stream_pixel_index_vfb    <= 11'd0;
            vs_edge_count_vfb         <= {VS_COUNT_WIDTH{1'b0}};
            vfb_pixel_reg             <= 16'h0000;
        end else begin
            case (vfb_state)
                VFB_IDLE: begin
                    stream_pixel_index_vfb <= 11'd0;
                    vs_edge_count_vfb <= {VS_COUNT_WIDTH{1'b0}};
                    vfb_pixel_reg <= 16'h0000;

                    if (descriptor_available_vfb) begin
                        active_bank_vfb <= selected_descriptor_bank_vfb;
                        active_publish_toggle_vfb <=
                            publish_sync_vfb_s2[
                                selected_descriptor_bank_vfb
                            ];
                        if (bank_frame_marker_cam[
                                selected_descriptor_bank_vfb
                            ]) begin
                            vfb_state <= VFB_VS;
                        end else begin
                            vfb_state <= VFB_PREFETCH;
                        end
                    end
                end

                VFB_VS: begin
                    if (vs_edge_count_vfb == VS_LAST_COUNT[VS_COUNT_WIDTH-1:0]) begin
                        vs_edge_count_vfb <= {VS_COUNT_WIDTH{1'b0}};
                        vfb_state <= VFB_PREFETCH;
                    end else begin
                        vs_edge_count_vfb <= vs_edge_count_vfb + 1'b1;
                    end
                end

                VFB_PREFETCH: begin
                    vfb_state <= VFB_LOAD_FIRST;
                end

                VFB_LOAD_FIRST: begin
                    vfb_pixel_reg <= mem_dout;
                    stream_pixel_index_vfb <= 11'd0;
                    vfb_state <= VFB_STREAM;
                end

                VFB_STREAM: begin
                    if (stream_pixel_index_vfb == LINE_LAST_INDEX) begin
                        acknowledge_toggle_vfb[active_bank_vfb] <=
                            active_publish_toggle_vfb;
                        expected_sequence_vfb <= ~expected_sequence_vfb;
                        stream_pixel_index_vfb <= 11'd0;
                        vfb_state <= VFB_GAP;
                    end else begin
                        vfb_pixel_reg <= mem_dout;
                        stream_pixel_index_vfb <=
                            stream_pixel_index_vfb + 1'b1;
                    end
                end

                VFB_GAP: begin
                    vfb_pixel_reg <= 16'h0000;
                    vfb_state <= VFB_IDLE;
                end

                default: begin
                    vfb_state <= VFB_IDLE;
                    stream_pixel_index_vfb <= 11'd0;
                    vs_edge_count_vfb <= {VS_COUNT_WIDTH{1'b0}};
                    vfb_pixel_reg <= 16'h0000;
                end
            endcase
        end
    end

    EITS_CAMERA_LINE_SDP u_line_mem (
        .dout  (mem_dout),
        .clka  (cam_clk),
        .cea   (mem_wr_en),
        .clkb  (vfb_clk),
        .ceb   (mem_rd_en),
        .oce   (1'b1),
        .reset (mem_rd_reset),
        .ada   (mem_wr_addr),
        .din   (mem_wr_data),
        .adb   (mem_rd_addr)
    );

endmodule

`default_nettype wire
