// P10 streaming 2-word-window variant of eits_stem_row_formatter (C4 area cut).
// Replaces the 3ch x 5slots x 17words x 16b = 4,080-FF row cache and 15 x 16:1
// column muxes with 3ch x 3rows x 32b = 288 FFs streamed directly from the
// shared eits_source_pool using native ports A and B.
module eits_p10_stem_row_formatter_c3 (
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
    eits_p10_stem_row_formatter_core_c3 u_formatter (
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

/* verilator lint_off DECLFILENAME */
module eits_p10_stem_row_formatter_core_c3 #(
    parameter OMIT_ROW_BUSES = 1'b0,
    parameter POOL_PREMUXED  = 1'b0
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
    input wire [1023:0] native_b_read_data,
    output wire [9:0] thin_a_row,
    output wire [9:0] thin_b_row,
    output wire fault_state_only,
    output wire rsp_valid_raw,
    output wire busy_raw
);
/* verilator lint_on DECLFILENAME */
    /* verilator lint_off UNUSEDSIGNAL */
    wire [927:0] unused_native_a_other_units =
        {native_a_read_data[1023:656], native_a_read_data[639:592],
         native_a_read_data[575:528], native_a_read_data[511:144],
         native_a_read_data[127:80], native_a_read_data[63:16]};
    wire [927:0] unused_native_b_other_units =
        {native_b_read_data[1023:656], native_b_read_data[639:592],
         native_b_read_data[575:528], native_b_read_data[511:144],
         native_b_read_data[127:80], native_b_read_data[63:16]};
    /* verilator lint_on UNUSEDSIGNAL */

    localparam [3:0] ST_IDLE    = 4'd0;
    localparam [3:0] ST_RD0_AB  = 4'd1;
    localparam [3:0] ST_RD0_C   = 4'd2;
    localparam [3:0] ST_CAP0_C  = 4'd3;
    localparam [3:0] ST_RD_AB   = 4'd4;
    localparam [3:0] ST_RD_C    = 4'd5;
    localparam [3:0] ST_CAP_C   = 4'd6;
    localparam [3:0] ST_FILL    = 4'd7;
    localparam [3:0] ST_ISSUE   = 4'd8;

    reg [3:0]  state_q;
    reg        active_q;
    reg        fault_q;
    reg        pool_q;
    reg        gray_q;
    reg [2:0]  pixel_y_q;
    reg [3:0]  pixel_x_q;
    reg        block_q;
    reg [31:0] tag_q;
    reg [127:0] vector_q;
    reg        vector_valid_q;

    reg [9:0]  row_base_q;
    reg [4:0]  req_w_q;

    reg        pending_ab_q;
    reg        pending_c_q;
    reg        pending_hi_q;
    reg        pending_pool_q;

    wire [1:0] mode_compute;
    wire [1:0] mode_load;
    assign mode_compute[0] = (pool_mode_known[0] === 1'b1) && (pool_mode_load[0] === 1'b0);
    assign mode_compute[1] = (pool_mode_known[1] === 1'b1) && (pool_mode_load[1] === 1'b0);
    assign mode_load[0] = (pool_mode_known[0] === 1'b1) && (pool_mode_load[0] === 1'b1);
    assign mode_load[1] = (pool_mode_known[1] === 1'b1) && (pool_mode_load[1] === 1'b1);
    wire command_tag_valid = cmd_base_tag <= 32'hffffff80;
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

    assign effective_mode_known = pool_busy | mode_compute | mode_load;
    assign effective_mode_load = (~pool_busy) & mode_load;
    wire [1:0] loader_allowed = {2{run_allowed}} & (~pool_busy) & mode_load;

    wire rd_ab_issue = command_accept
        || (run_allowed && active_q && ((state_q == ST_RD0_AB) || (state_q == ST_RD_AB)));
    wire rd_c_issue = run_allowed && active_q && ((state_q == ST_RD0_C) || (state_q == ST_RD_C));
    wire plan_pool = command_accept ? cmd_pool : pool_q;
    wire plan_gray = command_accept ? cmd_gray : gray_q;
    // Compute active 10-bit row addresses purely from local state registers, then select
    // constants 0/17 when !active_q (command_accept implies !active_q; when !active_q && !command_accept
    // CE is 0 so row buses are don't-care). Severs u_tc/phase_q -> command_accept -> BSRAM ADA.
    wire [4:0] active_w     = (state_q == ST_RD0_AB || state_q == ST_RD0_C) ? 5'd0 : req_w_q;
    wire       active_is_c  = (state_q == ST_RD0_C) || (state_q == ST_RD_C);
    wire [9:0] active_a_row = active_is_c ? (row_base_q + 10'd34 + {5'b0, active_w})
                                          : (row_base_q + {5'b0, active_w});
    wire [9:0] active_b_row = row_base_q + 10'd17 + {5'b0, active_w};
    wire [9:0] plan_a_row   = (!active_q) ? 10'd0  : active_a_row;
    wire [9:0] plan_b_row   = (!active_q) ? 10'd17 : active_b_row;
    assign thin_a_row = plan_a_row;
    assign thin_b_row = plan_b_row;

    genvar p;
    genvar u;
    generate
        for (p=0; p<2; p=p+1) begin : g_native_pool
            for (u=0; u<32; u=u+1) begin : g_native_unit
                localparam integer INDEX = p*32 + u;
                if ((u == 0) || (u == 4) || (u == 8)) begin : g_stem_unit
                    localparam integer CHANNEL = u/4;
                    wire channel_live = (CHANNEL == 0) || !plan_gray;
                    wire read_a = (rd_ab_issue || rd_c_issue) && (plan_pool == p[0]) && channel_live;
                    wire read_b = rd_ab_issue && (plan_pool == p[0]) && channel_live;
                    assign native_a_ce[INDEX] = read_a || (loader_allowed[p] && load_a_ce[INDEX]);
                    assign native_a_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (loader_allowed[p] ? load_a_row[INDEX*10 +: 10] : (read_a ? plan_a_row : 10'b0));
                    assign native_b_ce[INDEX] = read_b;
                    assign native_b_row[INDEX*10 +: 10] = OMIT_ROW_BUSES ? 10'b0
                        : (read_b ? plan_b_row : 10'b0);
                end else begin : g_other_unit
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

    wire cap_ab = run_allowed && pending_ab_q;
    wire cap_c  = run_allowed && pending_c_q;
    wire shift_win = run_allowed && active_q && (state_q == ST_ISSUE) && response_accept && last_block && !last_column;
    wire [215:0] packed_taps;
    wire [127:0] k0_vector = gray_q ? {56'b0, packed_taps[71:0]} : packed_taps[127:0];
    wire [127:0] k1_vector = {40'b0, packed_taps[215:128]};

    genvar ch;
    generate
        for (ch=0; ch<3; ch=ch+1) begin : g_channel
            wire [15:0] ret_a = (!POOL_PREMUXED && pending_pool_q)
                ? native_a_read_data[(32+ch*4)*16 +: 16]
                : native_a_read_data[(ch*4)*16 +: 16];
            wire [15:0] ret_b = (!POOL_PREMUXED && pending_pool_q)
                ? native_b_read_data[(32+ch*4)*16 +: 16]
                : native_b_read_data[(ch*4)*16 +: 16];
            wire ch_live = (ch == 0) || !gray_q;

            reg [15:0] top_lo_q, top_hi_q;
            reg [15:0] mid_lo_q, mid_hi_q;
            reg [15:0] bot_lo_q, bot_hi_q;

            always @(posedge clk) begin
                if (ch_live) begin
                    if (shift_win) begin
                        top_lo_q <= top_hi_q;
                        mid_lo_q <= mid_hi_q;
                        bot_lo_q <= bot_hi_q;
                    end else begin
                        if (cap_ab && !pending_hi_q) begin
                            top_lo_q <= ret_a;
                            mid_lo_q <= ret_b;
                        end
                        if (cap_c && !pending_hi_q) begin
                            bot_lo_q <= ret_a;
                        end
                    end
                    if (cap_ab && pending_hi_q) begin
                        top_hi_q <= ret_a;
                        mid_hi_q <= ret_b;
                    end
                    if (cap_c && pending_hi_q) begin
                        bot_hi_q <= ret_a;
                    end
                end
            end

            /* verilator lint_off UNUSEDSIGNAL */
            wire [7:0] unused_top_hi = top_hi_q[15:8];
            wire [7:0] unused_mid_hi = mid_hi_q[15:8];
            wire [7:0] unused_bot_hi = bot_hi_q[15:8];
            /* verilator lint_on UNUSEDSIGNAL */

            wire [23:0] top_taps = {top_hi_q[7:0], top_lo_q};
            wire [23:0] mid_taps = {mid_hi_q[7:0], mid_lo_q};
            wire [23:0] bot_taps = {bot_hi_q[7:0], bot_lo_q};
            assign packed_taps[ch*72 +: 72] = {bot_taps, mid_taps, top_taps};
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            state_q <= ST_IDLE;
            active_q <= 1'b0;
            fault_q <= 1'b0;
            vector_valid_q <= 1'b0;
            pending_ab_q <= 1'b0;
            pending_c_q <= 1'b0;
        end else if (fault_now) begin
            fault_q <= 1'b1;
        end else if (!fault_q) begin
            pending_ab_q <= rd_ab_issue;
            pending_c_q  <= rd_c_issue;
            if (rd_ab_issue || rd_c_issue) begin
                pending_pool_q <= plan_pool;
                pending_hi_q   <= !command_accept && ((state_q == ST_RD_AB) || (state_q == ST_RD_C));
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
                row_base_q <= 10'd0;
                req_w_q <= 5'd1;
                state_q <= ST_RD0_C;
            end else begin
                case (state_q)
                    ST_RD0_AB: begin
                        state_q <= ST_RD0_C;
                    end
                    ST_RD0_C: begin
                        state_q <= ST_CAP0_C;
                    end
                    ST_CAP0_C: begin
                        req_w_q <= 5'd1;
                        state_q <= ST_RD_AB;
                    end
                    ST_RD_AB: begin
                        state_q <= ST_RD_C;
                    end
                    ST_RD_C: begin
                        state_q <= ST_CAP_C;
                    end
                    ST_CAP_C: begin
                        state_q <= ST_FILL;
                    end
                    ST_FILL: begin
                        vector_q <= k0_vector;
                        vector_valid_q <= 1'b1;
                        state_q <= ST_ISSUE;
                    end
                    ST_ISSUE: begin
                        if (response_accept) begin
                            if (!last_block) begin
                                vector_q <= k1_vector;
                                block_q <= 1'b1;
                            end else if (!last_column) begin
                                pixel_x_q <= pixel_x_q + 4'd1;
                                block_q <= 1'b0;
                                tag_q <= tag_q + 32'd1;
                                vector_valid_q <= 1'b0;
                                req_w_q <= {1'b0, pixel_x_q} + 5'd2;
                                state_q <= ST_RD_AB;
                            end else if (last_row) begin
                                vector_valid_q <= 1'b0;
                                active_q <= 1'b0;
                                state_q <= ST_IDLE;
                            end else begin
                                pixel_x_q <= 4'd0;
                                pixel_y_q <= pixel_y_q + 3'd1;
                                block_q <= 1'b0;
                                tag_q <= tag_q + 32'd1;
                                vector_valid_q <= 1'b0;
                                row_base_q <= row_base_q + 10'd34;
                                state_q <= ST_RD0_AB;
                            end
                        end
                    end
                    default: begin
                    end
                endcase
            end
        end
    end
endmodule
