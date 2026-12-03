// C3 M1B10 production candidate: independent twelve-lane DW3x3 windows.
// Single clock, mandatory synchronous active-low reset, binary inputs only.
// No functional DV/native timing/loaded-data or graph-ownership qualification.
//
// Core native ports permit final integration to share ONE unchanged source
// pool with PW/OCR formatters. Local DW layout uses units2*PE+row_parity;
// full source capacity remains a separate unchanged two32-unit pool boundary.
// Loader input slices have the same widths/ordering as eits_source_pool.
//
// Command geometry OH1..8, OW1..16, strides1/2 defines materialized-halo
// patchHp=(OH-1)*SH+3, patchWp=(OW-1)*SW+3. Row word-countWw=ceil(Wp/2).
// Caller supplies the loaded-valid source lease and channel-group identity.
// Tags base+y*OW+x are checked in33bits before any command side effect.
//
// A ring of three immutable272-bit row vectors perPE is1224bytes total.
// Initial gather starts ON command acceptance: Ww native read clocks, final
// return capture, registered vector fill, earliest response ACK atG+2.
// RefillSH1/2 uses ceil(Ww/2) read clocks, one/two fresh rows, A/B adjacent
// words per parity unit. Ring indices change instead of copying live rows.
// Row barriers intentionally give no read/issue overlap credit. Within a row
// registered response replacement on ACK permits II1 when ready stays high.
// Backpressure/fault holds payload and source owners; no finite stall bound.
// Reset aborts validity/owners, NOT native memory or cache/payload contents.
//
// Standalone top exports every native DO to preserve observability of the
// unchanged full64DPB pool, including units24..31/pool not read by DW.
// These raw buses have NO semantic valid/response/loaded identity. LOAD,
// reset and unread data are unqualified; use only rsp_activation with its
// accepted response. Final integration uses the core with one shared pool.
module eits_p10_dw_row_formatter_c3 (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,
    input wire cmd_valid,
    output wire cmd_ready,
    input wire cmd_pool,
    input wire [3:0] cmd_oh,
    input wire [4:0] cmd_ow,
    input wire cmd_stride_h2,
    input wire cmd_stride_w2,
    input wire [11:0] cmd_tail_valid,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1535:0] rsp_activation,
    output wire rsp_pool,
    output wire [3:0] rsp_pixel_y,
    output wire [4:0] rsp_pixel_x,
    output wire [11:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output wire [1:0] pool_busy,
    output wire busy,
    output wire fault,
    output wire [1023:0] raw_native_a_read_data,
    output wire [1023:0] raw_native_b_read_data
);
    wire [1:0] effective_mode_known;
    wire [1:0] effective_mode_load;
    wire [63:0] native_a_ce;
    wire [639:0] native_a_row;
    wire [127:0] native_a_byte_enable;
    wire [1023:0] native_a_write_data;
    wire [63:0] native_b_ce;
    wire [639:0] native_b_row;
    eits_p10_dw_row_formatter_core_c3 u_formatter (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_oh(cmd_oh), .cmd_ow(cmd_ow),
        .cmd_stride_h2(cmd_stride_h2), .cmd_stride_w2(cmd_stride_w2),
        .cmd_tail_valid(cmd_tail_valid), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(rsp_activation),
        .rsp_pool(rsp_pool), .rsp_pixel_y(rsp_pixel_y), .rsp_pixel_x(rsp_pixel_x),
        .rsp_tail_valid(rsp_tail_valid), .rsp_tag(rsp_tag),
        .pool_busy(pool_busy), .busy(busy), .fault(fault),
        .effective_mode_known(effective_mode_known), .effective_mode_load(effective_mode_load),
        .native_a_ce(native_a_ce), .native_a_row(native_a_row),
        .native_a_byte_enable(native_a_byte_enable), .native_a_write_data(native_a_write_data),
        .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(native_b_ce), .native_b_row(native_b_row),
        .native_b_read_data(raw_native_b_read_data)
    );
    eits_source_pool u_source_pool (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(effective_mode_known), .pool_mode_load(effective_mode_load),
        .port_a_ce(native_a_ce), .port_a_row(native_a_row),
        .port_a_byte_enable(native_a_byte_enable), .port_a_write_data(native_a_write_data),
        .port_a_read_data(raw_native_a_read_data),
        .port_b_ce(native_b_ce), .port_b_row(native_b_row),
        .port_b_read_data(raw_native_b_read_data)
    );
