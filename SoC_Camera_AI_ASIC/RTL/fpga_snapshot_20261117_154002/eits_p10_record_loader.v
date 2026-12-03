// P10 CR-P0-05 record loader.
//
// Reads the frozen 84-node record bundle from RECORD_BASE (default
// 0x1028_0000), validates the 512-byte header (magic/version/count/section
// table/stride table/CRC-32), reads the six per-node sections, validates the
// 1280-byte static payload CRC-32 and the META record, then presents one
// 3312-bit command, one 2549-bit proof, one 2587-bit release, one 335-bit
// output descriptor and one 840-bit spike frame config to the sequencer.
//
// The loader NEVER drives the dynamic source/weight/output/source-response
// records; those are wired by the P10 top from the canonical stores/hub.
//
// Bundle layout (frozen in INTEGRATION_ADDENDUM.md):
//   header 512 B; sections CMD/PROOF/RELEASE/DESC/FRAME/META at
//   0x200/0x8A80/0xF380/0x16700/0x17C00/0x1A600, strides
//   416/320/352/64/128/32 B, total 110720 B.
//
// Error policy: every header/DMA/record/CRC/protocol failure raises sticky
// fault with FAULT_INFO cause 0x09 and a 4-bit diagnostic kind:
//   1 header (magic/version/count/section table/stride/CRC)   2 DMA error beat
//   4 META/record CRC     5 node >= 84     6 DMA timeout
//   7 DMA last framing: `last` must be set exactly on the final beat of every
//     burst (16 header beats, SEC_BEATS_* per section); an early or a missing
//     last is reported on every read as soon as the offending beat has been
//     absorbed, it is not left to the DMA timeout.
// The engine top picks the FAULT_INFO cause from the kind: kinds 2 and 6 (DMA
// error, DMA timeout) are DMA problems = 0x07 (Spec ICD fault table), the other
// kinds are 0x09; whether kind 7 counts as a DMA problem is decided there.
//
// Single clock, synchronous active-low reset.  No vendor primitive is
// instantiated; the buffers are plain registers so the OOC report is
// technology-independent.

