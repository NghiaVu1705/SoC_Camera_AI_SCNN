// C3 M1B14 fixed stem R1 production candidate; binary single-clock inputs.
// Exactly OH8/OW16/SH2/SW2, materialized patch17x33 S8, RGB3 or gray1.
// Dense8x4 layout: native unit=pool*32+4*channel, row=ys*17+word.
// The caller binds loaded source lease, frozen graph, job and OC-group identity.
// A 32-bit module tag is not full-frame provenance. No OC reuse is credited.
//
// Five immutable34-byte rows per channel: current3 plus reserved spare2,
// fixed510-byte cache. Cold reads26 pairs: command/read0, capture26,
// fill27, earliest MAC-input ACK28. The first accepted block of each row
// except row7 starts seventeen paired-word prefetch clocks on that SAME edge.
// Current rows remain pinned until last pixel/last K ACK. Rotation uses
// {c0,c1,c2;f0,f1}->{c2,f0,f1;c0,c1}, never copying a row's data.
// A fully captured future before that ACK permits same-edge next-row fill.
// Otherwise the final capture, fill and next ACK drain in that order.
// Continuous-ready row gaps are RGB0 / gray3, not a sink-stall bound.
//
// Flattened OIHW RGB27 taps are16 then11+5zero; gray9+7zero. Tap byte33
// (the high byte of word16) is never semantic. Output/tag/flags hold under
// backpressure. Reset aborts validity/owners, NOT native/cache/vector data.
// Busy-mode or malformed-command fault immediately disables CE/capture/ACK;
// sticky fault requires reset. No functional/native-timing qualification.
//
// The core exposes only pool ports for eventual ONE shared source pool.
// Standalone wrapper keeps the unchanged full64DPB pool and exports all raw
// DO bits. Those raw buses carry no semantic-valid or loaded-lease identity.
module eits_stem_row_formatter (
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
    input wire cmd_gray,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_activation,
    output wire rsp_pool,
    output wire rsp_gray,
    output wire [2:0] rsp_pixel_y,
    output wire [3:0] rsp_pixel_x,
    output wire rsp_k_block,
    output wire rsp_first,
    output wire rsp_last,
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
    eits_stem_row_formatter_core u_formatter (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_gray(cmd_gray), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(rsp_activation),
        .rsp_pool(rsp_pool), .rsp_gray(rsp_gray),
        .rsp_pixel_y(rsp_pixel_y), .rsp_pixel_x(rsp_pixel_x),
        .rsp_k_block(rsp_k_block), .rsp_first(rsp_first), .rsp_last(rsp_last),
        .rsp_tag(rsp_tag), .pool_busy(pool_busy), .busy(busy), .fault(fault),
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

// Port-only core; no private DPB allocation or shared-owner arbitration claim.
/* verilator lint_off DECLFILENAME */
module eits_stem_row_formatter_core (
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
    input wire cmd_gray,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_activation,
    output wire rsp_pool,
    output wire rsp_gray,
    output wire [2:0] rsp_pixel_y,
    output wire [3:0] rsp_pixel_x,
    output wire rsp_k_block,
    output wire rsp_first,
    output wire rsp_last,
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
    // Only units0/4/8 per pool are stem read sources. Other raw DO bits are
    // exported unchanged by the wrapper, without a fake semantic read/valid.
    wire [927:0] unused_native_a_other_units =
        {native_a_read_data[1023:656], native_a_read_data[639:592],
         native_a_read_data[575:528], native_a_read_data[511:144],
         native_a_read_data[127:80], native_a_read_data[63:16]};
    wire [927:0] unused_native_b_other_units =
        {native_b_read_data[1023:656], native_b_read_data[639:592],
         native_b_read_data[575:528], native_b_read_data[511:144],
         native_b_read_data[127:80], native_b_read_data[63:16]};

    localparam [2:0] ST_IDLE = 3'd0;
    localparam [2:0] ST_COLD_READ = 3'd1;
    localparam [2:0] ST_COLD_CAPTURE = 3'd2;
    localparam [2:0] ST_FILL = 3'd3;
    localparam [2:0] ST_ISSUE = 3'd4;
    localparam [2:0] ST_WAIT_FUTURE = 3'd5;
    reg [2:0] state_q;
    reg active_q;
    reg fault_q;
    reg pool_q;
    reg gray_q;
    reg [2:0] pixel_y_q;
    reg [3:0] pixel_x_q;
    reg block_q;
    reg [31:0] tag_q;
    reg [127:0] vector_q;
    reg vector_valid_q;

    // Slots encode storage identity, not data movement. Spare slots never
    // alias current slots in the reachable reset/command/rotation sequence.
    reg [2:0] current0_q;
    reg [2:0] current1_q;
    reg [2:0] current2_q;
    reg [2:0] future0_q;
    reg [2:0] future1_q;
    reg [9:0] cold_address_q;
    reg [2:0] cold_slot_q;
    reg [4:0] cold_word_q;
    reg prefetch_active_q;
    reg [4:0] prefetch_word_q;
    reg [9:0] fresh0_base_q;
    reg [9:0] fresh1_base_q;
    reg future_complete_q;

    // Exactly one pending native pair, common across the live channels.
    // B has priority over A for any internal binary metadata collision.
    reg pending_valid_q;
    reg pending_pool_q;
    reg [1:0] pending_ports_q;
    reg [5:0] pending_slots_q;
    reg [9:0] pending_words_q;
    reg pending_prefetch_last_q;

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
    wire command_tag_valid = cmd_base_tag <= 32'hffffff80;
    wire selected_compute = cmd_pool ? mode_compute[1] : mode_compute[0];
    assign pool_busy = active_q ? (pool_q ? 2'b10 : 2'b01) : 2'b00;
    wire busy_mode_fault = (pool_busy[0] && !mode_compute[0])
        || (pool_busy[1] && !mode_compute[1]);
    wire command_fault = (cmd_valid === 1'b1)
        && (!command_tag_valid || !selected_compute);
    wire fault_now = (rst_n === 1'b1) && (busy_mode_fault || command_fault);
    assign fault = fault_q || fault_now;
    wire run_allowed = (rst_n === 1'b1) && (fault === 1'b0);
    assign busy = active_q || fault;
    assign cmd_ready = run_allowed && !active_q;
    wire command_accept = cmd_ready && (cmd_valid === 1'b1);

    assign rsp_valid = run_allowed && vector_valid_q;
    assign rsp_activation = vector_q;
    assign rsp_pool = pool_q;
    assign rsp_gray = gray_q;
    assign rsp_pixel_y = pixel_y_q;
    assign rsp_pixel_x = pixel_x_q;
    assign rsp_k_block = block_q;
    assign rsp_first = !block_q;
    assign rsp_last = gray_q || block_q;
    assign rsp_tag = tag_q;
    wire response_accept = rsp_valid && (rsp_ready === 1'b1);
    wire last_column = pixel_x_q == 4'd15;
    wire last_row = pixel_y_q == 3'd7;
    wire last_block = gray_q || block_q;
    wire prefetch_start = response_accept && (pixel_x_q == 4'd0)
        && !block_q && !last_row && !prefetch_active_q && !future_complete_q;

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}} & (~pool_busy) & mode_load;
    wire cold_issue = command_accept
        || (run_allowed && active_q && (state_q == ST_COLD_READ));
    wire prefetch_issue = run_allowed && active_q
        && (prefetch_start || prefetch_active_q);
    wire read_issue = cold_issue || prefetch_issue;
    wire plan_pool = command_accept ? cmd_pool : pool_q;
    wire plan_gray = command_accept ? cmd_gray : gray_q;

    // Bounded cursor advancement across odd17-word rows. Native cold word
    // addresses0..50 grow by2; cursor rollover16->0 carries the row slot.
    wire [2:0] cold_b_slot = cold_word_q == 5'd16
        ? cold_slot_q + 3'd1 : cold_slot_q;
    wire [4:0] cold_b_word = cold_word_q == 5'd16
        ? 5'd0 : cold_word_q + 5'd1;
    wire [2:0] cold_next_slot = cold_b_word == 5'd16
        ? cold_b_slot + 3'd1 : cold_b_slot;
    wire [4:0] cold_next_word = cold_b_word == 5'd16
        ? 5'd0 : cold_b_word + 5'd1;
    wire cold_last = !command_accept && (cold_address_q == 10'd50);
    wire [4:0] plan_prefetch_word = prefetch_start ? 5'd0 : prefetch_word_q;
    wire prefetch_last = prefetch_issue && (plan_prefetch_word == 5'd16);
    wire [1:0] plan_ports = cold_issue
        ? (cold_last ? 2'b01 : 2'b11) : 2'b11;
    wire [9:0] plan_a_row = cold_issue
        ? (command_accept ? 10'd0 : cold_address_q)
        : fresh0_base_q + {5'b0, plan_prefetch_word};
    wire [9:0] plan_b_row = cold_issue
        ? (command_accept ? 10'd1 : cold_address_q + 10'd1)
        : fresh1_base_q + {5'b0, plan_prefetch_word};
    wire [2:0] plan_a_slot = cold_issue
        ? (command_accept ? 3'd0 : cold_slot_q) : future0_q;
    wire [2:0] plan_b_slot = cold_issue
        ? (command_accept ? 3'd0 : cold_b_slot) : future1_q;
    wire [4:0] plan_a_word = cold_issue
        ? (command_accept ? 5'd0 : cold_word_q) : plan_prefetch_word;
    wire [4:0] plan_b_word = cold_issue
        ? (command_accept ? 5'd1 : cold_b_word) : plan_prefetch_word;

    // Fixed slices exclude dynamic unit*row-width decoding and preserve full
    // loader access to every otherwise-unused unit in a separate idle pool.
    genvar p;
    genvar u;
    generate
        for (p=0; p<2; p=p+1) begin : g_native_pool
            for (u=0; u<32; u=u+1) begin : g_native_unit
                localparam integer INDEX = p*32 + u;
                if ((u == 0) || (u == 4) || (u == 8)) begin : g_stem_unit
                    localparam integer CHANNEL = u/4;
                    wire channel_live = (CHANNEL == 0) || !plan_gray;
                    wire read_a = read_issue && (plan_pool == p[0])
                        && channel_live && plan_ports[0];
                    wire read_b = read_issue && (plan_pool == p[0])
                        && channel_live && plan_ports[1];
                    assign native_a_ce[INDEX] = read_a
                        || (loader_allowed[p] && load_a_ce[INDEX]);
                    assign native_a_row[INDEX*10 +: 10] = loader_allowed[p]
                        ? load_a_row[INDEX*10 +: 10] : (read_a ? plan_a_row : 10'b0);
                    assign native_b_ce[INDEX] = read_b;
                    assign native_b_row[INDEX*10 +: 10] = read_b ? plan_b_row : 10'b0;
                end else begin : g_other_unit
                    assign native_a_ce[INDEX] = loader_allowed[p] && load_a_ce[INDEX];
                    assign native_a_row[INDEX*10 +: 10] = loader_allowed[p]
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
    wire [84:0] cache_word_write_enable;
    wire [84:0] cache_word_select_b;
    genvar write_slot;
    genvar write_word;
    generate
        for (write_slot=0; write_slot<5; write_slot=write_slot+1) begin : g_write_slot
            for (write_word=0; write_word<17; write_word=write_word+1) begin : g_write_word
                localparam integer WORD_INDEX = write_slot*17 + write_word;
                wire hit_a = pending_ports_q[0]
                    && (pending_slots_q[0 +: 3] == write_slot[2:0])
                    && (pending_words_q[0 +: 5] == write_word[4:0]);
                wire hit_b = pending_ports_q[1]
                    && (pending_slots_q[3 +: 3] == write_slot[2:0])
                    && (pending_words_q[5 +: 5] == write_word[4:0]);
                assign cache_word_write_enable[WORD_INDEX] = capture_return && (hit_a || hit_b);
                assign cache_word_select_b[WORD_INDEX] = hit_b;
            end
        end
    endgenerate

    // Replacement payload chooses next K/pixel without changing the held
    // output. Row-boundary pack uses OLD retained-bottom and reserved-future
    // slot identities, so it is valid on the very same accepted last edge.
    wire pack_next_row = (state_q == ST_WAIT_FUTURE)
        || ((state_q == ST_ISSUE) && last_column && last_block);
    wire pack_second_block = (state_q == ST_ISSUE) && !gray_q && !block_q;
    wire [3:0] pack_column = (state_q == ST_ISSUE)
        ? (!last_block ? pixel_x_q : (last_column ? 4'd0 : pixel_x_q + 4'd1)) : 4'd0;
    wire [8:0] pack_bit_offset = {1'b0, pack_column, 4'b0000};
    wire [2:0] pack_top_slot = pack_next_row ? current2_q : current0_q;
    wire [2:0] pack_middle_slot = pack_next_row ? future0_q : current1_q;
    wire [2:0] pack_bottom_slot = pack_next_row ? future1_q : current2_q;
    wire [4079:0] cache_rows_flat;
    wire [215:0] packed_taps;
    wire [127:0] packed_vector = gray_q ? {56'b0, packed_taps[71:0]}
        : (pack_second_block ? {40'b0, packed_taps[215:128]} : packed_taps[127:0]);

    genvar channel;
    genvar slot;
    genvar word;
    generate
        for (channel=0; channel<3; channel=channel+1) begin : g_channel
            wire [15:0] returned_a = pending_pool_q
                ? native_a_read_data[(32+channel*4)*16 +: 16]
                : native_a_read_data[(channel*4)*16 +: 16];
            wire [15:0] returned_b = pending_pool_q
                ? native_b_read_data[(32+channel*4)*16 +: 16]
                : native_b_read_data[(channel*4)*16 +: 16];
            wire channel_live = (channel == 0) || !gray_q;
            for (slot=0; slot<5; slot=slot+1) begin : g_cache_row
                wire [271:0] row_q;
                assign cache_rows_flat[(channel*5+slot)*272 +: 272] = row_q;
                for (word=0; word<17; word=word+1) begin : g_word
                    localparam integer WORD_INDEX = slot*17 + word;
                    reg [15:0] word_q;
                    assign row_q[word*16 +: 16] = word_q;
                    // Fixed word writes, no dynamic LHS/copy/reset clearing.
                    always @(posedge clk) begin
                        if (channel_live && cache_word_write_enable[WORD_INDEX])
                            word_q <= cache_word_select_b[WORD_INDEX] ? returned_b : returned_a;
                    end
                end
            end
            wire [271:0] row0 = cache_rows_flat[(channel*5)*272 +: 272];
            wire [271:0] row1 = cache_rows_flat[(channel*5+1)*272 +: 272];
            wire [271:0] row2 = cache_rows_flat[(channel*5+2)*272 +: 272];
            wire [271:0] row3 = cache_rows_flat[(channel*5+3)*272 +: 272];
            wire [271:0] row4 = cache_rows_flat[(channel*5+4)*272 +: 272];
            wire [271:0] top_row = pack_top_slot == 3'd0 ? row0
                : pack_top_slot == 3'd1 ? row1 : pack_top_slot == 3'd2 ? row2
                : pack_top_slot == 3'd3 ? row3 : row4;
            wire [271:0] middle_row = pack_middle_slot == 3'd0 ? row0
                : pack_middle_slot == 3'd1 ? row1 : pack_middle_slot == 3'd2 ? row2
                : pack_middle_slot == 3'd3 ? row3 : row4;
            wire [271:0] bottom_row = pack_bottom_slot == 3'd0 ? row0
                : pack_bottom_slot == 3'd1 ? row1 : pack_bottom_slot == 3'd2 ? row2
                : pack_bottom_slot == 3'd3 ? row3 : row4;
            wire [23:0] top_taps = top_row[pack_bit_offset +: 24];
            wire [23:0] middle_taps = middle_row[pack_bit_offset +: 24];
            wire [23:0] bottom_taps = bottom_row[pack_bit_offset +: 24];
            assign packed_taps[channel*72 +: 72] = {bottom_taps, middle_taps, top_taps};
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            state_q <= ST_IDLE;
            active_q <= 1'b0;
            fault_q <= 1'b0;
            vector_valid_q <= 1'b0;
            pending_valid_q <= 1'b0;
            prefetch_active_q <= 1'b0;
            future_complete_q <= 1'b0;
        end else if (fault_now) begin
            // Cache, payload, pending identity and source owner freeze until
            // reset. Immediate run_allowed gating already blocks this edge.
            fault_q <= 1'b1;
        end else if (!fault_q) begin
            pending_valid_q <= read_issue;
            if (read_issue) begin
                pending_pool_q <= plan_pool;
                pending_ports_q <= plan_ports;
                pending_slots_q <= {plan_b_slot, plan_a_slot};
                pending_words_q <= {plan_b_word, plan_a_word};
                pending_prefetch_last_q <= prefetch_last;
            end
            if (capture_return && pending_prefetch_last_q)
                future_complete_q <= 1'b1;
            if (prefetch_issue) begin
                prefetch_active_q <= !prefetch_last;
                if (!prefetch_last)
                    prefetch_word_q <= plan_prefetch_word + 5'd1;
            end

            if (command_accept) begin
                active_q <= 1'b1;
                pool_q <= cmd_pool;
                gray_q <= cmd_gray;
                pixel_y_q <= 3'd0;
                pixel_x_q <= 4'd0;
                block_q <= 1'b0;
                tag_q <= cmd_base_tag;
                vector_valid_q <= 1'b0;
                current0_q <= 3'd0;
                current1_q <= 3'd1;
                current2_q <= 3'd2;
                future0_q <= 3'd3;
                future1_q <= 3'd4;
                cold_address_q <= 10'd2;
                cold_slot_q <= 3'd0;
                cold_word_q <= 5'd2;
                fresh0_base_q <= 10'd51;
                fresh1_base_q <= 10'd68;
                prefetch_active_q <= 1'b0;
                future_complete_q <= 1'b0;
                state_q <= ST_COLD_READ;
            end else begin
                case (state_q)
                    ST_COLD_READ: begin
                        if (cold_issue) begin
                            if (cold_last) begin
                                state_q <= ST_COLD_CAPTURE;
                            end else begin
                                cold_address_q <= cold_address_q + 10'd2;
                                cold_slot_q <= cold_next_slot;
                                cold_word_q <= cold_next_word;
                            end
                        end
                    end
                    ST_COLD_CAPTURE: begin
                        // Edge26 captures the last native pair into fixed
                        // words. Edge27 fills after those writes are visible.
                        state_q <= ST_FILL;
                    end
                    ST_FILL: begin
                        vector_q <= packed_vector;
                        vector_valid_q <= 1'b1;
                        state_q <= ST_ISSUE;
                    end
                    ST_ISSUE: begin
                        if (response_accept) begin
                            if (!last_block) begin
                                vector_q <= packed_vector;
                                block_q <= 1'b1;
                            end else if (!last_column) begin
                                vector_q <= packed_vector;
                                pixel_x_q <= pixel_x_q + 4'd1;
                                block_q <= 1'b0;
                                tag_q <= tag_q + 32'd1;
                            end else if (last_row) begin
                                vector_valid_q <= 1'b0;
                                active_q <= 1'b0;
                                state_q <= ST_IDLE;
                            end else begin
                                pixel_x_q <= 4'd0;
                                pixel_y_q <= pixel_y_q + 3'd1;
                                block_q <= 1'b0;
                                tag_q <= tag_q + 32'd1;
                                if (future_complete_q) begin
                                    // Fully captured BEFORE this last ACK:
                                    // pack old c2/f0/f1 immediately; no copy.
                                    vector_q <= packed_vector;
                                    current0_q <= current2_q;
                                    current1_q <= future0_q;
                                    current2_q <= future1_q;
                                    future0_q <= current0_q;
                                    future1_q <= current1_q;
                                    fresh0_base_q <= fresh0_base_q + 10'd34;
                                    fresh1_base_q <= fresh1_base_q + 10'd34;
                                    future_complete_q <= 1'b0;
                                end else begin
                                    vector_valid_q <= 1'b0;
                                    state_q <= ST_WAIT_FUTURE;
                                end
                            end
                        end
                    end
                    ST_WAIT_FUTURE: begin
                        // If final capture coincides with old-row last ACK,
                        // do not bypass freshly written words. Their validity
                        // becomes visible first, then registered fill here.
                        if (future_complete_q) begin
                            vector_q <= packed_vector;
                            vector_valid_q <= 1'b1;
                            current0_q <= current2_q;
                            current1_q <= future0_q;
                            current2_q <= future1_q;
                            future0_q <= current0_q;
                            future1_q <= current1_q;
                            fresh0_base_q <= fresh0_base_q + 10'd34;
                            fresh1_base_q <= fresh1_base_q + 10'd34;
                            future_complete_q <= 1'b0;
                            state_q <= ST_ISSUE;
                        end
                    end
                    default: begin
                        // ST_IDLE has no side effect without accepted command.
                    end
                endcase
            end
        end
    end
endmodule