endmodule

// Pool-port-only formatter for eventual arbitration/integration. It allocates
// no DPB instances and makes no claim that several formatters own a pool at once.
/* verilator lint_off DECLFILENAME */
module eits_p10_dw_row_formatter_core_c3 #(
    // Only an integration that freezes validated geometry/tag before START
    // may enable this specialization. Standalone public commands keep checks.
    parameter TRUSTED_CAPTURED_COMMAND = 1'b0
) (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,
    input wire [63:0] load_a_ce,
    input wire [639:0] load_a_row,
    input wire [127:0] load_a_byte_enable,
    input wire [1023:0] load_a_write_data,

    input wire cmd_valid,
    output wire cmd_ready,
    input wire cmd_pool,
    input wire [3:0] cmd_oh,
    input wire [4:0] cmd_ow,
    input wire cmd_stride_h2,
    input wire cmd_stride_w2,
    input wire [11:0] cmd_tail_valid,
    input wire [31:0] cmd_base_tag,

    output wire rsp_valid,
    input wire rsp_ready,
    output wire [1535:0] rsp_activation,
    output wire rsp_pool,
    output wire [3:0] rsp_pixel_y,
    output wire [4:0] rsp_pixel_x,
    output wire [11:0] rsp_tail_valid,
    output wire [31:0] rsp_tag,
    output wire [1:0] pool_busy,
    output wire busy,
    output wire fault,

    output wire [1:0] effective_mode_known,
    output wire [1:0] effective_mode_load,
    output wire [63:0] native_a_ce,
    output wire [639:0] native_a_row,
    output wire [127:0] native_a_byte_enable,
    output wire [1023:0] native_a_write_data,
    input wire [1023:0] native_a_read_data,
    output wire [63:0] native_b_ce,
    output wire [639:0] native_b_row,
    input wire [1023:0] native_b_read_data
);
/* verilator lint_on DECLFILENAME */
    // DW intentionally never consumes these eight units/pool. The standalone
    // top exports their actual raw DO buses; these aliases add no fake read,
    // semantic validity, retained capacity logic or observable state.
    wire [255:0] unused_native_a_units_24_to_31 =
        {native_a_read_data[1023:896], native_a_read_data[511:384]};
    wire [255:0] unused_native_b_units_24_to_31 =
        {native_b_read_data[1023:896], native_b_read_data[511:384]};
    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_GATHER = 3'd1;
    localparam [2:0] ST_CAPTURE = 3'd2;
    localparam [2:0] ST_FILL = 3'd3;
    localparam [2:0] ST_ISSUE = 3'd4;

    reg [2:0] state_q;
    reg active_q;
    reg fault_q;
    reg pool_q;
    reg [3:0] oh_q;
    reg [4:0] ow_q;
    reg sh2_q;
    reg sw2_q;
    reg [4:0] words_q;
    reg [11:0] tail_q;
    reg [3:0] pixel_y_q;
    reg [4:0] pixel_x_q;
    reg [31:0] tag_q;
    reg [1535:0] vector_q;
    reg vector_valid_q;
    reg [1:0] top_slot_q;

    reg gather_initial_q;
    reg [4:0] gather_word_q;
    reg gather_use_even_q;
    reg gather_use_odd_q;
    reg [9:0] gather_base_even_q;
    reg [9:0] gather_base_odd_q;
    reg [1:0] gather_slot_even_q;
    reg [1:0] gather_slot_odd_q;
    // Next fresh patch-local row: parity and floor(ys/2)*Ww base.
    // Incremental bases avoid a variable address multiplication.
    reg fresh_parity_q;
    reg [9:0] fresh_base_q;

    // Pending native return identity, ordered evenA/evenB/oddA/oddB.
    reg pending_valid_q;
    reg pending_pool_q;
    reg [3:0] pending_ports_q;
    reg [7:0] pending_slots_q;
    reg [19:0] pending_words_q;

    function [1:0] ring_next;
        input [1:0] value;
        begin
            case (value)
                2'd0: ring_next = 2'd1;
                2'd1: ring_next = 2'd2;
                default: ring_next = 2'd0; // valid ring input2; upsets unqualified
            endcase
        end
    endfunction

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

    wire [3:0] cmd_oh_minus_one = cmd_oh - 4'd1;
    wire [4:0] cmd_ow_minus_one = cmd_ow - 5'd1;
    wire [5:0] cmd_patch_h = (cmd_stride_h2
        ? {1'b0, cmd_oh_minus_one, 1'b0} : {2'b0, cmd_oh_minus_one}) + 6'd3;
    wire [6:0] cmd_patch_w = (cmd_stride_w2
        ? {1'b0, cmd_ow_minus_one, 1'b0} : {2'b0, cmd_ow_minus_one}) + 7'd3;
    wire [5:0] cmd_words = cmd_patch_w[6:1] + {5'b0, cmd_patch_w[0]};
    // Bounded shift/add span, not an inferred variable geometry multiplier.
    wire [8:0] cmd_pixels =
        (cmd_oh[0] ? {4'b0, cmd_ow} : 9'd0)
        + (cmd_oh[1] ? {3'b0, cmd_ow, 1'b0} : 9'd0)
        + (cmd_oh[2] ? {2'b0, cmd_ow, 2'b0} : 9'd0)
        + (cmd_oh[3] ? {1'b0, cmd_ow, 3'b0} : 9'd0);
    // Legal OH/OW imply N=cmd_pixels in 1..128. Then base+N-1 has no
    // 32-bit wrap iff the top25 base bits are not all one, or the low7
    // bits fit the remaining room. Geometry checks below remain mandatory.
    wire [7:0] cmd_tag_room = 8'd128-cmd_pixels[7:0];
    wire unused_cmd_pixels_high = cmd_pixels[8]; // Only malformed geometry sets it.
    wire command_tag_valid = !( &cmd_base_tag[31:7])
        || ({1'b0,cmd_base_tag[6:0]} <= cmd_tag_room);
    wire command_geometry_valid = (cmd_oh >= 4'd1) && (cmd_oh <= 4'd8)
        && (cmd_ow >= 5'd1) && (cmd_ow <= 5'd16)
        && (cmd_patch_h <= 6'd17) && (cmd_patch_w <= 7'd33)
        && (cmd_words <= 6'd17) && command_tag_valid;
    wire selected_compute = cmd_pool ? mode_compute[1] : mode_compute[0];
    assign pool_busy = active_q ? (pool_q ? 2'b10 : 2'b01) : 2'b00;
    wire busy_mode_fault = (pool_busy[0] && !mode_compute[0])
        || (pool_busy[1] && !mode_compute[1]);
    // A presented malformed command faults even while the active job is busy.
    wire command_fault = (cmd_valid === 1'b1)
        && ((!TRUSTED_CAPTURED_COMMAND && !command_geometry_valid) || !selected_compute);
    wire fault_now = (rst_n === 1'b1) && (busy_mode_fault || command_fault);
    assign fault = fault_q || fault_now;
    wire run_allowed = (rst_n === 1'b1) && (fault === 1'b0);
    assign busy = active_q || fault;
    assign cmd_ready = run_allowed && !active_q;
    wire command_accept = cmd_ready && (cmd_valid === 1'b1);

    assign rsp_valid = run_allowed && vector_valid_q;
    assign rsp_activation = vector_q;
    assign rsp_pool = pool_q;
    assign rsp_pixel_y = pixel_y_q;
    assign rsp_pixel_x = pixel_x_q;
    assign rsp_tail_valid = tail_q;
    assign rsp_tag = tag_q;
    wire response_accept = rsp_valid && (rsp_ready === 1'b1);
    wire [5:0] next_x = {1'b0, pixel_x_q} + 6'd1;
    wire [4:0] next_y = {1'b0, pixel_y_q} + 5'd1;
    wire more_columns = next_x < {1'b0, ow_q};
    wire more_rows = next_y < {1'b0, oh_q};

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}} & (~pool_busy) & mode_load;
    wire read_issue = command_accept
        || (run_allowed && active_q && (state_q == ST_GATHER));
    // Address planning is independent of acceptance/fault qualification. All
    // enabled read tuples are identical; CE0 rows never authorize a transfer.
    wire plan_command = (cmd_valid === 1'b1) && !active_q;
    wire plan_initial = plan_command || gather_initial_q;
    wire plan_pool = plan_command ? cmd_pool : pool_q;
    wire [11:0] plan_tail = plan_command ? cmd_tail_valid : tail_q;
    wire [4:0] plan_words = plan_command ? cmd_words[4:0] : words_q;
    wire [4:0] plan_word = plan_command ? 5'd0 : gather_word_q;
    wire [5:0] plan_next_word = {1'b0, plan_word} + 6'd1;
    wire second_word_live = plan_next_word < {1'b0, plan_words};
    wire [5:0] refill_next_cursor = {1'b0, plan_word} + 6'd2;
    wire last_read = plan_initial
        ? (plan_next_word >= {1'b0, plan_words})
        : (refill_next_cursor >= {1'b0, plan_words});

    reg [3:0] plan_ports;
    reg [39:0] plan_rows;
    reg [7:0] plan_slots;
    reg [19:0] plan_cache_words;
    always @* begin
        plan_ports = 4'b0000;
        plan_rows = 40'b0;
        plan_slots = 8'b0;
        plan_cache_words = 20'b0;
        if (plan_initial) begin
            // Patch-local row0/2 share evenunit, row1 uses oddunitA.
            plan_ports = 4'b0111;
            plan_rows[0 +: 10] = {5'b0, plan_word};
            plan_rows[10 +: 10] = {5'b0, plan_words} + {5'b0, plan_word};
            plan_rows[20 +: 10] = {5'b0, plan_word};
            plan_slots[0 +: 2] = 2'd0;
            plan_slots[2 +: 2] = 2'd2;
            plan_slots[4 +: 2] = 2'd1;
            plan_cache_words[0 +: 5] = plan_word;
            plan_cache_words[5 +: 5] = plan_word;
            plan_cache_words[10 +: 5] = plan_word;
        end else begin
            plan_ports[0] = gather_use_even_q;
            plan_ports[1] = gather_use_even_q && second_word_live;
            plan_ports[2] = gather_use_odd_q;
            plan_ports[3] = gather_use_odd_q && second_word_live;
            // Accepted geometry bounds every native address to0..152.
            // Bases grow byWw only on a fresh odd->even row transition;
            // sourceHp<=17, Ww<=17, so these ten-bit sums never wrap.
            plan_rows[0 +: 10] = gather_base_even_q + {5'b0, plan_word};
            plan_rows[10 +: 10] = gather_base_even_q + {5'b0, plan_word} + 10'd1;
            plan_rows[20 +: 10] = gather_base_odd_q + {5'b0, plan_word};
            plan_rows[30 +: 10] = gather_base_odd_q + {5'b0, plan_word} + 10'd1;
            plan_slots[0 +: 2] = gather_slot_even_q;
            plan_slots[2 +: 2] = gather_slot_even_q;
            plan_slots[4 +: 2] = gather_slot_odd_q;
            plan_slots[6 +: 2] = gather_slot_odd_q;
            plan_cache_words[0 +: 5] = plan_word;
            plan_cache_words[5 +: 5] = plan_next_word[4:0];
            plan_cache_words[10 +: 5] = plan_word;
            plan_cache_words[15 +: 5] = plan_next_word[4:0];
        end
    end

    // Constant unit slices: no dynamic unit-index times ten-bit bus slicing.
    // LOAD and a selected COMPUTE read cannot overlap in the same pool.
    genvar p;
    genvar u;
    generate
        for (p=0; p<2; p=p+1) begin : g_native_pool
            for (u=0; u<32; u=u+1) begin : g_native_unit
                localparam integer INDEX = p*32 + u;
                wire loader_plan = mode_load[p] && !pool_busy[p];
                if (u < 24) begin : g_dw_unit
                    localparam integer LANE = u/2;
                    localparam integer PORT_A = (u%2)*2;
                    localparam integer PORT_B = PORT_A+1;
                    wire read_a = read_issue && (plan_pool == p[0])
                        && plan_tail[LANE] && plan_ports[PORT_A];
                    wire read_b = read_issue && (plan_pool == p[0])
                        && plan_tail[LANE] && plan_ports[PORT_B];
                    assign native_a_ce[INDEX] = read_a
                        || (loader_allowed[p] && load_a_ce[INDEX]);
                    assign native_a_row[INDEX*10 +: 10] = loader_plan
                        ? load_a_row[INDEX*10 +: 10] : plan_rows[PORT_A*10 +: 10];
                    assign native_b_ce[INDEX] = read_b;
                    assign native_b_row[INDEX*10 +: 10] = plan_rows[PORT_B*10 +: 10];
                end else begin : g_other_unit
                    assign native_a_ce[INDEX] = loader_allowed[p] && load_a_ce[INDEX];
                    assign native_a_row[INDEX*10 +: 10] = loader_plan
                        ? load_a_row[INDEX*10 +: 10] : 10'b0;
                    assign native_b_ce[INDEX] = 1'b0;
                    assign native_b_row[INDEX*10 +: 10] = 10'b0;
                end
                assign native_a_byte_enable[INDEX*2 +: 2] = loader_allowed[p]
                    ? load_a_byte_enable[INDEX*2 +: 2] : 2'b00;
                assign native_a_write_data[INDEX*16 +: 16] = loader_allowed[p]
                    ? load_a_write_data[INDEX*16 +: 16] : 16'b0;
            end
        end
    endgenerate

    wire capture_return = run_allowed && pending_valid_q;
    wire [1:0] middle_slot = ring_next(top_slot_q);
    wire [1:0] bottom_slot = ring_next(middle_slot);
    wire [4:0] pack_column = ((state_q == ST_ISSUE) && more_columns) ? next_x[4:0] : 5'd0;
    wire [5:0] pack_source_x = sw2_q ? {pack_column, 1'b0} : {1'b0, pack_column};
    wire [8:0] pack_bit_offset = {pack_source_x, 3'b0};
    wire [9791:0] cache_rows_flat;

    // ---------------------------------------------------------------- C3 tap-window read
    // The canonical core extracts a 24-bit window from a 272-bit row register with a
    // byte-granular variable part-select (c3_taps(row, pack_bit_offset)).  Mapped to LUTs that
    // is a 34-way x 24-bit barrel mux per row (three rows per lane, twelve lanes): measured
    // 19.3k LUT (DW) / 12.9k LUT (STEM) of the whole block.  The window is byte aligned, so
    // it always spans exactly TWO 16-bit words of the row: word w = byte>>1 and w+1, shifted
    // by 0 or 8 bits.  Reading the two words by index and shifting once is bit-identical for
    // every legal byte offset and costs a 17:1 x 16-bit mux plus one 8-bit mux level instead.
    // Legal offsets: DW x = 0..30, STEM x = 0..30 (word aligned).  The w == 16 guard covers
    // the unreachable byte 33 of the row without an out-of-range part-select.
    function [23:0] c3_taps;
        input [271:0] row;
        input [8:0]   off;
        reg   [4:0]   w;
        reg   [15:0]  wa, wb;
        begin
            w = off[8:4];
            case (w)
                5'd0:  wa = row[0   +: 16];
                5'd1:  wa = row[16  +: 16];
                5'd2:  wa = row[32  +: 16];
                5'd3:  wa = row[48  +: 16];
                5'd4:  wa = row[64  +: 16];
                5'd5:  wa = row[80  +: 16];
                5'd6:  wa = row[96  +: 16];
                5'd7:  wa = row[112 +: 16];
                5'd8:  wa = row[128 +: 16];
                5'd9:  wa = row[144 +: 16];
                5'd10: wa = row[160 +: 16];
                5'd11: wa = row[176 +: 16];
                5'd12: wa = row[192 +: 16];
                5'd13: wa = row[208 +: 16];
                5'd14: wa = row[224 +: 16];
                5'd15: wa = row[240 +: 16];
                default: wa = row[256 +: 16];
            endcase
            case (w)
                5'd0:  wb = row[16  +: 16];
                5'd1:  wb = row[32  +: 16];
                5'd2:  wb = row[48  +: 16];
                5'd3:  wb = row[64  +: 16];
                5'd4:  wb = row[80  +: 16];
                5'd5:  wb = row[96  +: 16];
                5'd6:  wb = row[112 +: 16];
                5'd7:  wb = row[128 +: 16];
                5'd8:  wb = row[144 +: 16];
                5'd9:  wb = row[160 +: 16];
                5'd10: wb = row[176 +: 16];
                5'd11: wb = row[192 +: 16];
                5'd12: wb = row[208 +: 16];
                5'd13: wb = row[224 +: 16];
                5'd14: wb = row[240 +: 16];
                5'd15: wb = row[256 +: 16];
                default: wb = 16'd0;
            endcase
            c3_taps = ({8'd0, wb, wa} >> {5'd0, off[3], 3'b0});
        end
    endfunction
    wire [1535:0] packed_vector;
    wire [50:0] cache_word_write_enable;

    // Decode immutable pending metadata once, shared across all twelve lanes.
    // Each fixed word owns16bits of storage. C3 M1B22 shares the payload by
    // slot/parity for internally generated metadata. Private upset tuples
    // are unqualified; all external malformed-command fault guards remain.
    // Word indices17..31 or row-slot3 match no storage and therefore have no
    // effect, just like a wholly out-of-range original indexed part-select.
    genvar write_slot;
    genvar write_word;
    generate
        for (write_slot=0; write_slot<3; write_slot=write_slot+1) begin : g_write_slot
            for (write_word=0; write_word<17; write_word=write_word+1) begin : g_write_word
                localparam integer WORD_INDEX = write_slot*17 + write_word;
                wire [3:0] hits;
                assign hits[0] = pending_ports_q[0]
                    && (pending_slots_q[0 +: 2] == write_slot[1:0])
                    && (pending_words_q[0 +: 5] == write_word[4:0]);
                assign hits[1] = pending_ports_q[1]
                    && (pending_slots_q[2 +: 2] == write_slot[1:0])
                    && (pending_words_q[5 +: 5] == write_word[4:0]);
                assign hits[2] = pending_ports_q[2]
                    && (pending_slots_q[4 +: 2] == write_slot[1:0])
                    && (pending_words_q[10 +: 5] == write_word[4:0]);
                assign hits[3] = pending_ports_q[3]
                    && (pending_slots_q[6 +: 2] == write_slot[1:0])
                    && (pending_words_q[15 +: 5] == write_word[4:0]);
                assign cache_word_write_enable[WORD_INDEX] = capture_return && (|hits);
            end
        end
    endgenerate

    genvar lane;
    genvar slot;
    genvar word;
    generate
        for (lane=0; lane<12; lane=lane+1) begin : g_lane
            // Only a two-pool mux selects each fixed native unit's return.
            wire [63:0] returned_words;
            assign returned_words[0 +: 16] = pending_pool_q
                ? native_a_read_data[(32+lane*2)*16 +: 16] : native_a_read_data[(lane*2)*16 +: 16];
            assign returned_words[16 +: 16] = pending_pool_q
                ? native_b_read_data[(32+lane*2)*16 +: 16] : native_b_read_data[(lane*2)*16 +: 16];
            assign returned_words[32 +: 16] = pending_pool_q
                ? native_a_read_data[(33+lane*2)*16 +: 16] : native_a_read_data[(1+lane*2)*16 +: 16];
            assign returned_words[48 +: 16] = pending_pool_q
                ? native_b_read_data[(33+lane*2)*16 +: 16] : native_b_read_data[(1+lane*2)*16 +: 16];
            for (slot=0; slot<3; slot=slot+1) begin : g_cache_row
                wire [271:0] row_q;
                wire [31:0] shared_write_data;
                localparam integer INITIAL_PORT = slot == 0 ? 0 : slot == 1 ? 2 : 1;
                // Initial reads place the same word in rows0/1/2 from ports
                // 0/2/1, respectively. Refill A uses even words and B odd.
                // Phase is stable through every pending capture: it changes
                // only at a row's final ACK, after all returns are drained.
                assign shared_write_data[15:0] = gather_initial_q
                    ? returned_words[INITIAL_PORT*16 +: 16]
                    : (pending_ports_q[2] && pending_slots_q[4 +: 2] == slot[1:0])
                        ? returned_words[32 +: 16] : returned_words[0 +: 16];
                assign shared_write_data[31:16] = gather_initial_q
                    ? returned_words[INITIAL_PORT*16 +: 16]
                    : (pending_ports_q[3] && pending_slots_q[6 +: 2] == slot[1:0])
                        ? returned_words[48 +: 16] : returned_words[16 +: 16];
                assign cache_rows_flat[(lane*3+slot)*272 +: 272] = row_q;
                for (word=0; word<17; word=word+1) begin : g_word
                    localparam integer WORD_INDEX = slot*17 + word;
                    reg [15:0] word_q;
                    wire [15:0] write_value = shared_write_data[(word%2)*16 +: 16];
                    assign row_q[word*16 +: 16] = word_q;
                    // No reset/clear or data-copy stage. Only this constant
                    // word changes; all other words keep their existing bits.
                    always @(posedge clk) begin
                        if (tail_q[lane] && cache_word_write_enable[WORD_INDEX])
                            word_q <= write_value;
                    end
                end
            end
            wire [271:0] row0 = cache_rows_flat[(lane*3)*272 +: 272];
            wire [271:0] row1 = cache_rows_flat[(lane*3+1)*272 +: 272];
            wire [271:0] row2 = cache_rows_flat[(lane*3+2)*272 +: 272];
            // Fixed-row extraction commutes with the ring selection. Select
            // only the24 payload bits rather than multiplexing272-bit rows.
            wire [23:0] row0_taps = c3_taps(row0, pack_bit_offset);
            wire [23:0] row1_taps = c3_taps(row1, pack_bit_offset);
            wire [23:0] row2_taps = c3_taps(row2, pack_bit_offset);
            wire [23:0] top_taps = top_slot_q == 2'd0 ? row0_taps : top_slot_q == 2'd1 ? row1_taps : row2_taps;
            wire [23:0] middle_taps = middle_slot == 2'd0 ? row0_taps : middle_slot == 2'd1 ? row1_taps : row2_taps;
            wire [23:0] bottom_taps = bottom_slot == 2'd0 ? row0_taps : bottom_slot == 2'd1 ? row1_taps : row2_taps;
            assign packed_vector[lane*128 +: 128] = tail_q[lane]
                ? {56'b0, bottom_taps, middle_taps, top_taps} : 128'b0;
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            state_q <= ST_IDLE;
            active_q <= 1'b0;
            fault_q <= 1'b0;
            vector_valid_q <= 1'b0;
            pending_valid_q <= 1'b0;
            top_slot_q <= 2'd0;
        end else if (fault_now) begin
            // Freeze cache/output/pending ownership until the common reset.
            fault_q <= 1'b1;
        end else if (!fault_q) begin
            pending_valid_q <= read_issue;
            if (read_issue) begin
                pending_pool_q <= plan_pool;
                pending_ports_q <= plan_ports;
                pending_slots_q <= plan_slots;
                pending_words_q <= plan_cache_words;
            end
            if (command_accept) begin
                active_q <= 1'b1;
                pool_q <= cmd_pool;
                oh_q <= cmd_oh;
                ow_q <= cmd_ow;
                sh2_q <= cmd_stride_h2;
                sw2_q <= cmd_stride_w2;
                words_q <= cmd_words[4:0];
                tail_q <= cmd_tail_valid;
                pixel_y_q <= 4'd0;
                pixel_x_q <= 5'd0;
                tag_q <= cmd_base_tag;
                vector_valid_q <= 1'b0;
                top_slot_q <= 2'd0;
                gather_initial_q <= 1'b1;
                gather_word_q <= 5'd1;
                fresh_parity_q <= 1'b1; // first fresh row3
                fresh_base_q <= {5'b0, cmd_words[4:0]};
                state_q <= (cmd_words == 6'd1) ? ST_CAPTURE : ST_GATHER;
            end else begin
                case (state_q)
                    ST_GATHER: begin
                        if (read_issue) begin
                            if (last_read)
                                state_q <= ST_CAPTURE;
                            else if (gather_initial_q)
                                gather_word_q <= plan_next_word[4:0];
                            else
                                gather_word_q <= refill_next_cursor[4:0];
                        end
                    end
                    ST_CAPTURE: begin
                        // Last native DO is captured into the cache on this
                        // edge. Fill is deliberately on the following edge.
                        state_q <= ST_FILL;
                    end
                    ST_FILL: begin
                        vector_q <= packed_vector;
                        vector_valid_q <= 1'b1;
                        state_q <= ST_ISSUE;
                    end
                    ST_ISSUE: begin
                        if (response_accept) begin
                            if (more_columns) begin
                                vector_q <= packed_vector;
                                pixel_x_q <= next_x[4:0];
                                tag_q <= tag_q + 32'd1;
                            end else if (more_rows) begin
                                vector_valid_q <= 1'b0;
                                pixel_x_q <= 5'd0;
                                pixel_y_q <= next_y[3:0];
                                tag_q <= tag_q + 32'd1;
                                gather_initial_q <= 1'b0;
                                gather_word_q <= 5'd0;
                                if (sh2_q) begin
                                    gather_use_even_q <= 1'b1;
                                    gather_use_odd_q <= 1'b1;
                                    if (fresh_parity_q) begin
                                        gather_base_odd_q <= fresh_base_q;
                                        gather_slot_odd_q <= top_slot_q;
                                        gather_base_even_q <= fresh_base_q + {5'b0, words_q};
                                        gather_slot_even_q <= ring_next(top_slot_q);
                                    end else begin
                                        gather_base_even_q <= fresh_base_q;
                                        gather_slot_even_q <= top_slot_q;
                                        gather_base_odd_q <= fresh_base_q;
                                        gather_slot_odd_q <= ring_next(top_slot_q);
                                    end
                                    fresh_base_q <= fresh_base_q + {5'b0, words_q};
                                    top_slot_q <= ring_next(ring_next(top_slot_q));
                                end else begin
                                    gather_use_even_q <= !fresh_parity_q;
                                    gather_use_odd_q <= fresh_parity_q;
                                    gather_base_even_q <= fresh_base_q;
                                    gather_base_odd_q <= fresh_base_q;
                                    gather_slot_even_q <= top_slot_q;
                                    gather_slot_odd_q <= top_slot_q;
                                    if (fresh_parity_q)
                                        fresh_base_q <= fresh_base_q + {5'b0, words_q};
                                    fresh_parity_q <= !fresh_parity_q;
                                    top_slot_q <= ring_next(top_slot_q);
                                end
                                state_q <= ST_GATHER;
                            end else begin
                                vector_valid_q <= 1'b0;
                                active_q <= 1'b0;
                                state_q <= ST_IDLE;
                            end
                        end
                    end
                    default: begin
                        // IDLE waits for a command; internal upset behavior is
                        // outside this defined-reset/binary-input candidate.
                    end
                endcase
            end
        end
    end
endmodule
