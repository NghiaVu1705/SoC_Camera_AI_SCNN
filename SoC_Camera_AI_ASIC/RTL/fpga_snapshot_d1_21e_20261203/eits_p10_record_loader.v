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
    parameter [15:0] TIMEOUT_CYCLES = 16'hFFFF,
    parameter SINGLE_BEAT = 1'b0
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

    // Advance one little-endian word, LSB first. Row masks are the 32nd
    // power of the reflected Ethernet CRC state transition (poly EDB88320).
    function [31:0] crc32_word;
        input [31:0] state_in, word_in;
        reg [31:0] mixed;
        begin
            mixed = state_in ^ word_in;
            crc32_word[0] = ^(mixed & 32'h04d101df);
            crc32_word[1] = ^(mixed & 32'h09a203be);
            crc32_word[2] = ^(mixed & 32'h1344077d);
            crc32_word[3] = ^(mixed & 32'h26880efa);
            crc32_word[4] = ^(mixed & 32'h4d101df4);
            crc32_word[5] = ^(mixed & 32'h9a203be9);
            crc32_word[6] = ^(mixed & 32'h3091760d);
            crc32_word[7] = ^(mixed & 32'h6122ec1a);
            crc32_word[8] = ^(mixed & 32'hc245d835);
            crc32_word[9] = ^(mixed & 32'h805ab1b5);
            crc32_word[10] = ^(mixed & 32'h046462b5);
            crc32_word[11] = ^(mixed & 32'h08c8c56a);
            crc32_word[12] = ^(mixed & 32'h11918ad4);
            crc32_word[13] = ^(mixed & 32'h232315a9);
            crc32_word[14] = ^(mixed & 32'h46462b53);
            crc32_word[15] = ^(mixed & 32'h8c8c56a6);
            crc32_word[16] = ^(mixed & 32'h1dc9ac92);
            crc32_word[17] = ^(mixed & 32'h3b935924);
            crc32_word[18] = ^(mixed & 32'h7726b249);
            crc32_word[19] = ^(mixed & 32'hee4d6493);
            crc32_word[20] = ^(mixed & 32'hd84bc8f9);
            crc32_word[21] = ^(mixed & 32'hb446902d);
            crc32_word[22] = ^(mixed & 32'h6c5c2184);
            crc32_word[23] = ^(mixed & 32'hd8b84309);
            crc32_word[24] = ^(mixed & 32'hb5a187cc);
            crc32_word[25] = ^(mixed & 32'h6f920e46);
            crc32_word[26] = ^(mixed & 32'hdf241c8c);
            crc32_word[27] = ^(mixed & 32'hba9938c7);
            crc32_word[28] = ^(mixed & 32'h71e37051);
            crc32_word[29] = ^(mixed & 32'he3c6e0a3);
            crc32_word[30] = ^(mixed & 32'hc35cc098);
            crc32_word[31] = ^(mixed & 32'h826880ef);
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
    (* syn_preserve = 1 *) reg crc_busy_hi_q;
    reg [5:0]  byte_cnt_q;
    reg [255:0] crc_shift_q;
    reg        beat_last_q;
    reg        beat_error_q;
    wire [31:0] crc_word_sel_w = crc_shift_q[{byte_cnt_q[4:2], 5'b00000} +: 32];
    wire [255:0] beat_rot_w = crc_shift_q;

    // Header fields are verified inline against the frozen bundle constants
    // as each header beat finishes CRC, retaining only hdr_fields_ok_q + hdr_crc_field_q.
    reg        hdr_fields_ok_q;
    reg [31:0] hdr_crc_field_q;

    // Exact-width record buffers (no padding bits stored).
    reg [3311:0] cmd_buf;
    reg [2548:0] proof_buf;
    reg [2586:0] release_buf;
    reg [334:0]  desc_buf;
    reg [839:0]  frame_buf;
    // Only active META outputs ([79:32], [127:96]) and CRC field ([159:128]) are stored;
    // fixed magic/section-count/reserved checks are evaluated inline into meta_const_ok_q (-143 FF).
    reg [47:0]   meta_hdr_q;
    reg [31:0]   meta_seed_q;
    reg [31:0]   meta_crc_q;
    reg          meta_const_ok_q;

    reg        bundle_valid_q;

    // request FIFO, depth 4
    (* syn_ramstyle = "registers" *) reg [7:0] fifo_node_q [0:3];
    (* syn_ramstyle = "registers" *) reg [7:0] fifo_layer_q [0:3];
    reg [1:0] fifo_wr_q;
    reg [1:0] fifo_rd_q;
    reg [2:0] fifo_count_q;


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
    // With a shared return slice the CRC starts one request only when ready
    // for the entire response. The section index still addresses the full bundle.
    wire [31:0] section_addr = (state_q == S_HDR_REQ)
        ? record_base
        : (record_base + sec_off + node_stride_bytes);
    assign dma_req_addr = section_addr + (SINGLE_BEAT ? {23'd0, beat_q, 5'b0} : 32'd0);
    assign dma_req_beats = SINGLE_BEAT ? 16'd1 : (state_q == S_HDR_REQ) ? 16'd16 : sec_beats;
    assign dma_rdata_ready = ((state_q == S_HDR_RX) || (state_q == S_SEC_RX)) && !crc_busy_q;

    assign bundle_valid = bundle_valid_q;
    assign bundle_node       = meta_hdr_q[7:0];
    assign bundle_layer      = layer_q;
    assign bundle_model      = meta_hdr_q[15:8];
    assign bundle_op         = meta_hdr_q[31:24];
    assign bundle_profile    = meta_hdr_q[39:32];
    assign bundle_meta_layer = meta_hdr_q[23:16];
    assign bundle_flags      = meta_hdr_q[47:40];
    assign bundle_seed       = meta_seed_q;
    assign bundle_cmd   = cmd_buf;
    assign bundle_proof = proof_buf;
    assign bundle_release = release_buf;
    assign bundle_desc  = desc_buf;
    assign bundle_frame = frame_buf;

    // Header field checks against the frozen bundle constants.
    wire header_ok = hdr_fields_ok_q && (hdr_crc_field_q == ~hdr_crc_q);

    wire meta_ok = meta_const_ok_q &&
                   (meta_hdr_q[7:0] == node_q) &&
                   (meta_crc_q == ~rec_crc_q);

    wire timeout_hit = (timeout_q >= TIMEOUT_CYCLES);

    // ------------------------------------------------------------------
    // sequential control
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        // FIFO count and the completed header gate these payloads.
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
            crc_busy_hi_q  <= 1'b0;
            byte_cnt_q     <= 6'd0;
            beat_last_q     <= 1'b0;
            beat_error_q    <= 1'b0;
            hdr_fields_ok_q <= 1'b0;

            bundle_valid_q <= 1'b0;
            done_node      <= 8'd0;
            done_layer     <= 8'd0;
            fault          <= 1'b0;
            error_kind     <= 4'd0;
            fifo_wr_q      <= 2'd0;
            fifo_rd_q      <= 2'd0;
            fifo_count_q   <= 3'd0;
        end else begin
            if (clear && fault) begin
                fault      <= 1'b0;
                error_kind <= 4'd0;
                state_q    <= S_IDLE;
                timeout_q  <= 16'd0;
                crc_busy_q <= 1'b0;
                crc_busy_hi_q <= 1'b0;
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
                            if (!hdr_loaded_q) begin
                                beat_q <= 4'd0;
                                state_q <= S_HDR_REQ;
                            end
                            else               state_q <= S_REQ_POP;
                        end
                    end

                    S_HDR_REQ: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (dma_req_ready) begin
                            if (beat_q == 4'd0) begin
                                hdr_crc_q       <= 32'hFFFF_FFFF;
                                hdr_fields_ok_q <= 1'b1;
                            end
                            timeout_q       <= 16'd0;
                            state_q         <= S_HDR_RX;
                        end else begin
                            timeout_q <= timeout_q + 16'd1;
                        end
                    end

                    S_HDR_RX: begin
                        if (timeout_hit) begin
                            fault <= 1'b1; error_kind <= E_TIMEOUT; state_q <= S_FAULT;
                        end else if (!crc_busy_q) begin
                            if (dma_rdata_valid) begin
                                timeout_q          <= 16'd0;
                                if (beat_q == 4'd15) hdr_crc_field_q <= dma_rdata[223:192];
                                crc_shift_q[127:0] <= dma_rdata[127:0];
                                beat_last_q        <= dma_rdata_last;
                                beat_error_q       <= dma_rdata_error;
                                crc_busy_q         <= 1'b1;
                                byte_cnt_q         <= 6'd0;
                            end else begin
                                timeout_q <= timeout_q + 16'd1;
                            end
                            if (dma_rdata_valid && !crc_busy_hi_q) begin
                                crc_shift_q[255:128] <= dma_rdata[255:128];
                                crc_busy_hi_q        <= 1'b1;
                            end
                        end else begin
                            timeout_q <= 16'd0;
                            if (byte_cnt_q == ((beat_q == 4'd15) ? 6'd20 : 6'd28)) begin
                                hdr_crc_q     <= crc32_word(hdr_crc_q, crc_word_sel_w);
                                crc_busy_q    <= 1'b0;
                                crc_busy_hi_q <= 1'b0;
                                case (beat_q)
                                    4'd0: begin
                                        if ((beat_rot_w[31:0]  != BUNDLE_MAGIC) ||
                                            (beat_rot_w[47:32] != BUNDLE_VERSION) ||
                                            (beat_rot_w[63:48] != HEADER_BYTES) ||
                                            (beat_rot_w[95:64] != TOTAL_BYTES) ||
                                            (beat_rot_w[127:96] != NODE_COUNT))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd2: begin
                                        if ((beat_rot_w[191:160] != SEC_OFF_CMD) ||
                                            (beat_rot_w[223:192] != SEC_BYTES_CMD))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd3: begin
                                        if (beat_rot_w[255:224] != SEC_OFF_PROOF)
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd4: begin
                                        if (beat_rot_w[31:0] != SEC_BYTES_PROOF)
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd5: begin
                                        if ((beat_rot_w[63:32] != SEC_OFF_RELEASE) ||
                                            (beat_rot_w[95:64] != SEC_BYTES_RELEASE))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd6: begin
                                        if ((beat_rot_w[127:96]  != SEC_OFF_DESC) ||
                                            (beat_rot_w[159:128] != SEC_BYTES_DESC))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd7: begin
                                        if ((beat_rot_w[191:160] != SEC_OFF_FRAME) ||
                                            (beat_rot_w[223:192] != SEC_BYTES_FRAME))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd8: begin
                                        if (beat_rot_w[255:224] != SEC_OFF_META)
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd9: begin
                                        if (beat_rot_w[31:0] != SEC_BYTES_META)
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    4'd10: begin
                                        if ((beat_rot_w[47:32]  != SEC_STRIDE_CMD) ||
                                            (beat_rot_w[63:48]  != SEC_STRIDE_PROOF) ||
                                            (beat_rot_w[79:64]  != SEC_STRIDE_RELEASE) ||
                                            (beat_rot_w[95:80]  != SEC_STRIDE_DESC) ||
                                            (beat_rot_w[111:96] != SEC_STRIDE_FRAME) ||
                                            (beat_rot_w[127:112] != SEC_STRIDE_META))
                                            hdr_fields_ok_q <= 1'b0;
                                    end
                                    default: begin end
                                endcase
                                if (beat_error_q) begin
                                    fault <= 1'b1; error_kind <= E_DMA; state_q <= S_FAULT;
                                end else if (beat_last_q != (SINGLE_BEAT || beat_q == 4'd15)) begin
                                    fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                end else if (beat_q == 4'd15) begin
                                    state_q <= S_HDR_CHK;
                                end else begin
                                    beat_q <= beat_q + 4'd1;
                                    if (SINGLE_BEAT) state_q <= S_HDR_REQ;
                                end
                            end else begin
                                hdr_crc_q   <= crc32_word(hdr_crc_q, crc_word_sel_w);
                                byte_cnt_q  <= byte_cnt_q + 6'd4;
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
                                timeout_q       <= 16'd0;
                                meta_hdr_q      <= dma_rdata[79:32];
                                meta_seed_q     <= dma_rdata[127:96];
                                meta_crc_q      <= dma_rdata[159:128];
                                meta_const_ok_q <= (dma_rdata[31:0]    == 32'h4154_454D) &&
                                                   (dma_rdata[95:80]   == 16'd0) &&
                                                   (dma_rdata[191:160] == 32'd5) &&
                                                   (dma_rdata[255:192] == 64'd0);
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
                                timeout_q          <= 16'd0;
                                crc_shift_q[127:0] <= dma_rdata[127:0];
                                beat_last_q        <= dma_rdata_last;
                                beat_error_q       <= dma_rdata_error;
                                crc_busy_q         <= 1'b1;
                                byte_cnt_q         <= 6'd0;
                            end else begin
                                timeout_q <= timeout_q + 16'd1;
                            end
                            if (dma_rdata_valid && (sec_q != 3'd5) && !crc_busy_hi_q) begin
                                crc_shift_q[255:128] <= dma_rdata[255:128];
                                crc_busy_hi_q        <= 1'b1;
                            end
                        end else begin
                            timeout_q <= 16'd0;
                            if (byte_cnt_q == 6'd28) begin
                                rec_crc_q     <= crc32_word(rec_crc_q, crc_word_sel_w);
                                crc_busy_q    <= 1'b0;
                                crc_busy_hi_q <= 1'b0;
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
                                end else if (beat_last_q != SINGLE_BEAT) begin
                                    fault <= 1'b1; error_kind <= E_PROTO; state_q <= S_FAULT;
                                end else begin
                                    beat_q <= beat_q + 4'd1;
                                    if (SINGLE_BEAT) state_q <= S_SEC_REQ;
                                end
                            end else begin
                                rec_crc_q   <= crc32_word(rec_crc_q, crc_word_sel_w);
                                byte_cnt_q  <= byte_cnt_q + 6'd4;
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

    // Split 256-bit section beat capture into 4 x 64-bit enables (<=64 FFs per CE, off LW & short net).
    (* syn_keep = 1 *) wire sec_cap_0 = rst_n && !soft_reset && !(clear && fault)
                                    && (state_q == S_SEC_RX) && !timeout_hit
                                    && (sec_q != 3'd5) && crc_busy_q && (byte_cnt_q == 6'd28);
    (* syn_keep = 1 *) wire sec_cap_1 = rst_n && !soft_reset && !(clear && fault)
                                    && (state_q == S_SEC_RX) && !timeout_hit
                                    && (sec_q != 3'd5) && crc_busy_q && (byte_cnt_q == 6'd28);
    (* syn_keep = 1 *) wire sec_cap_2 = rst_n && !soft_reset && !(clear && fault)
                                    && (state_q == S_SEC_RX) && !timeout_hit
                                    && (sec_q != 3'd5) && crc_busy_hi_q && (byte_cnt_q == 6'd28);
    (* syn_keep = 1 *) wire sec_cap_3 = rst_n && !soft_reset && !(clear && fault)
                                    && (state_q == S_SEC_RX) && !timeout_hit
                                    && (sec_q != 3'd5) && crc_busy_hi_q && (byte_cnt_q == 6'd28);
    always @(posedge clk) begin
        if (sec_cap_0) begin
            case (sec_q)
                3'd0: cmd_buf[beat_q*256 +: 64] <= beat_rot_w[63:0];
                3'd1: proof_buf[beat_q*256 +: 64] <= beat_rot_w[63:0];
                3'd2: begin
                    if (beat_q < 4'd10) release_buf[beat_q*256 +: 64] <= beat_rot_w[63:0];
                    else                release_buf[2586:2560] <= beat_rot_w[26:0];
                end
                3'd3: begin
                    if (beat_q == 4'd0) desc_buf[63:0]    <= beat_rot_w[63:0];
                    else                desc_buf[319:256] <= beat_rot_w[63:0];
                end
                default: begin
                    if (beat_q < 4'd3) frame_buf[beat_q*256 +: 64] <= beat_rot_w[63:0];
                    else               frame_buf[831:768] <= beat_rot_w[63:0];
                end
            endcase
        end
        if (sec_cap_1) begin
            case (sec_q)
                3'd0: cmd_buf[beat_q*256 + 64 +: 64] <= beat_rot_w[127:64];
                3'd1: proof_buf[beat_q*256 + 64 +: 64] <= beat_rot_w[127:64];
                3'd2: begin
                    if (beat_q < 4'd10) release_buf[beat_q*256 + 64 +: 64] <= beat_rot_w[127:64];
                end
                3'd3: begin
                    if (beat_q == 4'd0) desc_buf[127:64]  <= beat_rot_w[127:64];
                    else                desc_buf[334:320] <= beat_rot_w[78:64];
                end
                default: begin
                    if (beat_q < 4'd3) frame_buf[beat_q*256 + 64 +: 64] <= beat_rot_w[127:64];
                    else               frame_buf[839:832] <= beat_rot_w[71:64];
                end
            endcase
        end
        if (sec_cap_2) begin
            case (sec_q)
                3'd0: cmd_buf[beat_q*256 + 128 +: 64] <= beat_rot_w[191:128];
                3'd1: proof_buf[beat_q*256 + 128 +: 64] <= beat_rot_w[191:128];
                3'd2: begin
                    if (beat_q < 4'd10) release_buf[beat_q*256 + 128 +: 64] <= beat_rot_w[191:128];
                end
                3'd3: begin
                    if (beat_q == 4'd0) desc_buf[191:128] <= beat_rot_w[191:128];
                end
                default: begin
                    if (beat_q < 4'd3) frame_buf[beat_q*256 + 128 +: 64] <= beat_rot_w[191:128];
                end
            endcase
        end
        if (sec_cap_3) begin
            case (sec_q)
                3'd0: begin
                    if (beat_q < 4'd12) cmd_buf[beat_q*256 + 192 +: 64] <= beat_rot_w[255:192];
                    else                cmd_buf[3311:3264] <= beat_rot_w[239:192];
                end
                3'd1: begin
                    if (beat_q < 4'd9) proof_buf[beat_q*256 + 192 +: 64] <= beat_rot_w[255:192];
                    else               proof_buf[2548:2496] <= beat_rot_w[244:192];
                end
                3'd2: begin
                    if (beat_q < 4'd10) release_buf[beat_q*256 + 192 +: 64] <= beat_rot_w[255:192];
                end
                3'd3: begin
                    if (beat_q == 4'd0) desc_buf[255:192] <= beat_rot_w[255:192];
                end
                default: begin
                    if (beat_q < 4'd3) frame_buf[beat_q*256 + 192 +: 64] <= beat_rot_w[255:192];
                end
            endcase
        end
    end

    assign done_valid = (state_q == S_DONE);

endmodule

`default_nettype wire