`default_nettype none

module eits_p10_record_loader #(
    parameter [15:0] TIMEOUT_CYCLES = 16'hFFFF
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clear,        // clear sticky fault, keep request FIFO
    input  wire          soft_reset,   // full control reset (same effect as rst_n)
    input  wire [31:0]   record_base,  // 0x1028_0000

    // request / credit interface from the sequencer
    input  wire          req_valid,
    output wire          req_ready,
    input  wire [7:0]    req_node,
    input  wire [7:0]    req_layer,
    output wire [2:0]    req_credit,

    // completion / fault
    output wire          done_valid,
    output reg  [7:0]    done_node,
    output reg  [7:0]    done_layer,
    output reg           fault,
    output wire [7:0]    fault_code,
    output reg  [3:0]    error_kind,
    output wire          busy,
    output wire [7:0]    active_node,
    output wire [7:0]    active_layer,

    // record bundle to the sequencer / canonical modules
    output wire          bundle_valid,
    input  wire          bundle_ready,
    output wire [7:0]    bundle_node,
    output wire [7:0]    bundle_layer,
    output wire [7:0]    bundle_model,
    output wire [7:0]    bundle_op,
    output wire [7:0]    bundle_profile,
    output wire [7:0]    bundle_meta_layer,
    output wire [7:0]    bundle_flags,
    output wire [31:0]   bundle_seed,
    output wire [3311:0] bundle_cmd,
    output wire [2548:0] bundle_proof,
    output wire [2586:0] bundle_release,
    output wire [334:0]  bundle_desc,
    output wire [839:0]  bundle_frame,

    // 256-bit DMA read master
    output wire          dma_req_valid,
    input  wire          dma_req_ready,
    output wire [31:0]   dma_req_addr,
    output wire [15:0]   dma_req_beats,
    input  wire          dma_rdata_valid,
    output wire          dma_rdata_ready,
    input  wire [255:0]  dma_rdata,
    input  wire          dma_rdata_last,
    input  wire          dma_rdata_error
);

    // Frozen bundle constants (see INTEGRATION_ADDENDUM.md §12).
    localparam [31:0] BUNDLE_MAGIC   = 32'h5230_3150;
    localparam [15:0] BUNDLE_VERSION = 16'd1;
    localparam [15:0] HEADER_BYTES   = 16'd512;
    localparam [31:0] TOTAL_BYTES    = 32'd110720;
    localparam [31:0] NODE_COUNT     = 32'd84;
    localparam [31:0] SEC_OFF_CMD     = 32'h0000_0200;
    localparam [31:0] SEC_OFF_PROOF   = 32'h0000_8A80;
    localparam [31:0] SEC_OFF_RELEASE = 32'h0000_F380;
    localparam [31:0] SEC_OFF_DESC    = 32'h0001_6700;
    localparam [31:0] SEC_OFF_FRAME   = 32'h0001_7C00;
    localparam [31:0] SEC_OFF_META    = 32'h0001_A600;
    localparam [15:0] SEC_BEATS_CMD     = 16'd13;
    localparam [15:0] SEC_BEATS_PROOF   = 16'd10;
    localparam [15:0] SEC_BEATS_RELEASE = 16'd11;
    localparam [15:0] SEC_BEATS_DESC    = 16'd2;
    localparam [15:0] SEC_BEATS_FRAME   = 16'd4;
    localparam [15:0] SEC_BEATS_META    = 16'd1;
    localparam [31:0] SEC_BYTES_CMD     = 32'd34944;
    localparam [31:0] SEC_BYTES_PROOF   = 32'd26880;
    localparam [31:0] SEC_BYTES_RELEASE = 32'd29568;
    localparam [31:0] SEC_BYTES_DESC    = 32'd5376;
    localparam [31:0] SEC_BYTES_FRAME   = 32'd10752;
    localparam [31:0] SEC_BYTES_META    = 32'd2688;
    localparam [15:0] SEC_STRIDE_CMD     = 16'd416;
    localparam [15:0] SEC_STRIDE_PROOF   = 16'd320;
    localparam [15:0] SEC_STRIDE_RELEASE = 16'd352;
    localparam [15:0] SEC_STRIDE_DESC    = 16'd64;
    localparam [15:0] SEC_STRIDE_FRAME   = 16'd128;
    localparam [15:0] SEC_STRIDE_META    = 16'd32;

    localparam [3:0] S_IDLE     = 4'd0;
    localparam [3:0] S_HDR_REQ  = 4'd1;
    localparam [3:0] S_HDR_RX   = 4'd2;
    localparam [3:0] S_HDR_CHK  = 4'd3;
    localparam [3:0] S_REQ_POP  = 4'd4;
    localparam [3:0] S_SEC_REQ  = 4'd5;
    localparam [3:0] S_SEC_RX   = 4'd6;
    localparam [3:0] S_CRC      = 4'd7;
    localparam [3:0] S_OUT      = 4'd8;
    localparam [3:0] S_DONE     = 4'd9;
    localparam [3:0] S_FAULT    = 4'd10;

    localparam [3:0] E_HEADER = 4'd1;
    localparam [3:0] E_DMA    = 4'd2;
    localparam [3:0] E_CRC    = 4'd4;
    localparam [3:0] E_NODE   = 4'd5;
    localparam [3:0] E_TIMEOUT= 4'd6;
    localparam [3:0] E_PROTO  = 4'd7;

    // CRC-32 (Ethernet reflected, poly 0xEDB88320), one byte per clock.
    // The byte-serial form keeps the CRC cone short enough for 100 MHz; the
    // loader trades latency (32 clocks/beat) for a small, routable path.
    function [31:0] crc32_byte;
        input [31:0] crc_in;
        input [7:0]  b;
        integer j;
        reg [31:0] c;
        begin
            c = crc_in ^ {24'd0, b};
            for (j = 0; j < 8; j = j + 1) begin
                c = (c >> 1) ^ (32'hEDB8_8320 & {32{c[0]}});
            end
            crc32_byte = c;
        end
    endfunction

    reg [3:0]  state_q;
    reg        hdr_loaded_q;
    reg [7:0]  node_q;
    reg [7:0]  layer_q;
    reg [3:0]  beat_q;
    reg [2:0]  sec_q;
    reg [31:0] hdr_crc_q;
    reg [31:0] rec_crc_q;
    reg [15:0] timeout_q;
    reg        crc_busy_q;
    reg [5:0]  byte_cnt_q;
    reg [255:0] beat_hold_q;
    reg [255:0] crc_shift_q;
    reg        beat_last_q;
    reg        beat_error_q;

    // Header fields extracted from the 16 beats; only the fields that are
    // actually checked are stored.  Every header data bit is consumed by the
    // streaming CRC-32, so no storage bit is left unread.
    reg [31:0] hdr_magic_q;
    reg [15:0] hdr_version_q;
    reg [15:0] hdr_header_bytes_q;
    reg [31:0] hdr_total_q;
    reg [31:0] hdr_node_count_q;
    reg [31:0] hdr_crc_field_q;
    reg [31:0] sec_off_q0, sec_off_q1, sec_off_q2, sec_off_q3, sec_off_q4, sec_off_q5;
    reg [31:0] sec_bytes_q0, sec_bytes_q1, sec_bytes_q2, sec_bytes_q3, sec_bytes_q4, sec_bytes_q5;
    reg [15:0] stride_q0, stride_q1, stride_q2, stride_q3, stride_q4, stride_q5;

    // Exact-width record buffers (no padding bits stored).
    reg [3311:0] cmd_buf;
    reg [2548:0] proof_buf;
    reg [2586:0] release_buf;
    reg [334:0]  desc_buf;
    reg [839:0]  frame_buf;
    reg [255:0]  meta_buf;

    reg        bundle_valid_q;

    // request FIFO, depth 4
    (* syn_ramstyle = "registers" *) reg [7:0] fifo_node_q [0:3];
    (* syn_ramstyle = "registers" *) reg [7:0] fifo_layer_q [0:3];
    reg [1:0] fifo_wr_q;
    reg [1:0] fifo_rd_q;
    reg [2:0] fifo_count_q;

    integer i;

    // ------------------------------------------------------------------
    // combinational helpers
    // ------------------------------------------------------------------
    wire [31:0] node_ext = {24'd0, node_q};

    reg [31:0] sec_off;
    reg [15:0] sec_beats;
    always @* begin
        case (sec_q)
            3'd0: begin sec_off = SEC_OFF_CMD;     sec_beats = SEC_BEATS_CMD;     end
            3'd1: begin sec_off = SEC_OFF_PROOF;   sec_beats = SEC_BEATS_PROOF;   end
            3'd2: begin sec_off = SEC_OFF_RELEASE; sec_beats = SEC_BEATS_RELEASE; end
            3'd3: begin sec_off = SEC_OFF_DESC;    sec_beats = SEC_BEATS_DESC;    end
            3'd4: begin sec_off = SEC_OFF_FRAME;   sec_beats = SEC_BEATS_FRAME;   end
            default: begin sec_off = SEC_OFF_META; sec_beats = SEC_BEATS_META;    end
        endcase
    end

    reg [31:0] node_stride_bytes;
    always @* begin
        case (sec_q)
            3'd0: node_stride_bytes = (node_ext << 8) + (node_ext << 7) + (node_ext << 5);
            3'd1: node_stride_bytes = (node_ext << 8) + (node_ext << 6);
            3'd2: node_stride_bytes = (node_ext << 8) + (node_ext << 6) + (node_ext << 5);
            3'd3: node_stride_bytes = (node_ext << 6);
            3'd4: node_stride_bytes = (node_ext << 7);
            default: node_stride_bytes = (node_ext << 5);
        endcase
    end

    assign req_ready    = !fault && (fifo_count_q < 3'd4);
    assign req_credit   = 3'd4 - fifo_count_q;
    assign fault_code   = 8'h09;
    assign busy         = (state_q != S_IDLE) || (fifo_count_q != 3'd0);
    assign active_node  = node_q;
    assign active_layer = layer_q;

    assign dma_req_valid = (state_q == S_HDR_REQ) || (state_q == S_SEC_REQ);
    assign dma_req_addr  = (state_q == S_HDR_REQ)
        ? record_base
        : (record_base + sec_off + node_stride_bytes);
    assign dma_req_beats = (state_q == S_HDR_REQ) ? 16'd16 : sec_beats;
    assign dma_rdata_ready = ((state_q == S_HDR_RX) || (state_q == S_SEC_RX)) && !crc_busy_q;

    assign bundle_valid = bundle_valid_q;
    assign bundle_node       = meta_buf[39:32];
    assign bundle_layer      = layer_q;
    assign bundle_model      = meta_buf[47:40];
    assign bundle_op         = meta_buf[63:56];
    assign bundle_profile    = meta_buf[71:64];
    assign bundle_meta_layer = meta_buf[55:48];
    assign bundle_flags      = meta_buf[79:72];
    assign bundle_seed  = meta_buf[127:96];
    assign bundle_cmd   = cmd_buf;
    assign bundle_proof = proof_buf;
    assign bundle_release = release_buf;
    assign bundle_desc  = desc_buf;
    assign bundle_frame = frame_buf;

    // Header field checks against the frozen bundle constants.
    wire header_ok =
        (hdr_magic_q == BUNDLE_MAGIC) &&
        (hdr_version_q == BUNDLE_VERSION) &&
        (hdr_header_bytes_q == HEADER_BYTES) &&
        (hdr_total_q == TOTAL_BYTES) &&
        (hdr_node_count_q == NODE_COUNT) &&
        (sec_off_q0 == SEC_OFF_CMD)     && (sec_bytes_q0 == SEC_BYTES_CMD) &&
        (sec_off_q1 == SEC_OFF_PROOF)   && (sec_bytes_q1 == SEC_BYTES_PROOF) &&
        (sec_off_q2 == SEC_OFF_RELEASE) && (sec_bytes_q2 == SEC_BYTES_RELEASE) &&
        (sec_off_q3 == SEC_OFF_DESC)    && (sec_bytes_q3 == SEC_BYTES_DESC) &&
        (sec_off_q4 == SEC_OFF_FRAME)   && (sec_bytes_q4 == SEC_BYTES_FRAME) &&
        (sec_off_q5 == SEC_OFF_META)    && (sec_bytes_q5 == SEC_BYTES_META) &&
        (stride_q0 == SEC_STRIDE_CMD)     && (stride_q1 == SEC_STRIDE_PROOF) &&
        (stride_q2 == SEC_STRIDE_RELEASE) && (stride_q3 == SEC_STRIDE_DESC) &&
        (stride_q4 == SEC_STRIDE_FRAME)   && (stride_q5 == SEC_STRIDE_META) &&
        (hdr_crc_field_q == ~hdr_crc_q);

    wire meta_reserved_ok = (meta_buf[255:192] == 64'd0) &&
                            (meta_buf[95:80] == 16'd0);
    wire meta_ok = (meta_buf[31:0] == 32'h4154_454D) &&
                   (meta_buf[39:32] == node_q) &&
                   (meta_buf[191:160] == 32'd5) &&
                   (meta_buf[159:128] == ~rec_crc_q) &&
                   meta_reserved_ok;

    wire timeout_hit = (timeout_q >= TIMEOUT_CYCLES);

    // ------------------------------------------------------------------
    // sequential control
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n || soft_reset) begin
            state_q        <= S_IDLE;
            hdr_loaded_q   <= 1'b0;
            node_q         <= 8'd0;
            layer_q        <= 8'd0;
            beat_q         <= 4'd0;
            sec_q          <= 3'd0;
            hdr_crc_q      <= 32'hFFFF_FFFF;
            rec_crc_q      <= 32'hFFFF_FFFF;
            timeout_q      <= 16'd0;
            crc_busy_q     <= 1'b0;
            byte_cnt_q     <= 6'd0;
            beat_hold_q    <= 256'd0;
            crc_shift_q    <= 256'd0;
            beat_last_q    <= 1'b0;
            beat_error_q   <= 1'b0;
            hdr_magic_q    <= 32'd0;
            hdr_version_q  <= 16'd0;
            hdr_header_bytes_q <= 16'd0;
            hdr_total_q    <= 32'd0;
            hdr_node_count_q <= 32'd0;
            hdr_crc_field_q <= 32'd0;
            sec_off_q0 <= 32'd0; sec_off_q1 <= 32'd0;
            sec_off_q2 <= 32'd0; sec_off_q3 <= 32'd0;
            sec_off_q4 <= 32'd0; sec_off_q5 <= 32'd0;
            sec_bytes_q0 <= 32'd0; sec_bytes_q1 <= 32'd0;
            sec_bytes_q2 <= 32'd0; sec_bytes_q3 <= 32'd0;
            sec_bytes_q4 <= 32'd0; sec_bytes_q5 <= 32'd0;
            stride_q0 <= 16'd0; stride_q1 <= 16'd0; stride_q2 <= 16'd0;
            stride_q3 <= 16'd0; stride_q4 <= 16'd0; stride_q5 <= 16'd0;
            cmd_buf        <= 3312'd0;
            proof_buf      <= 2549'd0;
            release_buf    <= 2587'd0;
            desc_buf       <= 335'd0;
            frame_buf      <= 840'd0;
            meta_buf       <= 256'd0;
            bundle_valid_q <= 1'b0;
            done_node      <= 8'd0;
            done_layer     <= 8'd0;
            fault          <= 1'b0;
            error_kind     <= 4'd0;
            fifo_wr_q      <= 2'd0;
            fifo_rd_q      <= 2'd0;
            fifo_count_q   <= 3'd0;
            for (i = 0; i < 4; i = i + 1) begin
                fifo_node_q[i]  <= 8'd0;
                fifo_layer_q[i] <= 8'd0;
            end
        end else begin
            if (clear && fault) begin
                fault      <= 1'b0;
                error_kind <= 4'd0;
                state_q    <= S_IDLE;
                timeout_q  <= 16'd0;
                crc_busy_q <= 1'b0;
            end else begin
                // Request FIFO write.  A bad node is rejected without
                // entering the FIFO.
                if (req_valid && req_ready && (req_node < 8'd84)) begin
                    fifo_node_q[fifo_wr_q]  <= req_node;
                    fifo_layer_q[fifo_wr_q] <= req_layer;
                    fifo_wr_q  <= fifo_wr_q + 2'd1;
                end
                if (req_valid && req_ready && (req_node >= 8'd84)) begin
                    fault      <= 1'b1;
                    error_kind <= E_NODE;
                    state_q    <= S_FAULT;
                end

                case (state_q)
                    S_IDLE: begin
                        timeout_q <= 16'd0;
                        if (!fault && (fifo_count_q != 3'd0)) begin
                            if (!hdr_loaded_q) state_q <= S_HDR_REQ;
                            else               state_q <= S_REQ_POP;
                        end
                    end

                    S_HDR_REQ: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (dma_req_ready) begin
                            beat_q    <= 4'd0;
                            hdr_crc_q <= 32'hFFFF_FFFF;
                            timeout_q <= 16'd0;
                            state_q   <= S_HDR_RX;
                        end else begin
                            timeout_q <= timeout_q + 16'd1;
                        end
                    end

                    S_HDR_RX: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (!crc_busy_q) begin
                            if (dma_rdata_valid) begin
                                timeout_q    <= 16'd0;
                                beat_hold_q  <= dma_rdata;
                                crc_shift_q  <= dma_rdata;
                                beat_last_q  <= dma_rdata_last;
                                beat_error_q <= dma_rdata_error;
                                crc_busy_q   <= 1'b1;
                                byte_cnt_q   <= 6'd0;
                            end else begin
                                timeout_q <= timeout_q + 16'd1;
                            end
                        end else begin
                            timeout_q <= 16'd0;
                            if (byte_cnt_q == ((beat_q == 4'd15) ? 6'd23 : 6'd31)) begin
                                hdr_crc_q <= crc32_byte(hdr_crc_q, crc_shift_q[7:0]);
                                crc_busy_q <= 1'b0;
                                case (beat_q)
                                    4'd0: begin
                                        hdr_magic_q        <= beat_hold_q[31:0];
                                        hdr_version_q      <= beat_hold_q[47:32];
                                        hdr_header_bytes_q <= beat_hold_q[63:48];
                                        hdr_total_q        <= beat_hold_q[95:64];
                                        hdr_node_count_q   <= beat_hold_q[127:96];
                                    end
                                    4'd2: begin
                                        sec_off_q0   <= beat_hold_q[191:160];
                                        sec_bytes_q0 <= beat_hold_q[223:192];
                                    end
                                    4'd3: sec_off_q1   <= beat_hold_q[255:224];
                                    4'd4: sec_bytes_q1 <= beat_hold_q[31:0];
                                    4'd5: begin
                                        sec_off_q2   <= beat_hold_q[63:32];
                                        sec_bytes_q2 <= beat_hold_q[95:64];
                                    end
                                    4'd6: begin
                                        sec_off_q3   <= beat_hold_q[127:96];
                                        sec_bytes_q3 <= beat_hold_q[159:128];
                                    end
                                    4'd7: begin
                                        sec_off_q4   <= beat_hold_q[191:160];
                                        sec_bytes_q4 <= beat_hold_q[223:192];
                                    end
                                    4'd8: sec_off_q5   <= beat_hold_q[255:224];
                                    4'd9: sec_bytes_q5 <= beat_hold_q[31:0];
                                    4'd10: begin
                                        stride_q0 <= beat_hold_q[47:32];
                                        stride_q1 <= beat_hold_q[63:48];
                                        stride_q2 <= beat_hold_q[79:64];
                                        stride_q3 <= beat_hold_q[95:80];
                                        stride_q4 <= beat_hold_q[111:96];
                                        stride_q5 <= beat_hold_q[127:112];
                                    end
                                    4'd15: hdr_crc_field_q <= beat_hold_q[223:192];
                                    default: begin end
                                endcase
                                if (beat_error_q) begin
                                    fault <= 1'b1; error_kind <= E_DMA; state_q <= S_FAULT;
                                end else if (beat_last_q) begin
                                    if (beat_q != 4'd15) begin
                                        fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                    end else begin
                                        state_q <= S_HDR_CHK;
                                    end
                                end else if (beat_q == 4'd15) begin
                                    // missing last on the 16th header beat: protocol error now, the beat
                                    // counter must not wrap into a second header
                                    fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                end else begin
                                    beat_q <= beat_q + 4'd1;
                                end
                            end else begin
                                hdr_crc_q   <= crc32_byte(hdr_crc_q, crc_shift_q[7:0]);
                                crc_shift_q <= {8'd0, crc_shift_q[255:8]};
                                byte_cnt_q  <= byte_cnt_q + 6'd1;
                            end
                        end
                    end

                    S_HDR_CHK: begin
                        if (header_ok) begin
                            hdr_loaded_q <= 1'b1;
                            state_q      <= S_REQ_POP;
                        end else begin
                            fault      <= 1'b1;
                            error_kind <= E_HEADER;
                            state_q    <= S_FAULT;
                        end
                    end

                    S_REQ_POP: begin
                        if (fifo_count_q == 3'd0) begin
                            state_q <= S_IDLE;
                        end else begin
                            node_q       <= fifo_node_q[fifo_rd_q];
                            layer_q      <= fifo_layer_q[fifo_rd_q];
                            fifo_rd_q    <= fifo_rd_q + 2'd1;
                            sec_q        <= 3'd0;
                            beat_q       <= 4'd0;
                            rec_crc_q    <= 32'hFFFF_FFFF;
                            timeout_q    <= 16'd0;
                            state_q      <= S_SEC_REQ;
                        end
                    end

                    S_SEC_REQ: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (dma_req_ready) begin
                            beat_q    <= 4'd0;
                            timeout_q <= 16'd0;
                            state_q   <= S_SEC_RX;
                        end else begin
                            timeout_q <= timeout_q + 16'd1;
                        end
                    end

                    S_SEC_RX: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (sec_q == 3'd5) begin
                            // META is one full 256-bit beat; no payload CRC.
                            if (dma_rdata_valid) begin
                                timeout_q <= 16'd0;
                                meta_buf  <= dma_rdata;
                                if (dma_rdata_error) begin
                                    fault <= 1'b1; error_kind <= E_DMA; state_q <= S_FAULT;
                                end else if (!dma_rdata_last) begin
                                    fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                end else begin
                                    state_q <= S_CRC;
                                end
                            end else begin
                                timeout_q <= timeout_q + 16'd1;
                            end
                        end else if (!crc_busy_q) begin
                            if (dma_rdata_valid) begin
                                timeout_q    <= 16'd0;
                                beat_hold_q  <= dma_rdata;
                                crc_shift_q  <= dma_rdata;
                                beat_last_q  <= dma_rdata_last;
                                beat_error_q <= dma_rdata_error;
                                crc_busy_q   <= 1'b1;
                                byte_cnt_q   <= 6'd0;
                            end else begin
                                timeout_q <= timeout_q + 16'd1;
                            end
                        end else begin
                            timeout_q <= 16'd0;
                            if (byte_cnt_q == 6'd31) begin
                                rec_crc_q <= crc32_byte(rec_crc_q, crc_shift_q[7:0]);
                                crc_busy_q <= 1'b0;
                                case (sec_q)
                                    3'd0: begin
                                        if (beat_q < 4'd12)
                                            cmd_buf[beat_q*256 +: 256] <= beat_hold_q;
                                        else
                                            cmd_buf[3311:3072] <= beat_hold_q[239:0];
                                    end
                                    3'd1: begin
                                        if (beat_q < 4'd9)
                                            proof_buf[beat_q*256 +: 256] <= beat_hold_q;
                                        else
                                            proof_buf[2548:2304] <= beat_hold_q[244:0];
                                    end
                                    3'd2: begin
                                        if (beat_q < 4'd10)
                                            release_buf[beat_q*256 +: 256] <= beat_hold_q;
                                        else
                                            release_buf[2586:2560] <= beat_hold_q[26:0];
                                    end
                                    3'd3: begin
                                        if (beat_q == 4'd0)
                                            desc_buf[255:0] <= beat_hold_q;
                                        else
                                            desc_buf[334:256] <= beat_hold_q[78:0];
                                    end
                                    default: begin
                                        if (beat_q < 4'd3)
                                            frame_buf[beat_q*256 +: 256] <= beat_hold_q;
                                        else
                                            frame_buf[839:768] <= beat_hold_q[71:0];
                                    end
                                endcase
                                if (beat_error_q) begin
                                    fault <= 1'b1; error_kind <= E_DMA; state_q <= S_FAULT;
                                end else if ({12'd0, beat_q} + 16'd1 == sec_beats) begin
                                    if (!beat_last_q) begin
                                        fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                    end else begin
                                        sec_q  <= sec_q + 3'd1;
                                        beat_q <= 4'd0;
                                        state_q <= S_SEC_REQ;
                                    end
                                end else if (beat_last_q) begin
                                    // early last: the burst has more beats; same protocol error as in
                                    // the header path and as a missing last on the final beat
                                    fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                end else begin
                                    beat_q <= beat_q + 4'd1;
                                end
                            end else begin
                                rec_crc_q   <= crc32_byte(rec_crc_q, crc_shift_q[7:0]);
                                crc_shift_q <= {8'd0, crc_shift_q[255:8]};
                                byte_cnt_q  <= byte_cnt_q + 6'd1;
                            end
                        end
                    end

                    S_CRC: begin
                        if (meta_ok) begin
                            bundle_valid_q <= 1'b1;
                            state_q        <= S_OUT;
                        end else begin
                            fault      <= 1'b1;
                            error_kind <= E_CRC;
                            state_q    <= S_FAULT;
                        end
                    end

                    S_OUT: begin
                        if (bundle_ready) begin
                            bundle_valid_q <= 1'b0;
                            done_node      <= node_q;
                            done_layer     <= layer_q;
                            state_q        <= S_DONE;
                        end
                    end

                    S_DONE: begin
                        state_q <= (fifo_count_q != 3'd0) ? S_REQ_POP : S_IDLE;
                    end

                    S_FAULT: begin
                        bundle_valid_q <= 1'b0;
                    end

                    default: begin
                        fault   <= 1'b1;
                        error_kind <= E_PROTO;
                        state_q <= S_FAULT;
                    end
                endcase

                // One coordinated counter update for simultaneous push/pop.
                if (req_valid && req_ready && (req_node < 8'd84) &&
                    ((state_q != S_REQ_POP) || (fifo_count_q == 3'd0)))
                    fifo_count_q <= fifo_count_q + 3'd1;
                else if (!(req_valid && req_ready && (req_node < 8'd84)) &&
                         (state_q == S_REQ_POP) && (fifo_count_q != 3'd0))
                    fifo_count_q <= fifo_count_q - 3'd1;
            end
        end
    end

    assign done_valid = (state_q == S_DONE);

endmodule

`default_nettype wire
