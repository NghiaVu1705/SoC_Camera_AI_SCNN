// C3 M1B67: reset-only global failure latch and first-fault diagnostic.
// Slots are fixed: 0 hub, 1 RQ, 2 state, 3 output, 4 joins; slot0 is LSB.
// Inputs must be original pre-kill observations and coherent current records.
// K must not feed these records, validators, capacity, or candidate handshakes.
// F may stop private work next cycle; K is only a final side-effect guard.
// No child, registry, DDR, release, retry, or diagnostic-clear logic exists here.
// Common synchronous reset clears control validity, not retained payload data.
// Unknown references retain available literal fields with reference_valid=0.
// Raw diagnostic fields while diagnostic_valid=0 are not semantic records.
module eits_global_guard (
    input wire clk,
    input wire rst_n,
    input wire parent_cause,
    input wire [7:0] parent_code,
    input wire [1:0] parent_origin,
    input wire [4:0] parent_available,
    input wire [31:0] parent_transaction_tag,
    input wire [31:0] parent_context_tag,
    input wire [31:0] parent_source_tag,
    input wire [31:0] parent_destination_tag,
    input wire [11:0] parent_lane_error,
    input wire parent_reference_valid,
    input wire [6:0] parent_reference_available,
    input wire [511:0] parent_reference_bundle,
    input wire [4:0] module_W,
    input wire [4:0] module_O,
    input wire [4:0] module_local_sticky,
    input wire [39:0] module_code,
    input wire [9:0] module_origin,
    input wire [24:0] module_available,
    input wire [159:0] module_transaction_tag,
    input wire [159:0] module_context_tag,
    input wire [159:0] module_source_tag,
    input wire [159:0] module_destination_tag,
    input wire [59:0] module_lane_error,
    input wire [4:0] module_reference_valid,
    input wire [34:0] module_reference_available,
    input wire [2559:0] module_reference_bundle,
    output wire failed,
    output wire kill,
    output reg diagnostic_valid,
    output reg [3:0] diagnostic_module,
    output reg [1:0] diagnostic_category,
    output reg [7:0] diagnostic_code,
    output reg [1:0] diagnostic_origin,
    output reg [4:0] diagnostic_available,
    output reg [31:0] diagnostic_transaction_tag,
    output reg [31:0] diagnostic_context_tag,
    output reg [31:0] diagnostic_source_tag,
    output reg [31:0] diagnostic_destination_tag,
    output reg [11:0] diagnostic_lane_error,
    output reg diagnostic_reference_valid,
    output reg [6:0] diagnostic_reference_available,
    output reg [511:0] diagnostic_reference_bundle
);
    reg failed_q;
    assign failed = failed_q;
    assign kill = rst_n && (failed_q || parent_cause || (|module_W) ||
        (|module_O) || (|module_local_sticky));

    // Category priority precedes slot priority: any W wins over every O.
    // Sticky-only fallback identifies the slot, never invents an old record.
    reg selected_event;
    reg [3:0] selected_module;
    reg [1:0] selected_category;
    reg [4:0] selected_record_slot;
    integer priority_slot;
    always @* begin
        selected_event = 1'b0;
        selected_module = 4'd0;
        selected_category = 2'd0;
        selected_record_slot = 5'd0;
        if (parent_cause) begin
            selected_event = 1'b1;
            selected_module = 4'd15;
            selected_category = 2'd0;
        end else begin
            for (priority_slot=0; priority_slot<5; priority_slot=priority_slot+1) begin
                if (!selected_event && module_W[priority_slot]) begin
                    selected_event = 1'b1;
                    selected_module = priority_slot[3:0];
                    selected_category = 2'd1;
                    selected_record_slot[priority_slot] = 1'b1;
                end
            end
            for (priority_slot=0; priority_slot<5; priority_slot=priority_slot+1) begin
                if (!selected_event && module_O[priority_slot]) begin
                    selected_event = 1'b1;
                    selected_module = priority_slot[3:0];
                    selected_category = 2'd2;
                    selected_record_slot[priority_slot] = 1'b1;
                end
            end
            for (priority_slot=0; priority_slot<5; priority_slot=priority_slot+1) begin
                if (!selected_event && module_local_sticky[priority_slot]) begin
                    selected_event = 1'b1;
                    selected_module = priority_slot[3:0];
                    selected_category = 2'd3;
                end
            end
        end
    end

    reg [7:0] selected_code;
    reg [1:0] selected_origin;
    reg [4:0] selected_available;
    reg [31:0] selected_transaction_tag;
    reg [31:0] selected_context_tag;
    reg [31:0] selected_source_tag;
    reg [31:0] selected_destination_tag;
    reg [11:0] selected_lane_error;
    reg selected_reference_valid;
    reg [6:0] selected_reference_available;
    reg [511:0] selected_reference_bundle;
    integer record_slot;
    always @* begin
        selected_code = (selected_category == 2'd3) ? 8'hff : 8'd0;
        selected_origin = 2'd0;
        selected_available = 5'd0;
        selected_transaction_tag = 32'd0;
        selected_context_tag = 32'd0;
        selected_source_tag = 32'd0;
        selected_destination_tag = 32'd0;
        selected_lane_error = 12'd0;
        selected_reference_valid = 1'b0;
        selected_reference_available = 7'd0;
        selected_reference_bundle = 512'd0;
        if (parent_cause) begin
            selected_code = parent_code;
            selected_origin = parent_origin;
            selected_available = parent_available;
            selected_transaction_tag = parent_transaction_tag;
            selected_context_tag = parent_context_tag;
            selected_source_tag = parent_source_tag;
            selected_destination_tag = parent_destination_tag;
            selected_lane_error = parent_lane_error;
            selected_reference_valid = parent_reference_valid;
            selected_reference_available = parent_reference_available;
            selected_reference_bundle = parent_reference_bundle;
        end else begin
            // Five fixed-width slices; the loop is bounded elaboration logic.
            for (record_slot=0; record_slot<5; record_slot=record_slot+1) begin
                if (selected_record_slot[record_slot]) begin
                    selected_code = module_code[record_slot*8 +: 8];
                    selected_origin = module_origin[record_slot*2 +: 2];
                    selected_available = module_available[record_slot*5 +: 5];
                    selected_transaction_tag = module_transaction_tag[record_slot*32 +: 32];
                    selected_context_tag = module_context_tag[record_slot*32 +: 32];
                    selected_source_tag = module_source_tag[record_slot*32 +: 32];
                    selected_destination_tag = module_destination_tag[record_slot*32 +: 32];
                    selected_lane_error = module_lane_error[record_slot*12 +: 12];
                    selected_reference_valid = module_reference_valid[record_slot];
                    selected_reference_available = module_reference_available[record_slot*7 +: 7];
                    selected_reference_bundle = module_reference_bundle[record_slot*512 +: 512];
                end
            end
        end
    end

    // Reserved bits never enter a diagnostic, even if the resolver asserts valid.
    wire [31:0] unused_selected_reference_reserved = selected_reference_bundle[511:480];
    wire [511:0] masked_reference_bundle = {
        32'd0,
        selected_reference_available[6] ? selected_reference_bundle[479:448] : 32'd0,
        selected_reference_available[5] ? selected_reference_bundle[447:384] : 64'd0,
        selected_reference_available[5] ? selected_reference_bundle[383:352] : 32'd0,
        selected_reference_available[4] ? selected_reference_bundle[351:288] : 64'd0,
        selected_reference_available[3] ? selected_reference_bundle[287:224] : 64'd0,
        selected_reference_available[2] ? selected_reference_bundle[223:160] : 64'd0,
        selected_reference_available[1] ? selected_reference_bundle[159:96] : 64'd0,
        selected_reference_available[0] ? selected_reference_bundle[95:32] : 64'd0,
        selected_reference_available[0] ? selected_reference_bundle[31:0] : 32'd0
    };

    always @(posedge clk) begin
        if (!rst_n) begin
            failed_q <= 1'b0;
            diagnostic_valid <= 1'b0;
            diagnostic_module <= 4'd0;
            diagnostic_category <= 2'd0;
            diagnostic_code <= 8'd0;
        end else if (!failed_q && kill) begin
            failed_q <= 1'b1;
            diagnostic_valid <= 1'b1;
            diagnostic_module <= selected_module;
            diagnostic_category <= selected_category;
            diagnostic_code <= selected_code;
            diagnostic_origin <= selected_origin;
            diagnostic_available <= selected_available;
            diagnostic_transaction_tag <= selected_available[0] ? selected_transaction_tag : 32'd0;
            diagnostic_context_tag <= selected_available[1] ? selected_context_tag : 32'd0;
            diagnostic_source_tag <= selected_available[2] ? selected_source_tag : 32'd0;
            diagnostic_destination_tag <= selected_available[3] ? selected_destination_tag : 32'd0;
            diagnostic_lane_error <= selected_lane_error;
            diagnostic_reference_valid <= selected_reference_valid;
            diagnostic_reference_available <= selected_reference_available;
            diagnostic_reference_bundle <= masked_reference_bundle;
        end
    end
endmodule
