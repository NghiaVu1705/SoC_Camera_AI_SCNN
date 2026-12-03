// P10 thin-row-bus variant of canonical eits_source_vector_reader.
// C3 M1B9/M1B13: dense 1x1 / packed-S1 read transport over the unchanged full pool.
// This module instantiates eits_source_pool (64 DPB, two 65536-byte pools).
// It does not prove loaded data, address ownership, layout, or graph scheduling.
// All ports belong to the same clock domain; reset is synchronous and mandatory.
// Defined binary control/address/metadata inputs are a caller prerequisite.
// X/Z, internal upset recovery, native timing and functional DV are not qualified.
//
// Public ports:
//   pool_mode_known/load[1:0]: per-pool external mode; known=1, load=0 is COMPUTE.
//   load_a_ce[63:0], row[639:0], byte_enable[127:0], write_data[1023:0]:
//     unchanged raw port-A loading slices (unit0 is LSB); no port-B write path.
//   req_valid/ready, pool[0], depth_a/b[1:0], row_a/b[9:0], selector[3:0],
//     packed_s1[0], tail_valid[15:0], tag[31:0]: one native-read reservation.
//   rsp_valid/ready, vector[127:0], pool[0], tail_valid[15:0], tag[31:0]:
//     one atomic response; channel0 is vector[7:0]. Payload is meaningful only
//     with rsp_valid, and is retained while valid without an accepted ACK.
//   pool_busy[1:0]: pending return or occupied FIFO response ownership only.
//   fault: immediate malformed request / busy-mode violation OR sticky fault;
//     every new native CE and response ACK is blocked until synchronous reset.
//
// Fixed dense packing: A supplies channels0..7; B supplies channels8..15.
// For stripe s, native unit = pool*32 + s*4 + depth_a (A) or depth_b (B).
// S8 selector0/1 selects low/high byte; S1 selector0..15 selects a bit and
// expands it to an unsigned S8 value 0/1. Tail-invalid channels have zero data
// and issue no CE. The caller still owns tensor-zero/loaded-data validity.
//
// Two registered FIFO responses plus one pending native DO reservation give
// at most three outstanding responses. No separate vector-copy register exists:
// read edge0 -> pack into FIFO edge1 -> earliest ACK edge2. With a valid caller,
// no fault and an accepting consumer, consecutive native reads may issue at II1.
// Pending native DO/metadata are held by stopping new reads if FIFO cannot push;
// other-pool LOAD cannot change those DOs. Busy pools are forced to known COMPUTE
// even during fault, while idle known-LOAD pools can load only without fault.
// Reset aborts validity/owners, not RAM contents or loaded-data validity.
module eits_p10_source_vector_reader (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,

    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire req_valid,
    output wire req_ready,
    input wire req_pool,
    input wire [1:0] req_depth_a,
    input wire [1:0] req_depth_b,
    input wire [9:0] req_row_a,
    input wire [9:0] req_row_b,
    input wire [3:0] req_selector,
    input wire req_packed_s1,
    input wire [15:0] req_tail_valid,
    input wire [31:0] req_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_vector,
    output wire rsp_pool,
    output wire [15:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output wire [1:0] pool_busy,
    output wire fault
);
    wire [1:0] effective_mode_known;
    wire [1:0] effective_mode_load;
    wire [63:0] native_a_ce;
    wire [639:0] native_a_row;
    wire [127:0] native_a_byte_enable;
    wire [1023:0] native_a_write_data;
    wire [63:0] native_b_ce;
    wire [639:0] native_b_row;
    wire [1023:0] native_a_read_data;
    wire [1023:0] native_b_read_data;

    eits_p10_source_vector_reader_core #(.OMIT_ROW_BUSES(1'b0)) u_reader_core (
        .clk(clk),
        .rst_n(rst_n),
        .pool_mode_known(pool_mode_known),
        .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce),
        .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable),
        .load_a_write_data(load_a_write_data),
        .req_valid(req_valid),
        .req_ready(req_ready),
        .req_pool(req_pool),
        .req_depth_a(req_depth_a),
        .req_depth_b(req_depth_b),
        .req_row_a(req_row_a),
        .req_row_b(req_row_b),
        .req_selector(req_selector),
        .req_packed_s1(req_packed_s1),
        .req_tail_valid(req_tail_valid),
        .req_tag(req_tag),
        .rsp_valid(rsp_valid),
        .rsp_ready(rsp_ready),
        .rsp_vector(rsp_vector),
        .rsp_pool(rsp_pool),
        .rsp_tail_valid(rsp_tail_valid),
        .rsp_tag(rsp_tag),
        .pool_busy(pool_busy),
        .fault(fault),
        .effective_mode_known(effective_mode_known),
        .effective_mode_load(effective_mode_load),
        .native_a_ce(native_a_ce),
        .native_a_row(native_a_row),
        .native_a_byte_enable(native_a_byte_enable),
        .native_a_write_data(native_a_write_data),
        .native_b_ce(native_b_ce),
        .native_b_row(native_b_row),
        .native_a_read_data(native_a_read_data),
        .native_b_read_data(native_b_read_data),
        .thin_a_row(),
        .thin_b_row(),
        .fault_state_only(),
        .rsp_valid_raw(),
        .req_ready_raw()
    );

    eits_source_pool u_source_pool (
        .clk(clk),
        .rst_n(rst_n),
        .pool_mode_known(effective_mode_known),
        .pool_mode_load(effective_mode_load),
        .port_a_ce(native_a_ce),
        .port_a_row(native_a_row),
        .port_a_byte_enable(native_a_byte_enable),
        .port_a_write_data(native_a_write_data),
        .port_a_read_data(native_a_read_data),
        .port_b_ce(native_b_ce),
        .port_b_row(native_b_row),
        .port_b_read_data(native_b_read_data)
    );
