// C3 M1B29: port-only transaction transport for the existing twelve RQ lanes.
// No numerical helper, DSP, memory primitive, array or RQ is instantiated here.
// All inputs are defined binary after an initial common synchronous reset.
//
// Producer 0=CONV, 1=ADD, 2=LIF; 3 is invalid. Request kinds are
// 0=CONV_S8, 1=ADD_A_S32, 2=ADD_B_S32, 3=LIF_CURRENT_S32.
// ADD pair matching/arithmetic and the LIF/state/spike join are external.
// p4_current still requires its separate CONV S8 intermediate before LIF RQ.
//
// Metadata[189:0], least-significant field first:
// txn[31:0], ctx[63:32], dstlease[95:64], source[127:96], kind[129:128],
// mask[141:130], pixel[157:142], channelbase[165:158], plane[181:166],
// channels[189:182]. Opaque references bind immutable full descriptors in the
// trusted controller; they are not truncated epoch/frame/address identities.
// CHW lanes are strided: (channelbase+lane)*plane+pixel. A destination resolver,
// range/layout/lease checks and completion of downstream joins remain external.
//
// Five copied metadata stages follow rq_in_ready exactly while healthy. Two
// registered FIFO entries hold {payload384,error12,metadata190}; seven accepted
// RQ transactions maximum, excluding MAC work not yet accepted by RQ. No empty
// FIFO fallthrough: input ACK0 -> native result/FIFO push5 -> response ACK6.
// Payload lane0 is [31:0]; CONV sign-extends S8, other kinds carry signed S32.
// Tail numeric inputs and tail response slots are canonical zero/no-write.
//
// Contexts can wait while MAC is busy or another producer family is draining.
// They do not inhibit existing requests until accepted. Context changes require
// no held request and MAC idle; a producer-family change additionally requires
// zero RQ credits and producer_join_idle. Downstream joins may retain leases
// after their transport ACK: the controller must retain those extra references.
// Outstanding context/tag checks cover this shim's five stages and two entries.
// A transaction tag cannot be reused on the same edge as its response ACK.
//
// Immediate/sticky faults suppress all admission, FIFO push and response ACK.
// Five metadata/valid records and FIFO owners freeze until common reset. The
// external RQ has no hard-freeze input and may move numeric work toward stage4
// when output-ready is zero. Alignment after fault is not promised; a failed
// session never resumes. Reset clears validity/control, not payload storage or
// external DMA quarantine/state recovery. No functional/native/realtime proof.
//
// First diagnostic priority/code: 1 upstream, 2 malformed/rebound context,
// 3 malformed/duplicate request, 4 child coherence, 5 response alignment,
// 6 live selected numerical error. Unavailable diagnostic fields are zero.
module eits_rq_transaction_shim (
    input wire clk,
    input wire rst_n,

    input wire mac_idle,
    input wire producer_join_idle,
    input wire upstream_fault,

    input wire ctx_valid,
    output wire ctx_ready,
    input wire [1:0] ctx_producer,
    input wire [31:0] ctx_context_tag,
    input wire [31:0] ctx_destination_lease_tag,
    input wire [7:0] ctx_channels,
    input wire [15:0] ctx_plane_elements,

    input wire req_valid,
    output wire req_ready,
    input wire [1:0] req_kind,
    input wire [31:0] req_transaction_tag,
    input wire [31:0] req_source_tag,
    input wire [11:0] req_lane_mask,
    input wire [15:0] req_pixel_index,
    input wire [7:0] req_channel_base,
    input wire [383:0] req_acc,
    input wire [287:0] req_multiplier,
    input wire [71:0] req_shift,
    input wire [11:0] req_relu,
    input wire [11:0] req_source_error,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [189:0] rsp_metadata,
    output wire [383:0] rsp_payload,
    output wire [11:0] rsp_error,

    // Connect these ports directly to the existing array's RQ boundary.
    output wire rq_in_valid,
    input wire rq_in_ready,
    output wire [383:0] rq_in_acc,
    output wire [287:0] rq_in_multiplier,
    output wire [71:0] rq_in_shift,
    output wire [11:0] rq_in_relu,
    output wire [31:0] rq_in_tag,
    input wire rq_out_valid,
    output wire rq_out_ready,
    input wire [95:0] rq_out_value,
    input wire [11:0] rq_out_error,
    input wire [383:0] rq_out_scaled32,
    input wire [11:0] rq_out_scaled32_error,
    input wire [383:0] rq_out_lane_tag,
    input wire [31:0] rq_out_tag,
    input wire rq_coherence_fault,

    output wire [2:0] credits_used,
    // Healthy zero transport credits; not permission to release a context,
    // destination lease, downstream pair, state transaction or DMA generation.
    output wire empty,
    output wire fault,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_transaction_tag,
    output wire [31:0] diagnostic_context_tag,
    output wire [31:0] diagnostic_source_tag,
    output wire [11:0] diagnostic_lane_error
);
    // Legacy public ABI: exact original ports, local guard behavior.
    wire unused_obs_W;
    wire unused_obs_O;
    wire unused_obs_local_sticky;
    wire [7:0] unused_obs_current_code;
    wire [1:0] unused_obs_record_origin;
    wire [4:0] unused_obs_record_available;
    wire [31:0] unused_obs_transaction_tag;
    wire [31:0] unused_obs_context_tag;
    wire [31:0] unused_obs_source_tag;
    wire [31:0] unused_obs_destination_tag;
    wire [11:0] unused_obs_lane_error;
    wire unused_candidate_ctx_ready;
    wire unused_candidate_req_ready;
    wire unused_candidate_rsp_valid;
    wire unused_candidate_fifo_pop;
    wire unused_candidate_fifo_space;
    wire unused_candidate_stage4_valid;
    wire [189:0] unused_candidate_stage4_metadata;
    eits_rq_transaction_shim_guarded #(.GLOBAL_GUARD(1'b0)) u_guarded (
        .clk(clk),
        .rst_n(rst_n),
        .mac_idle(mac_idle),
        .producer_join_idle(producer_join_idle),
        .upstream_fault(upstream_fault),
        .ctx_valid(ctx_valid),
        .ctx_ready(ctx_ready),
        .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels),
        .ctx_plane_elements(ctx_plane_elements),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_kind(req_kind),
        .req_transaction_tag(req_transaction_tag),
        .req_source_tag(req_source_tag),
        .req_lane_mask(req_lane_mask),
        .req_pixel_index(req_pixel_index),
        .req_channel_base(req_channel_base),
        .req_acc(req_acc),
        .req_multiplier(req_multiplier),
        .req_shift(req_shift),
        .req_relu(req_relu),
        .req_source_error(req_source_error),
        .rsp_valid(rsp_valid),
        .rsp_ready(rsp_ready),
        .rsp_metadata(rsp_metadata),
        .rsp_payload(rsp_payload),
        .rsp_error(rsp_error),
        .rq_in_valid(rq_in_valid),
        .rq_in_ready(rq_in_ready),
        .rq_in_acc(rq_in_acc),
        .rq_in_multiplier(rq_in_multiplier),
        .rq_in_shift(rq_in_shift),
        .rq_in_relu(rq_in_relu),
        .rq_in_tag(rq_in_tag),
        .rq_out_valid(rq_out_valid),
        .rq_out_ready(rq_out_ready),
        .rq_out_value(rq_out_value),
        .rq_out_error(rq_out_error),
        .rq_out_scaled32(rq_out_scaled32),
        .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag),
        .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault),
        .credits_used(credits_used),
        .empty(empty),
        .fault(fault),
        .diagnostic_valid(diagnostic_valid),
        .diagnostic_code(diagnostic_code),
        .diagnostic_transaction_tag(diagnostic_transaction_tag),
        .diagnostic_context_tag(diagnostic_context_tag),
        .diagnostic_source_tag(diagnostic_source_tag),
        .diagnostic_lane_error(diagnostic_lane_error),
        .guard_failed(1'b0),
        .guard_kill(1'b0),
        .obs_W(unused_obs_W),
        .obs_O(unused_obs_O),
        .obs_local_sticky(unused_obs_local_sticky),
        .obs_current_code(unused_obs_current_code),
        .obs_record_origin(unused_obs_record_origin),
        .obs_record_available(unused_obs_record_available),
        .obs_transaction_tag(unused_obs_transaction_tag),
        .obs_context_tag(unused_obs_context_tag),
        .obs_source_tag(unused_obs_source_tag),
        .obs_destination_tag(unused_obs_destination_tag),
        .obs_lane_error(unused_obs_lane_error),
        .candidate_ctx_ready(unused_candidate_ctx_ready),
        .candidate_req_ready(unused_candidate_req_ready),
        .candidate_rsp_valid(unused_candidate_rsp_valid),
        .candidate_fifo_pop(unused_candidate_fifo_pop),
        .candidate_fifo_space(unused_candidate_fifo_space),
        .candidate_stage4_valid(unused_candidate_stage4_valid),
        .candidate_stage4_metadata(unused_candidate_stage4_metadata)
    );
endmodule

// C3 M1B62 guarded transport. GLOBAL_GUARD0 reproduces the legacy body;
// GLOBAL_GUARD1 requires raw ready/capacity inputs independent of current K.
// K/F/local causes stop public semantic ACKs and freeze context/metadata/FIFO.
// Native RQ private ports use registered stop and pre-kill OLD FIFO capacity;
// first-K acceptance/retirement/numeric progress is quarantined/reset-only.
// F may stop private inputs on the following cycle; there is no hard-freeze
// guarantee for the external numeric pipeline or DMA cancellation/lease release.
// New candidate/observation ports do not add payload or metadata storage.
/* verilator lint_off DECLFILENAME */
module eits_rq_transaction_shim_guarded #(
    parameter GLOBAL_GUARD = 1'b0
) (
    input wire clk,
    input wire rst_n,

    input wire mac_idle,
    input wire producer_join_idle,
    input wire upstream_fault,

    input wire ctx_valid,
    output wire ctx_ready,
    input wire [1:0] ctx_producer,
    input wire [31:0] ctx_context_tag,
    input wire [31:0] ctx_destination_lease_tag,
    input wire [7:0] ctx_channels,
    input wire [15:0] ctx_plane_elements,

    input wire req_valid,
    output wire req_ready,
    input wire [1:0] req_kind,
    input wire [31:0] req_transaction_tag,
    input wire [31:0] req_source_tag,
    input wire [11:0] req_lane_mask,
    input wire [15:0] req_pixel_index,
    input wire [7:0] req_channel_base,
    input wire [383:0] req_acc,
    input wire [287:0] req_multiplier,
    input wire [71:0] req_shift,
    input wire [11:0] req_relu,
    input wire [11:0] req_source_error,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [189:0] rsp_metadata,
    output wire [383:0] rsp_payload,
    output wire [11:0] rsp_error,

    // Connect these ports directly to the existing array's RQ boundary.
    output wire rq_in_valid,
    input wire rq_in_ready,
    output wire [383:0] rq_in_acc,
    output wire [287:0] rq_in_multiplier,
    output wire [71:0] rq_in_shift,
    output wire [11:0] rq_in_relu,
    output wire [31:0] rq_in_tag,
    input wire rq_out_valid,
    output wire rq_out_ready,
    input wire [95:0] rq_out_value,
    input wire [11:0] rq_out_error,
    input wire [383:0] rq_out_scaled32,
    input wire [11:0] rq_out_scaled32_error,
    input wire [383:0] rq_out_lane_tag,
    input wire [31:0] rq_out_tag,
    input wire rq_coherence_fault,

    output wire [2:0] credits_used,
    // Healthy zero transport credits; not permission to release a context,
    // destination lease, downstream pair, state transaction or DMA generation.
    output wire empty,
    output wire fault,
    output wire diagnostic_valid,
    output wire [7:0] diagnostic_code,
    output wire [31:0] diagnostic_transaction_tag,
    output wire [31:0] diagnostic_context_tag,
    output wire [31:0] diagnostic_source_tag,
    output wire [11:0] diagnostic_lane_error,
    // C3 M1B62: F is registered/reset-only; K is the current final guard.
    input wire guard_failed,
    input wire guard_kill,
    output wire obs_W,
    output wire obs_O,
    output wire obs_local_sticky,
    output reg [7:0] obs_current_code,
    output reg [1:0] obs_record_origin,
    output reg [4:0] obs_record_available,
    output reg [31:0] obs_transaction_tag,
    output reg [31:0] obs_context_tag,
    output reg [31:0] obs_source_tag,
    output reg [31:0] obs_destination_tag,
    output reg [11:0] obs_lane_error,
    output wire candidate_ctx_ready,
    output wire candidate_req_ready,
    output wire candidate_rsp_valid,
    output wire candidate_fifo_pop,
    output wire candidate_fifo_space,
    output wire candidate_stage4_valid,
    output wire [189:0] candidate_stage4_metadata
);
/* verilator lint_on DECLFILENAME */
    localparam [1:0] PRODUCER_CONV = 2'd0;
    localparam [1:0] PRODUCER_ADD = 2'd1;
    localparam [1:0] PRODUCER_LIF = 2'd2;
    localparam [1:0] KIND_CONV = 2'd0;
    localparam [1:0] KIND_ADD_A = 2'd1;
    localparam [1:0] KIND_ADD_B = 2'd2;
    localparam [1:0] KIND_LIF = 2'd3;

    reg context_active;
    reg [1:0] producer_q;
    reg [31:0] context_tag_q;
    reg [31:0] destination_lease_tag_q;
    reg [7:0] channels_q;
    reg [15:0] plane_elements_q;
    // Cached prefix masks for the eleven legal channel-base groups. Captured
    // with the existing context, these are control bits, not another stage.
    reg [131:0] context_lane_masks_q;
    wire [131:0] context_lane_masks;
    genvar shape_bit;
    generate for (shape_bit=0; shape_bit<132; shape_bit=shape_bit+1) begin : g_shape
        localparam [7:0] CHANNEL_INDEX=shape_bit;
        assign context_lane_masks[shape_bit]=ctx_channels>CHANNEL_INDEX;
    end endgenerate

    reg [4:0] metadata_valid;
    reg [189:0] metadata [0:4];
    // Explicit two-entry registers avoid mapping a two-row array into many
    // native BSRAMs. Both entries retain the exact 586-bit ownership payload.
    reg [585:0] fifo0, fifo1;
    reg read_pointer;
    reg write_pointer;
    reg [1:0] fifo_count;

    reg sticky_fault;
    reg diagnostic_valid_q;
    reg [7:0] diagnostic_code_q;
    reg [31:0] diagnostic_transaction_tag_q;
    reg [31:0] diagnostic_context_tag_q;
    reg [31:0] diagnostic_source_tag_q;
    reg [11:0] diagnostic_lane_error_q;

    wire [2:0] stage_credits = {2'b00,metadata_valid[0]}
        + {2'b00,metadata_valid[1]} + {2'b00,metadata_valid[2]}
        + {2'b00,metadata_valid[3]} + {2'b00,metadata_valid[4]};
    assign credits_used = stage_credits + {1'b0,fifo_count};

    reg context_referenced;
    reg transaction_referenced;
    integer reference_index;
    always @* begin
        context_referenced = 1'b0;
        transaction_referenced = 1'b0;
        for (reference_index=0; reference_index<5; reference_index=reference_index+1) begin
            if (metadata_valid[reference_index]) begin
                if (metadata[reference_index][63:32] == ctx_context_tag)
                    context_referenced = 1'b1;
                if (metadata[reference_index][31:0] == req_transaction_tag)
                    transaction_referenced = 1'b1;
            end
        end
        if ((fifo_count == 2'd2) || ((fifo_count == 2'd1) && !read_pointer)) begin
            if (fifo0[63:32] == ctx_context_tag) context_referenced = 1'b1;
            if (fifo0[31:0] == req_transaction_tag) transaction_referenced = 1'b1;
        end
        if ((fifo_count == 2'd2) || ((fifo_count == 2'd1) && read_pointer)) begin
            if (fifo1[63:32] == ctx_context_tag) context_referenced = 1'b1;
            if (fifo1[31:0] == req_transaction_tag) transaction_referenced = 1'b1;
        end
    end

    wire malformed_context = ctx_valid
        && ((ctx_producer == 2'd3) || (ctx_channels == 8'd0)
        || (ctx_channels > 8'd128) || (ctx_plane_elements == 16'd0)
        || (ctx_plane_elements > 16'd61440) || context_referenced);

    reg channel_base_valid;
    always @* begin
        case (req_channel_base)
            8'd0, 8'd12, 8'd24, 8'd36, 8'd48, 8'd60,
            8'd72, 8'd84, 8'd96, 8'd108, 8'd120: channel_base_valid = 1'b1;
            default: channel_base_valid = 1'b0;
        endcase
    end
    // For legal base=12*g, bit l means ctx_channels>12*g+l. Invalid bases and
    // base>=channels fault independently, even when request-ready is zero.
    // Compare each constant group slice before selecting the boolean result;
    // this avoids an eleven-way data mux followed by a wide equality chain.
    reg request_mask_valid;
    always @* begin
        case (req_channel_base)
            8'd0: request_mask_valid=req_lane_mask==context_lane_masks_q[0 +: 12];
            8'd12: request_mask_valid=req_lane_mask==context_lane_masks_q[12 +: 12];
            8'd24: request_mask_valid=req_lane_mask==context_lane_masks_q[24 +: 12];
            8'd36: request_mask_valid=req_lane_mask==context_lane_masks_q[36 +: 12];
            8'd48: request_mask_valid=req_lane_mask==context_lane_masks_q[48 +: 12];
            8'd60: request_mask_valid=req_lane_mask==context_lane_masks_q[60 +: 12];
            8'd72: request_mask_valid=req_lane_mask==context_lane_masks_q[72 +: 12];
            8'd84: request_mask_valid=req_lane_mask==context_lane_masks_q[84 +: 12];
            8'd96: request_mask_valid=req_lane_mask==context_lane_masks_q[96 +: 12];
            8'd108: request_mask_valid=req_lane_mask==context_lane_masks_q[108 +: 12];
            8'd120: request_mask_valid=req_lane_mask==context_lane_masks_q[120 +: 12];
            default: request_mask_valid=1'b0;
        endcase
    end
    wire request_kind_valid = ((producer_q == PRODUCER_CONV) && (req_kind == KIND_CONV))
        || ((producer_q == PRODUCER_ADD) && ((req_kind == KIND_ADD_A) || (req_kind == KIND_ADD_B)))
        || ((producer_q == PRODUCER_LIF) && (req_kind == KIND_LIF));

    reg live_shift_invalid;
    reg live_source_not_s8;
    integer request_lane;
    always @* begin
        live_shift_invalid = 1'b0;
        live_source_not_s8 = 1'b0;
        for (request_lane=0; request_lane<12; request_lane=request_lane+1) begin
            if (req_lane_mask[request_lane]) begin
                if (req_shift[request_lane*6 +: 6] > 6'd55)
                    live_shift_invalid = 1'b1;
                if (req_acc[request_lane*32+8 +: 24] != {24{req_acc[request_lane*32+7]}})
                    live_source_not_s8 = 1'b1;
            end
        end
    end
    wire [11:0] live_source_error = req_source_error & req_lane_mask;
    wire malformed_request = req_valid
        && (!context_active || !request_kind_valid || !channel_base_valid
        || (req_channel_base >= channels_q) || (req_pixel_index >= plane_elements_q)
        || !request_mask_valid || live_shift_invalid
        || (|live_source_error) || transaction_referenced
        || ((req_kind != KIND_CONV) && (live_source_not_s8 || (|(req_relu & req_lane_mask)))));

    reg response_lane_tag_bad;
    integer response_lane;
    always @* begin
        response_lane_tag_bad = 1'b0;
        for (response_lane=0; response_lane<12; response_lane=response_lane+1) begin
            if (rq_out_lane_tag[response_lane*32 +: 32] != metadata[4][31:0])
                response_lane_tag_bad = 1'b1;
        end
    end
    wire response_alignment_bad = (rq_out_valid != metadata_valid[4])
        || (rq_out_valid && metadata_valid[4]
        && ((rq_out_tag != metadata[4][31:0]) || response_lane_tag_bad));
    wire [11:0] selected_error = (metadata[4][129:128] == KIND_CONV)
        ? rq_out_error : rq_out_scaled32_error;
    wire [11:0] live_selected_error = selected_error & metadata[4][141:130];
    wire response_numeric_bad = rq_out_valid && metadata_valid[4] && (|live_selected_error);

    wire immediate_fault = rst_n && (upstream_fault || malformed_context
        || malformed_request || rq_coherence_fault || response_alignment_bad || response_numeric_bad);
    wire halt = sticky_fault || immediate_fault;
    // Mode0 ignores the optional guard inputs and preserves the legacy halt.
    // Mode1 final semantic effects also stop on F/K. Private native RQ ports
    // use only registered stop state, never current K or a current local cause.
    wire effective_kill = halt || (GLOBAL_GUARD && (guard_failed || guard_kill));
    wire private_run = rst_n && !sticky_fault && (!GLOBAL_GUARD || !guard_failed);
    assign fault = halt;
    assign empty = rst_n && !effective_kill && (credits_used == 3'd0);

    wire family_change = context_active && (ctx_producer != producer_q);
    wire context_capacity = mac_idle && !req_valid
        && (!family_change || ((credits_used == 3'd0) && producer_join_idle));
    assign candidate_ctx_ready = private_run && context_capacity;
    wire candidate_context_fire = ctx_valid && candidate_ctx_ready;
    assign ctx_ready = GLOBAL_GUARD
        ? (candidate_ctx_ready && !effective_kill)
        : (rst_n && !halt && context_capacity);
    wire context_fire = ctx_valid && ctx_ready;

    assign rsp_valid = rst_n && !effective_kill && (fifo_count != 2'd0);
    wire [585:0] fifo_head = read_pointer ? fifo1 : fifo0;
    assign rsp_metadata = fifo_head[189:0];
    assign rsp_error = fifo_head[201:190];
    assign rsp_payload = fifo_head[585:202];
    // The mode1 native capacity sees the OLD FIFO and raw registered sink
    // capacity. Feeding public rsp_valid/pop here would feed K back into RQ.
    assign candidate_rsp_valid = (fifo_count != 2'd0);
    assign candidate_fifo_pop = candidate_rsp_valid && rsp_ready;
    assign candidate_fifo_space = (fifo_count < 2'd2) || candidate_fifo_pop;
    wire fifo_pop = rsp_valid && rsp_ready;
    wire fifo_space = (fifo_count < 2'd2) || fifo_pop;
    assign rq_out_ready = GLOBAL_GUARD
        ? (private_run && candidate_fifo_space)
        : (rst_n && !halt && fifo_space);
    wire fifo_push = rq_out_valid && rq_out_ready && (!GLOBAL_GUARD || !effective_kill);

    assign candidate_req_ready = private_run && context_active
        && !candidate_context_fire && rq_in_ready;
    assign req_ready = GLOBAL_GUARD
        ? (candidate_req_ready && !effective_kill)
        : (rst_n && !halt && context_active && !context_fire && rq_in_ready);
    assign rq_in_valid = GLOBAL_GUARD
        ? (private_run && context_active && !candidate_context_fire && req_valid)
        : (rst_n && !halt && context_active && !context_fire && req_valid);
    assign rq_in_tag = req_transaction_tag;
    wire request_fire = req_valid && req_ready;
    wire [189:0] request_metadata = {channels_q,plane_elements_q,req_channel_base,
        req_pixel_index,req_lane_mask,req_kind,req_source_tag,destination_lease_tag_q,
        context_tag_q,req_transaction_tag};

    wire [383:0] selected_payload;
    genvar lane;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_lane
            assign rq_in_acc[lane*32 +: 32] = req_lane_mask[lane]
                ? req_acc[lane*32 +: 32] : 32'd0;
            assign rq_in_multiplier[lane*24 +: 24] = req_lane_mask[lane]
                ? req_multiplier[lane*24 +: 24] : 24'd0;
            assign rq_in_shift[lane*6 +: 6] = req_lane_mask[lane]
                ? req_shift[lane*6 +: 6] : 6'd0;
            assign rq_in_relu[lane] = req_lane_mask[lane] && req_relu[lane];
            assign selected_payload[lane*32 +: 32] = !metadata[4][130+lane]
                ? 32'd0 : ((metadata[4][129:128] == KIND_CONV)
                ? {{24{rq_out_value[lane*8+7]}},rq_out_value[lane*8 +: 8]}
                : rq_out_scaled32[lane*32 +: 32]);
        end
    endgenerate

    // Observation aliases are pre-kill, not semantic response permissions.
    // F/K are not reported as this module's own cause. Stage4 and numeric
    // output fields remain observable even when public responses are killed.
    assign obs_W = rst_n && (upstream_fault || malformed_context || malformed_request);
    assign obs_O = rst_n && (rq_coherence_fault || response_alignment_bad || response_numeric_bad);
    assign obs_local_sticky = sticky_fault;
    assign candidate_stage4_valid = metadata_valid[4];
    assign candidate_stage4_metadata = metadata[4];
    always @* begin
        obs_current_code = 8'd0;
        obs_record_origin = 2'd0;
        obs_record_available = 5'b00000;
        obs_transaction_tag = 32'd0;
        obs_context_tag = 32'd0;
        obs_source_tag = 32'd0;
        obs_destination_tag = 32'd0;
        obs_lane_error = 12'd0;
        if (rst_n) begin
            if (upstream_fault) begin
                obs_current_code = 8'd1;
            end else if (malformed_context) begin
                obs_current_code = 8'd2;
                obs_record_origin = 2'd1;
                obs_record_available = 5'b01010;
                obs_context_tag = ctx_context_tag;
                obs_destination_tag = ctx_destination_lease_tag;
            end else if (malformed_request) begin
                obs_current_code = 8'd3;
                obs_record_origin = 2'd1;
                // Literal request fields and captured context/destination
                // slots exist; owner bit separately states context_active.
                // Missing published context keeps both copied values zero.
                obs_record_available = {context_active,4'b1111};
                obs_transaction_tag = req_transaction_tag;
                obs_source_tag = req_source_tag;
                if (context_active) begin
                    obs_context_tag = context_tag_q;
                    obs_destination_tag = destination_lease_tag_q;
                end
                obs_lane_error = live_source_error;
            end else if (rq_coherence_fault || response_alignment_bad || response_numeric_bad) begin
                if (rq_coherence_fault)
                    obs_current_code = 8'd4;
                else if (response_alignment_bad)
                    obs_current_code = 8'd5;
                else begin
                    obs_current_code = 8'd6;
                    obs_lane_error = live_selected_error;
                end
                if (metadata_valid[4]) begin
                    obs_record_origin = 2'd3;
                    obs_record_available = 5'b11111;
                    obs_transaction_tag = metadata[4][31:0];
                    obs_context_tag = metadata[4][63:32];
                    obs_destination_tag = metadata[4][95:64];
                    obs_source_tag = metadata[4][127:96];
                end else begin
                    // C3 literal availability is not valid RQ reply or a
                    // validated reference, including coherence-only faults.
                    obs_record_origin = 2'd1;
                    obs_record_available = 5'b00001;
                    obs_transaction_tag = rq_out_tag;
                end
            end
        end
    end

    assign diagnostic_valid = diagnostic_valid_q;
    assign diagnostic_code = diagnostic_code_q;
    assign diagnostic_transaction_tag = diagnostic_transaction_tag_q;
    assign diagnostic_context_tag = diagnostic_context_tag_q;
    assign diagnostic_source_tag = diagnostic_source_tag_q;
    assign diagnostic_lane_error = diagnostic_lane_error_q;

    integer stage;
    always @(posedge clk) begin
        if (!rst_n) begin
            context_active <= 1'b0;
            metadata_valid <= 5'b00000;
            read_pointer <= 1'b0;
            write_pointer <= 1'b0;
            fifo_count <= 2'd0;
            sticky_fault <= 1'b0;
            diagnostic_valid_q <= 1'b0;
            diagnostic_code_q <= 8'd0;
            diagnostic_transaction_tag_q <= 32'd0;
            diagnostic_context_tag_q <= 32'd0;
            diagnostic_source_tag_q <= 32'd0;
            diagnostic_lane_error_q <= 12'd0;
        end else if (!effective_kill) begin
            if (context_fire) begin
                context_active <= 1'b1;
                producer_q <= ctx_producer;
                context_tag_q <= ctx_context_tag;
                destination_lease_tag_q <= ctx_destination_lease_tag;
                channels_q <= ctx_channels;
                plane_elements_q <= ctx_plane_elements;
                context_lane_masks_q <= context_lane_masks;
            end
            // Healthy array ready is the common five-stage numeric advance.
            // Do not shift after halt: records retain owner references even if
            // the external numeric pipeline moves unobserved toward stage4.
            if (rq_in_ready) begin
                metadata_valid <= {metadata_valid[3:0],request_fire};
                if (request_fire) metadata[0] <= request_metadata;
                for (stage=1; stage<5; stage=stage+1) begin
                    if (metadata_valid[stage-1]) metadata[stage] <= metadata[stage-1];
                end
            end
            if (fifo_push) begin
                if (write_pointer)
                    fifo1 <= {selected_payload,live_selected_error,metadata[4]};
                else
                    fifo0 <= {selected_payload,live_selected_error,metadata[4]};
                write_pointer <= !write_pointer;
            end
            if (fifo_pop) read_pointer <= !read_pointer;
            case ({fifo_push,fifo_pop})
                2'b10: fifo_count <= fifo_count + 2'd1;
                2'b01: fifo_count <= fifo_count - 2'd1;
                default: begin end
            endcase
        end
        if (rst_n && immediate_fault && !sticky_fault
            && (!GLOBAL_GUARD || !guard_failed)) begin
            sticky_fault <= 1'b1;
            diagnostic_valid_q <= 1'b1;
            diagnostic_transaction_tag_q <= 32'd0;
            diagnostic_context_tag_q <= 32'd0;
            diagnostic_source_tag_q <= 32'd0;
            diagnostic_lane_error_q <= 12'd0;
            if (upstream_fault) begin
                diagnostic_code_q <= 8'd1;
            end else if (malformed_context) begin
                diagnostic_code_q <= 8'd2;
                diagnostic_context_tag_q <= ctx_context_tag;
            end else if (malformed_request) begin
                diagnostic_code_q <= 8'd3;
                diagnostic_transaction_tag_q <= req_transaction_tag;
                if (context_active) diagnostic_context_tag_q <= context_tag_q;
                diagnostic_source_tag_q <= req_source_tag;
                diagnostic_lane_error_q <= live_source_error;
            end else if (rq_coherence_fault) begin
                diagnostic_code_q <= 8'd4;
                if (metadata_valid[4]) begin
                    diagnostic_transaction_tag_q <= metadata[4][31:0];
                    diagnostic_context_tag_q <= metadata[4][63:32];
                    diagnostic_source_tag_q <= metadata[4][127:96];
                end
            end else if (response_alignment_bad) begin
                diagnostic_code_q <= 8'd5;
                if (metadata_valid[4]) begin
                    diagnostic_transaction_tag_q <= metadata[4][31:0];
                    diagnostic_context_tag_q <= metadata[4][63:32];
                    diagnostic_source_tag_q <= metadata[4][127:96];
                end
            end else begin
                diagnostic_code_q <= 8'd6;
                diagnostic_transaction_tag_q <= metadata[4][31:0];
                diagnostic_context_tag_q <= metadata[4][63:32];
                diagnostic_source_tag_q <= metadata[4][127:96];
                diagnostic_lane_error_q <= live_selected_error;
            end
        end
    end
endmodule
