// P10 thin-row-bus variant of canonical eits_ocr_chunk_formatter.
// C3 M1B23 production candidate for frozen /graphs/4/layers/10 context_1x5.
// Mandatory synchronous active-low reset, defined binary single-clock inputs.
// Cin128, KH1/KW5/stride1, Ho1, OW16/8, materialized patch1x20/1x12.
// Dense8x4 source layout: stripe=channel%8, depth0, channelgroup=channel/8.
// Native unit=pool*32+4*stripe; firstrow=chunk*Ww+floor(pixel/2), Ww10/6.
// The caller binds graph/layout/tile/OC-group/loaded lease/generation/job.
// Module tag32 is not full frame identity; zero halo is already materialized.
//
// Exactly three40-byte chunks, each eight channels' five ordered taps. Slots
// are FREE/RESERVED/READY. Reserve BEFORE phase0; phase1 and its final return
// are guaranteed by that reservation. No raw48-byte buffer or copy stage.
// Phase0 reads first two words through A/B, phase1 reads third through A.
// Even pixel capture4+1 bytes/channel; odd pixel capture3+2 bytes/channel.
// READY only after registered final capture; no same-edge NBA data bypass.
//
// One registered128-bit response, flatK ic->kw,40 blocks per pixel. Cursor
// offsets0/16/32/8/24 repeat; offset32 combines8+8 bytes from two chunks.
// Chunk identity/credit is retained until its FINAL-USE RESPONSE ACK, even
// when the registered response already contains its bytes. Same-edge freed
// slot reuse permits prefetch; no pixel crossing because640 is divisible16
// and40. Stop after exactly16*OW chunks, without speculative extra pixels.
//
// Cold edges: command/read0, phase1/capture0 at1, complete0 at2, pack3,
// earliest ACK4. Three credits give conditional II1 with continuously ready
// sink; nextpixelchunk0 starts38/completes40/readable41, pack43/ACK44.
// No extra stage or context reuse is credited. Native/DV/clock/DDR/lease/
// RNE/non-MAC/output/arbitration service and job upper bounds remain OPEN.
//
// Busy selected pool protects all32units in COMPUTE. Separate idle LOAD
// preserves its full portA bus. Immediate/sticky command or busy-mode fault
// blocks CE/capture/ACK and freezes all ownership until common reset.
// Reset aborts validity only, never clears native/cache/vector data.
// Core is pool-port-only; standalone has the unchanged full64DPB pool and
// exports actual raw DO with NO semantic valid, response or loaded identity.
module eits_p10_ocr_chunk_formatter (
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
    input wire cmd_edge8,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_activation,
    output wire rsp_pool,
    output wire rsp_edge8,
    output wire [3:0] rsp_pixel,
    output wire [5:0] rsp_k_block,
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
    eits_p10_ocr_chunk_formatter_core #(.OMIT_ROW_BUSES(1'b0)) u_formatter (
        .clk(clk), .rst_n(rst_n),
        .pool_mode_known(pool_mode_known), .pool_mode_load(pool_mode_load),
        .load_a_ce(load_a_ce), .load_a_row(load_a_row),
        .load_a_byte_enable(load_a_byte_enable), .load_a_write_data(load_a_write_data),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_pool(cmd_pool),
        .cmd_edge8(cmd_edge8), .cmd_base_tag(cmd_base_tag),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_activation(rsp_activation),
        .rsp_pool(rsp_pool), .rsp_edge8(rsp_edge8), .rsp_pixel(rsp_pixel),
        .rsp_k_block(rsp_k_block), .rsp_first(rsp_first), .rsp_last(rsp_last),
        .rsp_tag(rsp_tag), .pool_busy(pool_busy), .busy(busy), .fault(fault),
        .effective_mode_known(effective_mode_known), .effective_mode_load(effective_mode_load),
        .native_a_ce(native_a_ce), .native_a_row(native_a_row),
        .native_a_byte_enable(native_a_byte_enable), .native_a_write_data(native_a_write_data),
        .native_a_read_data(raw_native_a_read_data),
        .native_b_ce(native_b_ce), .native_b_row(native_b_row),
        .native_b_read_data(raw_native_b_read_data),
        .thin_a_row(), .thin_b_row(),
        .fault_state_only(), .rsp_valid_raw(), .busy_raw()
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

// No memory primitive here: final engine must arbitrate ONE shared pool.
/* verilator lint_off DECLFILENAME */
module eits_p10_ocr_chunk_formatter_core #(
    parameter OMIT_ROW_BUSES = 1'b0,
    parameter POOL_PREMUXED  = 1'b0,
    parameter CACHE_SLOTS    = 3,
    parameter FOLD_PACK      = 1'b0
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
    input wire cmd_edge8,
    input wire [31:0] cmd_base_tag,
    output wire rsp_valid,
    input wire rsp_ready,
    output wire [127:0] rsp_activation,
    output wire rsp_pool,
    output wire rsp_edge8,
    output wire [3:0] rsp_pixel,
    output wire [5:0] rsp_k_block,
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
    input wire [1023:0] native_b_read_data,
    output wire [9:0] thin_a_row,
    output wire [9:0] thin_b_row,
    output wire fault_state_only,
    output wire rsp_valid_raw,
    output wire busy_raw
);
/* verilator lint_on DECLFILENAME */
    localparam [1:0] S_FREE = 2'd0, S_RESERVED = 2'd1, S_READY = 2'd2;
    reg active_q;
    reg fault_q;
    reg pool_q;
    reg edge8_q;
    reg [3:0] pixel_q;
    reg [5:0] k_block_q;
    reg [3:0] chunk_q;
    // Cached successor tuple, updated on the SAME final-use ACK as chunk_q.
    // Eight control bits remove increment/wrap arithmetic from vector CE;
    // they add no payload storage, native cycle, or response stage.
    reg [3:0] following_chunk_q;
    reg [3:0] following_pixel_q;
    // One-hot phases encode byte offsets0/16/32/8/24. Phase rotation is
    // ACK-owned; predecoded retained-slot readiness shortens vector CE.
    reg [4:0] phase_q;
    reg [1:0] head_slot_q;
    reg [31:0] tag_q;
    reg [127:0] vector_q;
    reg vector_valid_q;

    // Bounded ordered producer cursor. Base increments10/6 per chunk and
    // resets per pixel; no runtime channelgroup*Ww multiplication/division.
    reg [3:0] fetch_pixel_q;
    reg [3:0] fetch_chunk_q;
    reg [7:0] fetch_base_q;
    reg [1:0] fetch_slot_q;
    reg fetch_done_q;
    reg phase1_due_q;
    reg [9:0] phase1_row_q;
    reg [1:0] phase1_slot_q;
    reg [3:0] phase1_pixel_q;
    reg [3:0] phase1_chunk_q;

    // Exactly one native return identity. Data are captured directly into
    // the RESERVED40-byte slot, not into another raw-response buffer.
    reg pending_valid_q;
    reg pending_phase1_q;
    reg pending_pool_q;
    reg [1:0] pending_slot_q;
    reg [3:0] pending_pixel_q;
    reg [3:0] pending_chunk_q;

    function [1:0] ring_next;
        input [1:0] value;
        begin
            case (value)
                2'd0: ring_next = 2'd1;
                2'd1: ring_next = (CACHE_SLOTS == 2) ? 2'd0 : 2'd2;
                default: ring_next = 2'd0; // reset-reachable input2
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
    wire command_tag_valid = cmd_base_tag
        <= (cmd_edge8 ? 32'hfffffff8 : 32'hfffffff0);
    wire selected_compute = cmd_pool ? mode_compute[1] : mode_compute[0];
    assign pool_busy = active_q ? (pool_q ? 2'b10 : 2'b01) : 2'b00;
    wire busy_mode_fault = (pool_busy[0] && !mode_compute[0])
        || (pool_busy[1] && !mode_compute[1]);
    wire command_fault = (cmd_valid === 1'b1)
        && (!command_tag_valid || !selected_compute);
    wire fault_now = (rst_n === 1'b1) && (busy_mode_fault || command_fault);
    assign fault = fault_q || fault_now;
    assign fault_state_only = fault_q || ((rst_n === 1'b1) && busy_mode_fault);
    assign rsp_valid_raw = vector_valid_q;
    assign busy_raw = active_q;
    wire run_allowed = (rst_n === 1'b1) && (fault === 1'b0);
    assign busy = active_q || fault;
    assign cmd_ready = run_allowed && !active_q;
    wire command_accept = cmd_ready && (cmd_valid === 1'b1);

    assign rsp_valid = run_allowed && vector_valid_q;
    assign rsp_activation = vector_q;
    assign rsp_pool = pool_q;
    assign rsp_edge8 = edge8_q;
    assign rsp_pixel = pixel_q;
    assign rsp_k_block = k_block_q;
    assign rsp_first = k_block_q == 6'd0;
    assign rsp_last = k_block_q == 6'd39;
    assign rsp_tag = tag_q;
    wire response_accept = rsp_valid && (rsp_ready === 1'b1);
    wire last_pixel = pixel_q == (edge8_q ? 4'd7 : 4'd15);
    wire last_k = k_block_q == 6'd39;
    wire job_final_accept = response_accept && last_pixel && last_k;
    wire final_use = phase_q[2] || phase_q[4];
    wire [2:0] free_on_ack;
    wire [5:0] slot_states;
    wire [11:0] slot_pixels;
    wire [11:0] slot_chunks;
    wire [959:0] slot_data;

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}} & (~pool_busy) & mode_load;
    wire [1:0] fetch_slot_state = fetch_slot_q == 2'd0 ? slot_states[1:0]
        : fetch_slot_q == 2'd1 ? slot_states[3:2] : slot_states[5:4];
    wire fetch_slot_freed = fetch_slot_q == 2'd0 ? free_on_ack[0]
        : fetch_slot_q == 2'd1 ? free_on_ack[1] : free_on_ack[2];
    wire phase1_issue = run_allowed && active_q && phase1_due_q;
    wire phase0_issue = command_accept || (run_allowed && active_q && !phase1_due_q
        && !fetch_done_q && ((fetch_slot_state == S_FREE) || fetch_slot_freed));
    wire read_issue = phase0_issue || phase1_issue;
    // Planning never authorizes CE or capture. On any qualified read these
    // selectors equal command_accept/phase1_issue; when CE=0 the row/identity
    // buses may be stale or unreset and have no semantic validity. Keep fault
    // authorization off the address arithmetic, with no new register/stage.
    wire start_plan = (cmd_valid === 1'b1) && !active_q;
    wire plan_phase1 = !start_plan && phase1_due_q;
    wire plan_pool = start_plan ? cmd_pool : pool_q;
    wire [1:0] plan_slot = start_plan ? 2'd0
        : (plan_phase1 ? phase1_slot_q : fetch_slot_q);
    wire [3:0] plan_pixel = start_plan ? 4'd0
        : (plan_phase1 ? phase1_pixel_q : fetch_pixel_q);
    wire [3:0] plan_chunk = start_plan ? 4'd0
        : (plan_phase1 ? phase1_chunk_q : fetch_chunk_q);
    wire [7:0] phase0_base = start_plan ? 8'd0 : fetch_base_q;
    wire [3:0] words_per_channel = (start_plan ? cmd_edge8 : edge8_q) ? 4'd6 : 4'd10;
    // All row arithmetic precedes the START mux. On a later phase0 issue,
    // plan_pixel equals fetch_pixel; on phase1 only its retained A row is
    // semantic. B planning while B CE=0 is deliberately unqualified.
    wire [9:0] fetch_phase0_row = {2'b0, fetch_base_q} + {7'b0, fetch_pixel_q[3:1]};
    wire [9:0] fetch_b_row = fetch_phase0_row + 10'd1;
    wire [9:0] fetch_phase1_row = fetch_phase0_row + 10'd2;
    // Select start constants purely from !active_q (start_plan implies !active_q; when idle CE=0)
    // so external cmd_valid/u_tc/phase_q never reaches BSRAM address pins.
    wire       plan_phase1_row_sel = active_q && phase1_due_q;
    wire [9:0] phase0_row = (!active_q) ? 10'd0 : fetch_phase0_row;
    wire [9:0] plan_a_row = plan_phase1_row_sel ? phase1_row_q : phase0_row;
    wire [9:0] plan_b_row = (!active_q) ? 10'd1 : fetch_b_row;
    assign thin_a_row = plan_a_row;
    assign thin_b_row = plan_b_row;
    wire plan_last_pixel = plan_pixel == ((start_plan ? cmd_edge8 : edge8_q) ? 4'd7 : 4'd15);
    wire capture_return = run_allowed && pending_valid_q;

    // Constant per-unit decode/slices. Only depth0 units4*stripe issue reads;
    // other units retain independent full loader access and raw observability.
    genvar p;
    genvar u;
    generate
        for (p=0; p<2; p=p+1) begin : g_native_pool
            for (u=0; u<32; u=u+1) begin : g_native_unit
                localparam integer INDEX = p*32 + u;
                if ((u%4) == 0) begin : g_ocr_unit
                    wire read_a = read_issue && (plan_pool == p[0]);
                    wire read_b = phase0_issue && (plan_pool == p[0]);
                    assign native_a_ce[INDEX] = read_a || (loader_allowed[p] && load_a_ce[INDEX]);
                    assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (loader_allowed[p] ? load_a_row[INDEX*10 +: 10] : plan_a_row);
                    assign native_b_ce[INDEX] = read_b;
                    assign native_b_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0 : plan_b_row;
                end else begin : g_other_unit
                    wire [15:0] unused_native_a_data = native_a_read_data[INDEX*16 +: 16];
                    wire [15:0] unused_native_b_data = native_b_read_data[INDEX*16 +: 16];
                    assign native_a_ce[INDEX] = loader_allowed[p] && load_a_ce[INDEX];
                    assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (loader_allowed[p] ? load_a_row[INDEX*10 +: 10] : 10'b0);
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

    // An ACK consumes only the final use of the HEAD chunk. Offset32's next
    // chunk remains retained for offsets8/24; no response frees a fresh slot.
    genvar s;
    genvar channel;
    generate
        for (s=0; s<CACHE_SLOTS; s=s+1) begin : g_slot
            reg [1:0] state_q;
            reg [3:0] pixel_identity_q;
            reg [3:0] chunk_identity_q;
            assign slot_states[s*2 +: 2] = state_q;
            assign slot_pixels[s*4 +: 4] = pixel_identity_q;
            assign slot_chunks[s*4 +: 4] = chunk_identity_q;
            assign free_on_ack[s] = response_accept && final_use && (head_slot_q == s[1:0]);
            wire reserve_slot = phase0_issue && (plan_slot == s[1:0]);
            wire capture_slot = capture_return && (pending_slot_q == s[1:0])
                && (state_q == S_RESERVED) && (pending_pool_q == pool_q)
                && (pending_pixel_q == pixel_identity_q) && (pending_chunk_q == chunk_identity_q);
            always @(posedge clk) begin
                if (!rst_n) begin
                    state_q <= S_FREE;
                end else if (run_allowed) begin
                    if (command_accept) begin
                        if (s == 0) begin
                            state_q <= S_RESERVED;
                            pixel_identity_q <= 4'd0;
                            chunk_identity_q <= 4'd0;
                        end else begin
                            state_q <= S_FREE;
                        end
                    end else begin
                        if (capture_slot && pending_phase1_q)
                            state_q <= S_READY;
                        if (free_on_ack[s])
                            state_q <= S_FREE;
                        if (reserve_slot) begin
                            // SAME final-use ACK may reserve the just-freed
                            // slot; pending captured data belong to another
                            // RESERVED slot in the reset-reachable protocol.
                            state_q <= S_RESERVED;
                            pixel_identity_q <= plan_pixel;
                            chunk_identity_q <= plan_chunk;
                        end
                    end
                end
            end
            for (channel=0; channel<8; channel=channel+1) begin : g_channel
                reg [39:0] channel_data_q;
                wire [15:0] returned_a = (!POOL_PREMUXED && pending_pool_q)
                    ? native_a_read_data[(32+channel*4)*16 +: 16]
                    : native_a_read_data[(channel*4)*16 +: 16];
                wire [15:0] returned_b = (!POOL_PREMUXED && pending_pool_q)
                    ? native_b_read_data[(32+channel*4)*16 +: 16]
                    : native_b_read_data[(channel*4)*16 +: 16];
                assign slot_data[(s*8+channel)*40 +: 40] = channel_data_q;
                // Direct compact capture into fixed byte positions. Phase0
                // leaves only the phase1 byte(s) stale until READY; consumers
                // cannot sample RESERVED data. No data reset/clear/copy.
                always @(posedge clk) begin
                    if (capture_slot) begin
                        if (pending_phase1_q) begin
                            if (pending_pixel_q[0])
                                channel_data_q[39:24] <= returned_a;
                            else
                                channel_data_q[39:32] <= returned_a[7:0];
                        end else begin
                            if (pending_pixel_q[0])
                                channel_data_q[23:0] <= {returned_b, returned_a[15:8]};
                            else
                                channel_data_q[31:0] <= {returned_b, returned_a};
                        end
                    end
                end
            end
        end
    endgenerate

    // Candidate cursor is the response after an ACK, or the current waiting
    // cursor if no response is leased. Pack reads only OLD READY state/data;
    // the final native capture edge cannot be used as an NBA bypass.
    wire [1:0] next_head_slot = final_use ? ring_next(head_slot_q) : head_slot_q;
    wire [3:0] next_chunk = final_use ? following_chunk_q : chunk_q;
    wire [1:0] pack_slot = response_accept ? next_head_slot : head_slot_q;
    wire [1:0] pack_second_slot = ring_next(pack_slot);
    wire [4:0] rotated_phase = {phase_q[3:0], phase_q[4]};
    wire [4:0] pack_phase = response_accept ? rotated_phase : phase_q;

    // Slot identity comparisons do not depend on ACK or phase decoding.
    // The successor becomes the next pixel only after chunk15. Legal phase2
    // crosses even chunks0..14; phase4/chunk15 is the pixel-final K39 ACK.
    wire [2:0] current_match;
    wire [2:0] following_match;
    genvar m;
    generate
        for (m=0; m<CACHE_SLOTS; m=m+1) begin : g_pack_identity
            localparam integer PREVIOUS_SLOT = (m+CACHE_SLOTS-1)%CACHE_SLOTS;
            assign current_match[m] = (head_slot_q == m[1:0])
                && (slot_states[m*2 +: 2] == S_READY)
                && (slot_pixels[m*4 +: 4] == pixel_q)
                && (slot_chunks[m*4 +: 4] == chunk_q);
            assign following_match[m] = (head_slot_q == PREVIOUS_SLOT[1:0])
                && (slot_states[m*2 +: 2] == S_READY)
                && (slot_pixels[m*4 +: 4] == following_pixel_q)
                && (slot_chunks[m*4 +: 4] == following_chunk_q);
        end
        if (CACHE_SLOTS == 2) begin : g_two_slots
            assign current_match[2] = 1'b0;
            assign following_match[2] = 1'b0;
            assign free_on_ack[2] = 1'b0;
            assign slot_states[5:4] = S_FREE;
            assign slot_pixels[11:8] = 4'd0;
            assign slot_chunks[11:8] = 4'd0;
            assign slot_data[959:640] = 320'd0;
        end
    endgenerate
    wire current_ready = |current_match;
    wire following_ready = |following_match;
    wire waiting_ready = current_ready && (!phase_q[2] || following_ready);
    wire replacement_ready = ((phase_q[0] || phase_q[3]) && current_ready)
        || (phase_q[1] && current_ready && following_ready)
        || ((phase_q[2] || phase_q[4]) && following_ready);
    wire pack_fire = run_allowed && active_q && !job_final_accept
        && ((!vector_valid_q && waiting_ready) || (response_accept && replacement_ready));

    reg pack_hi_q;
    wire [63:0]  pv_half;
    wire [127:0] packed_vector;
    generate
        if (FOLD_PACK) begin : g_fold_pack
            // Single shared 64-bit mux packing vector_q[63:0] then vector_q[127:64] over 2 cycles.
            wire [1:0]   f_c0_slot = (phase_q[2] && pack_hi_q) ? ring_next(head_slot_q) : head_slot_q;
            wire [63:0]  f_c0_data = (CACHE_SLOTS == 2)
                                   ? (f_c0_slot[0] ? slot_data[383:320] : slot_data[63:0])
                                   : ((f_c0_slot == 2'd0) ? slot_data[63:0]
                                    : (f_c0_slot == 2'd1) ? slot_data[383:320] : slot_data[703:640]);
            wire [255:0] f_head_hi = (CACHE_SLOTS == 2)
                                   ? (head_slot_q[0] ? slot_data[639:384] : slot_data[319:64])
                                   : ((head_slot_q == 2'd0) ? slot_data[319:64]
                                    : (head_slot_q == 2'd1) ? slot_data[639:384] : slot_data[959:704]);
            wire sel_h0 = (phase_q[0] && pack_hi_q)  || (phase_q[3] && !pack_hi_q);
            wire sel_h1 = (phase_q[1] && !pack_hi_q) || (phase_q[3] && pack_hi_q);
            wire sel_h2 = (phase_q[1] && pack_hi_q)  || (phase_q[4] && !pack_hi_q);
            wire sel_h3 = (phase_q[2] && !pack_hi_q) || (phase_q[4] && pack_hi_q);
            assign pv_half = sel_h0 ? f_head_hi[63:0]    :
                             sel_h1 ? f_head_hi[127:64]  :
                             sel_h2 ? f_head_hi[191:128] :
                             sel_h3 ? f_head_hi[255:192] : f_c0_data;
            assign packed_vector = 128'd0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_fold_pack = &{1'b0, pack_slot, pack_second_slot, pack_phase, replacement_ready, pack_fire};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_full_pack
            wire [1:0]   c0_slot = pack_phase[2] ? pack_second_slot : pack_slot;
            wire [63:0]  c0_data = (CACHE_SLOTS == 2)
                                 ? (c0_slot[0] ? slot_data[383:320] : slot_data[63:0])
                                 : ((c0_slot == 2'd0) ? slot_data[63:0]
                                  : (c0_slot == 2'd1) ? slot_data[383:320] : slot_data[703:640]);
            wire [255:0] head_hi = (CACHE_SLOTS == 2)
                                 ? (pack_slot[0] ? slot_data[639:384] : slot_data[319:64])
                                 : ((pack_slot == 2'd0) ? slot_data[319:64]
                                  : (pack_slot == 2'd1) ? slot_data[639:384] : slot_data[959:704]);
            wire [63:0]  pv_lo_01 = pack_phase[3] ? head_hi[63:0]    : c0_data;
            wire [63:0]  pv_lo_23 = pack_phase[4] ? head_hi[191:128] : head_hi[127:64];
            wire [63:0]  pv_lo    = pack_phase[2] ? head_hi[255:192]
                                  : ((pack_phase[1] || pack_phase[4]) ? pv_lo_23 : pv_lo_01);
            wire [63:0]  pv_hi_01 = pack_phase[3] ? head_hi[127:64]  : head_hi[63:0];
            wire [63:0]  pv_hi_23 = pack_phase[4] ? head_hi[255:192] : head_hi[191:128];
            wire [63:0]  pv_hi    = pack_phase[2] ? c0_data
                                  : ((pack_phase[1] || pack_phase[4]) ? pv_hi_23 : pv_hi_01);
            assign packed_vector = {pv_hi, pv_lo};
            assign pv_half = 64'd0;
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            active_q <= 1'b0;
            fault_q <= 1'b0;
            vector_valid_q <= 1'b0;
            pack_hi_q <= 1'b0;
            pending_valid_q <= 1'b0;
            phase1_due_q <= 1'b0;
            fetch_done_q <= 1'b0;
        end else if (fault_now) begin
            fault_q <= 1'b1;
            pack_hi_q <= 1'b0;
        end else if (!fault_q) begin
            pending_valid_q <= read_issue;
            if (read_issue) begin
                pending_phase1_q <= phase1_issue;
                pending_pool_q <= plan_pool;
                pending_slot_q <= plan_slot;
                pending_pixel_q <= plan_pixel;
                pending_chunk_q <= plan_chunk;
            end
            if (phase1_issue)
                phase1_due_q <= 1'b0;
            if (phase0_issue) begin
                phase1_due_q <= 1'b1;
                phase1_row_q <= start_plan ? 10'd2 : fetch_phase1_row;
                phase1_slot_q <= plan_slot;
                phase1_pixel_q <= plan_pixel;
                phase1_chunk_q <= plan_chunk;
                fetch_slot_q <= ring_next(plan_slot);
                if (plan_chunk == 4'd15) begin
                    if (plan_last_pixel) begin
                        fetch_done_q <= 1'b1;
                    end else begin
                        fetch_pixel_q <= plan_pixel + 4'd1;
                        fetch_chunk_q <= 4'd0;
                        fetch_base_q <= 8'd0;
                    end
                end else begin
                    fetch_pixel_q <= plan_pixel;
                    fetch_chunk_q <= plan_chunk + 4'd1;
                    fetch_base_q <= phase0_base + {4'b0, words_per_channel};
                end
            end
            if (command_accept) begin
                active_q <= 1'b1;
                pool_q <= cmd_pool;
                edge8_q <= cmd_edge8;
                pixel_q <= 4'd0;
                k_block_q <= 6'd0;
                chunk_q <= 4'd0;
                following_chunk_q <= 4'd1;
                following_pixel_q <= 4'd0;
                phase_q <= 5'b00001;
                head_slot_q <= 2'd0;
                tag_q <= cmd_base_tag;
                vector_valid_q <= 1'b0;
                pack_hi_q <= 1'b0;
                fetch_done_q <= 1'b0;
            end else if (response_accept) begin
                pack_hi_q <= 1'b0;
                if (job_final_accept) begin
                    active_q <= 1'b0;
                    vector_valid_q <= 1'b0;
                end else begin
                    head_slot_q <= next_head_slot;
                    chunk_q <= next_chunk;
                    if (final_use) begin
                        following_chunk_q <= following_chunk_q + 4'd1;
                        if (chunk_q == 4'd14)
                            following_pixel_q <= following_pixel_q + 4'd1;
                    end
                    phase_q <= rotated_phase;
                    if (last_k) begin
                        pixel_q <= pixel_q + 4'd1;
                        k_block_q <= 6'd0;
                        tag_q <= tag_q + 32'd1;
                    end else begin
                        k_block_q <= k_block_q + 6'd1;
                    end
                    if (FOLD_PACK) begin
                        vector_valid_q <= 1'b0;
                    end else begin
                        vector_valid_q <= pack_fire;
                        if (pack_fire)
                            vector_q <= packed_vector;
                    end
                end
            end else if (FOLD_PACK) begin
                if (run_allowed && active_q && !vector_valid_q && waiting_ready) begin
                    if (!pack_hi_q) begin
                        vector_q[63:0] <= pv_half;
                        pack_hi_q <= 1'b1;
                    end else begin
                        vector_q[127:64] <= pv_half;
                        pack_hi_q <= 1'b0;
                        vector_valid_q <= 1'b1;
                    end
                end
            end else if (pack_fire) begin
                vector_q <= packed_vector;
                vector_valid_q <= 1'b1;
            end
        end
    end
endmodule