endmodule

// C3 M1B13 pool-port-only core. The standalone module above connects this
// unchanged transport body to exactly one unchanged eits_source_pool.
// This core owns no memory primitive and adds no state or pipeline stage.
// The native buses retain full64-unit dimensions and unit0-LSB packing.
// An external shared-pool arbiter must preserve effective modes/ownership,
// native read timing, and raw DO retention until a pending return can push.
// Extraction alone does not qualify that arbitration, leases, or graph service.
// C3 requires this pool-port core in the same owned file as the public wrapper.
// Waive only that second-module filename convention around its declaration.
/* verilator lint_off DECLFILENAME */
module eits_p10_source_vector_reader_core #(
    parameter OMIT_ROW_BUSES = 1'b0,
    parameter POOL_PREMUXED  = 1'b0,
    parameter DEPTH0_ONLY    = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,

    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire req_valid,
    output wire req_ready,
    input wire req_pool,
    input wire [1:0] req_depth_a,
    input wire [1:0] req_depth_b,
    input wire [9:0] req_row_a,
    input wire [9:0] req_row_b,
    input wire [3:0] req_selector,
    input wire req_packed_s1,
    input wire [15:0] req_tail_valid,
    input wire [31:0] req_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_vector,
    output wire rsp_pool,
    output wire [15:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output reg [1:0] pool_busy,
    output wire fault,

    output wire [1:0] effective_mode_known,
    output wire [1:0] effective_mode_load,
    output wire [63:0] native_a_ce,
    output wire [639:0] native_a_row,
    output wire [127:0] native_a_byte_enable,
    output wire [1023:0] native_a_write_data,
    output wire [63:0] native_b_ce,
    output wire [639:0] native_b_row,
    input wire [1023:0] native_a_read_data,
    input wire [1023:0] native_b_read_data,
    output wire [9:0] thin_a_row,
    output wire [9:0] thin_b_row,
    output wire fault_state_only,
    output wire rsp_valid_raw,
    output wire req_ready_raw
);
    assign thin_a_row = req_row_a;
    assign thin_b_row = req_row_b;
/* verilator lint_on DECLFILENAME */
    reg fault_latched;
    reg pending_valid;
    reg pending_pool;
    reg [1:0] pending_depth_a;
    reg [1:0] pending_depth_b;
    reg [3:0] pending_selector;
    reg pending_packed_s1;
    reg [15:0] pending_tail_valid;
    reg [31:0] pending_tag;

    reg [1:0] fifo_count;
    reg fifo_read_ptr;
    reg fifo_write_ptr;
    (* syn_ramstyle = "registers" *) reg [127:0] fifo_vector [0:1];
    (* syn_ramstyle = "registers" *) reg fifo_pool [0:1];
    (* syn_ramstyle = "registers" *) reg [15:0] fifo_tail_valid [0:1];
    (* syn_ramstyle = "registers" *) reg [31:0] fifo_tag [0:1];

    wire [1:0] mode_compute;
    wire [1:0] mode_load;
    assign mode_compute[0] = (pool_mode_known[0] === 1'b1)
        && (pool_mode_load[0] === 1'b0);
    assign mode_compute[1] = (pool_mode_known[1] === 1'b1)
        && (pool_mode_load[1] === 1'b0);
    assign mode_load[0] = (pool_mode_known[0] === 1'b1)
        && (pool_mode_load[0] === 1'b1);
    assign mode_load[1] = (pool_mode_known[1] === 1'b1)
        && (pool_mode_load[1] === 1'b1);

    reg selected_compute;
    wire selector_valid = req_packed_s1 || (req_selector[3:1] == 3'd0);
    always @* begin
        selected_compute = 1'b0;
        case (req_pool)
            1'b0: selected_compute = mode_compute[0];
            1'b1: selected_compute = mode_compute[1];
            default: selected_compute = 1'b0;
        endcase
    end

    // Occupied entries alone contribute owners; stale data in free slots do not.
    always @* begin
        pool_busy = 2'b00;
        if (pending_valid)
            pool_busy[pending_pool] = 1'b1;
        if (fifo_count != 2'd0)
            pool_busy[fifo_pool[fifo_read_ptr]] = 1'b1;
        if (fifo_count == 2'd2)
            pool_busy[fifo_pool[!fifo_read_ptr]] = 1'b1;
    end

    wire busy_mode_fault = (pool_busy[0] && !mode_compute[0])
        || (pool_busy[1] && !mode_compute[1]);
    // Invalid requests fault when presented, including while capacity is blocked.
    wire request_fault = (req_valid === 1'b1)
        && (!selected_compute || !selector_valid);
    wire fault_now = (rst_n === 1'b1) && (busy_mode_fault || request_fault);
    assign fault = fault_latched || fault_now;
    assign fault_state_only = fault_latched || ((rst_n === 1'b1) && busy_mode_fault);
    wire run_allowed = (rst_n === 1'b1) && (fault === 1'b0);

    assign rsp_valid_raw = (fifo_count != 2'd0);
    assign rsp_valid = run_allowed && rsp_valid_raw;
    assign rsp_vector = fifo_vector[fifo_read_ptr];
    assign rsp_pool = fifo_pool[fifo_read_ptr];
    assign rsp_tail_valid = fifo_tail_valid[fifo_read_ptr];
    assign rsp_tag = fifo_tag[fifo_read_ptr];
    wire response_pop = rsp_valid && (rsp_ready === 1'b1);
    wire fifo_can_push = (fifo_count < 2'd2) || response_pop;
    wire pending_push = run_allowed && pending_valid && fifo_can_push;

    // A free pending slot is the third credit even when both FIFO slots are full.
    // If it is occupied, that return must be pushed on the same read-accept edge.
    assign req_ready_raw = !pending_valid || (fifo_count < 2'd2) || (rsp_valid_raw && (rsp_ready === 1'b1));
    assign req_ready = run_allowed && (!pending_valid || fifo_can_push);
    wire request_accept = req_ready && (req_valid === 1'b1);

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}}
        & (~pool_busy) & mode_load;

    // Fixed per-unit slices avoid multiplying a dynamic unit index by the
    // ten-bit row-field width. Each unit has exactly one stripe/depth identity.
    // A selected COMPUTE pool cannot also expose its raw LOAD bus.
    genvar port_pool;
    genvar port_unit;
    generate
        for (port_pool=0; port_pool<2; port_pool=port_pool+1) begin : g_native_pool
            for (port_unit=0; port_unit<32; port_unit=port_unit+1) begin : g_native_unit
                localparam integer INDEX = port_pool*32 + port_unit;
                localparam integer STRIPE = port_unit/4;
                localparam [0:0] IS_DEPTH0 = (port_unit % 4) == 0;
                wire depth_a_hit = DEPTH0_ONLY ? IS_DEPTH0 : (req_depth_a == port_unit[1:0]);
                wire depth_b_hit = DEPTH0_ONLY ? IS_DEPTH0 : (req_depth_b == port_unit[1:0]);
                wire read_a = request_accept && (req_pool == port_pool[0])
                    && depth_a_hit && req_tail_valid[STRIPE];
                wire read_b = request_accept && (req_pool == port_pool[0])
                    && depth_b_hit && req_tail_valid[STRIPE+8];
                assign native_a_ce[INDEX] = read_a
                    || (loader_allowed[port_pool] && load_a_ce[INDEX]);
                assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                    : (loader_allowed[port_pool] ? load_a_row[INDEX*10 +: 10] : (read_a ? req_row_a : 10'b0));
                assign native_a_byte_enable[INDEX*2 +: 2] = loader_allowed[port_pool]
                    ? load_a_byte_enable[INDEX*2 +: 2] : 2'b0;
                assign native_a_write_data[INDEX*16 +: 16] = loader_allowed[port_pool]
                    ? load_a_write_data[INDEX*16 +: 16] : 16'b0;
                assign native_b_ce[INDEX] = read_b;
                assign native_b_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0 : (read_b ? req_row_b : 10'b0);
            end
        end
    endgenerate

    wire [127:0] pending_vector;
    genvar stripe;
    generate
        for (stripe = 0; stripe < 8; stripe = stripe + 1) begin : g_pack
            wire [15:0] a_word = DEPTH0_ONLY
                ? native_a_read_data[((POOL_PREMUXED ? 1'b0 : pending_pool)*32 + stripe*4)*16 +: 16]
                : native_a_read_data[((POOL_PREMUXED ? 1'b0 : pending_pool)*32 + stripe*4 + {30'b0,pending_depth_a})*16 +: 16];
            wire [15:0] b_word = DEPTH0_ONLY
                ? native_b_read_data[((POOL_PREMUXED ? 1'b0 : pending_pool)*32 + stripe*4)*16 +: 16]
                : native_b_read_data[((POOL_PREMUXED ? 1'b0 : pending_pool)*32 + stripe*4 + {30'b0,pending_depth_b})*16 +: 16];
            wire [7:0] a_byte = pending_selector[0] ? a_word[15:8] : a_word[7:0];
            wire [7:0] b_byte = pending_selector[0] ? b_word[15:8] : b_word[7:0];
            assign pending_vector[stripe*8 +: 8] = pending_tail_valid[stripe]
                ? (pending_packed_s1 ? {7'b0, a_word[pending_selector]} : a_byte)
                : 8'b0;
            assign pending_vector[(stripe+8)*8 +: 8] = pending_tail_valid[stripe+8]
                ? (pending_packed_s1 ? {7'b0, b_word[pending_selector]} : b_byte)
                : 8'b0;
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            fault_latched <= 1'b0;
            pending_valid <= 1'b0;
            fifo_count <= 2'd0;
            fifo_read_ptr <= 1'b0;
            fifo_write_ptr <= 1'b0;
        end else if (fault_now) begin
            // Fault freezes owners, pending DO, and queued payloads until reset.
            fault_latched <= 1'b1;
        end else if (!fault_latched) begin
            if (response_pop)
                fifo_read_ptr <= !fifo_read_ptr;

            if (pending_push) begin
                fifo_vector[fifo_write_ptr] <= pending_vector;
                fifo_pool[fifo_write_ptr] <= pending_pool;
                fifo_tail_valid[fifo_write_ptr] <= pending_tail_valid;
                fifo_tag[fifo_write_ptr] <= pending_tag;
                fifo_write_ptr <= !fifo_write_ptr;
            end

            case ({pending_push, response_pop})
                2'b10: fifo_count <= fifo_count + 2'd1;
                2'b01: fifo_count <= fifo_count - 2'd1;
                default: fifo_count <= fifo_count;
            endcase

            // New metadata wins over retiring metadata on simultaneous push/read.
            if (request_accept) begin
                pending_valid <= 1'b1;
                pending_pool <= req_pool;
                pending_depth_a <= req_depth_a;
                pending_depth_b <= req_depth_b;
                pending_selector <= req_selector;
                pending_packed_s1 <= req_packed_s1;
                pending_tail_valid <= req_tail_valid;
                pending_tag <= req_tag;
            end else if (pending_push) begin
                pending_valid <= 1'b0;
            end
        end
    end
endmodule
