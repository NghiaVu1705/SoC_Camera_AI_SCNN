// Self-checking unit TB for eits_weight_bank_core_guarded (GG parameter):
// LOAD 1 row x 48 words, COMPUTE, READ, RELEASE; error codes; ABORT.
`timescale 1ns/1ps
module tb_eits_weight_bank #(parameter GG = 1);
    reg clk = 0, rst_n = 0;
    reg cmd_valid = 0;
    wire cmd_ready;
    reg [1:0] cmd_op = 0;
    reg [31:0] cmd_owner = 0, cmd_layer = 0;
    reg [9:0] cmd_rows = 0;
    reg [15:0] cmd_words = 0;
    reg [1:0] cmd_load_mode = 0;
    wire cmd_rsp_valid;
    reg cmd_rsp_ready = 0;
    wire [1:0] cmd_rsp_op;
    wire [31:0] cmd_rsp_owner, cmd_rsp_layer;
    wire [3:0] cmd_rsp_error;
    reg load_valid = 0;
    wire load_ready;
    reg [31:0] load_owner = 0, load_layer = 0;
    reg [15:0] load_word_index = 0;
    reg [31:0] load_data = 0;
    reg load_last = 0;
    wire load_done_valid;
    reg load_done_ready = 0;
    wire [31:0] load_done_owner, load_done_layer;
    wire [3:0] load_done_error;
    reg rd_valid = 0;
    wire rd_ready;
    reg [31:0] rd_owner = 0, rd_layer = 0;
    reg [9:0] rd_row = 0;
    reg [31:0] rd_tag = 0;
    wire rd_rsp_valid;
    reg rd_rsp_ready = 0;
    wire [31:0] rd_rsp_owner, rd_rsp_layer;
    wire [9:0] rd_rsp_row;
    wire [31:0] rd_rsp_tag;
    wire [3:0] rd_rsp_error;
    wire [1535:0] rd_rsp_weights;
    wire [2:0] bank_state;
    wire owned;
    wire [31:0] owner_tag, layer_tag;
    wire layer_valid;
    wire [9:0] allocated_rows;
    wire [15:0] expected_words, loaded_words;
    wire [3:0] fault_code;
    reg guard_failed = 0, guard_kill = 0;
    wire obs_W, obs_O, obs_local_sticky;
    wire [7:0] obs_code;
    wire [1:0] obs_origin;
    wire [4:0] obs_avail;
    wire [31:0] obs_txn, obs_ctx, obs_src, obs_dst;
    wire [11:0] obs_lane;
    wire candidate_cmd_ready, candidate_load_ready, candidate_bulk_ready, candidate_rd_ready;
    wire candidate_cmd_fire, candidate_load_fire, candidate_bulk_fire, candidate_rd_fire;
    wire candidate_cmd_rsp_valid, candidate_load_done_valid, candidate_rd_rsp_valid;
    wire candidate_cmd_rsp_pop, candidate_load_done_pop, candidate_rd_rsp_pop;
    wire candidate_rd_rsp_space;
    wire [3:0] observed_command_error, observed_load_error, observed_read_error;
    wire [47:0] candidate_native_ce, candidate_native_wre;
    wire [13:0] candidate_native_address;
    wire [1535:0] candidate_native_write_data;
    wire [1:0] owner_load_mode;
    wire [8:0] owner_load_row;
    wire [3:0] owner_load_pe;
    wire [1:0] owner_load_bank;
    wire [2:0] owner_load_chunk;
    wire [15:0] observed_load_word_index;
    wire observed_load_word_index_valid;
    integer i, errors = 0, checks = 0, stuck = 0;
    reg [3:0] got_rsp;
    reg [31:0] exp_data [0:47];
    reg [15:0] rd_data;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));
    reg debug_on = 1;
    integer dbg_count = 0;
    always @(posedge clk) if (debug_on) begin
        dbg_count = dbg_count + 1;
        if (dbg_count < 40)
            $display("TB_WB: dbg t=%0t rst=%0d rdy=%0d rspv=%0d state=%0d gate=%0d cst=%0d",
                $time, rst_n, cmd_ready, cmd_rsp_valid, bank_state,
                u.gate_p, u.c_st);
        else debug_on = 0;
    end

    eits_weight_bank_core_guarded #(.GLOBAL_GUARD(GG)) u (
        .clk(clk), .rst_n(rst_n), .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cmd_op(cmd_op), .cmd_owner_tag(cmd_owner), .cmd_layer_tag(cmd_layer),
        .cmd_rows(cmd_rows), .cmd_words(cmd_words), .cmd_load_mode(cmd_load_mode),
        .cmd_rsp_valid(cmd_rsp_valid), .cmd_rsp_ready(cmd_rsp_ready),
        .cmd_rsp_op(cmd_rsp_op), .cmd_rsp_owner_tag(cmd_rsp_owner),
        .cmd_rsp_layer_tag(cmd_rsp_layer), .cmd_rsp_error(cmd_rsp_error),
        .load_valid(load_valid), .load_ready(load_ready), .load_owner_tag(load_owner),
        .load_layer_tag(load_layer), .load_word_index(load_word_index),
        .load_data(load_data), .load_last(load_last), .bulk_valid(1'b0),
        .bulk_ready(candidate_bulk_ready), .bulk_owner_tag(32'd0), .bulk_layer_tag(32'd0),
        .bulk_word_index(16'd0), .bulk_data(256'd0), .bulk_keep(32'd0), .bulk_last(1'b0),
        .load_done_valid(load_done_valid), .load_done_ready(load_done_ready),
        .load_done_owner_tag(load_done_owner), .load_done_layer_tag(load_done_layer),
        .load_done_error(load_done_error), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .rd_owner_tag(rd_owner), .rd_layer_tag(rd_layer), .rd_row(rd_row), .rd_tag(rd_tag),
        .rd_rsp_valid(rd_rsp_valid), .rd_rsp_ready(rd_rsp_ready),
        .rd_rsp_owner_tag(rd_rsp_owner), .rd_rsp_layer_tag(rd_rsp_layer),
        .rd_rsp_row(rd_rsp_row), .rd_rsp_tag(rd_rsp_tag), .rd_rsp_error(rd_rsp_error),
        .rd_rsp_weights(rd_rsp_weights), .bank_state(bank_state), .owned(owned),
        .owner_tag(owner_tag), .layer_tag(layer_tag), .layer_valid(layer_valid),
        .allocated_rows(allocated_rows), .expected_words(expected_words),
        .loaded_words(loaded_words), .fault_code(fault_code),
        .guard_failed(guard_failed), .guard_kill(guard_kill), .obs_W(obs_W), .obs_O(obs_O),
        .obs_local_sticky(obs_local_sticky), .obs_current_code(obs_code),
        .obs_record_origin(obs_origin), .obs_record_available(obs_avail),
        .obs_transaction_tag(obs_txn), .obs_context_tag(obs_ctx), .obs_source_tag(obs_src),
        .obs_destination_tag(obs_dst), .obs_lane_error(obs_lane),
        .candidate_cmd_ready(candidate_cmd_ready), .candidate_load_ready(candidate_load_ready),
        .candidate_bulk_ready(candidate_bulk_ready), .candidate_rd_ready(candidate_rd_ready),
        .candidate_cmd_fire(candidate_cmd_fire), .candidate_load_fire(candidate_load_fire),
        .candidate_bulk_fire(candidate_bulk_fire), .candidate_rd_fire(candidate_rd_fire),
        .candidate_cmd_rsp_valid(candidate_cmd_rsp_valid),
        .candidate_load_done_valid(candidate_load_done_valid),
        .candidate_rd_rsp_valid(candidate_rd_rsp_valid),
        .candidate_cmd_rsp_pop(candidate_cmd_rsp_pop),
        .candidate_load_done_pop(candidate_load_done_pop),
        .candidate_rd_rsp_pop(candidate_rd_rsp_pop),
        .candidate_rd_rsp_space(candidate_rd_rsp_space),
        .observed_command_error(observed_command_error),
        .observed_load_error(observed_load_error),
        .observed_read_error(observed_read_error),
        .candidate_native_ce(candidate_native_ce), .candidate_native_wre(candidate_native_wre),
        .candidate_native_address(candidate_native_address),
        .candidate_native_write_data(candidate_native_write_data),
        .owner_load_mode(owner_load_mode), .owner_load_row(owner_load_row),
        .owner_load_pe(owner_load_pe), .owner_load_bank(owner_load_bank),
        .owner_load_chunk(owner_load_chunk),
        .observed_load_word_index(observed_load_word_index),
        .observed_load_word_index_valid(observed_load_word_index_valid));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; cmd_valid = 0; load_valid = 0; rd_valid = 0;
            cmd_rsp_ready = 0; load_done_ready = 0; rd_rsp_ready = 0;
            guard_failed = 0; guard_kill = 0;
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    task send_cmd(input [1:0] op, input [31:0] own, input [31:0] lay, input [9:0] rows,
                  input [15:0] words, input [1:0] mode, output [3:0] err, output got);
        integer w;
        begin
            @(negedge clk); cmd_valid = 1; cmd_op = op; cmd_owner = own; cmd_layer = lay;
            cmd_rows = rows; cmd_words = words; cmd_load_mode = mode;
            #1;
            if (!cmd_ready) begin
                err = 4'hF; got = 1'b0; cmd_valid = 0;
            end else begin
                @(posedge clk); @(negedge clk); cmd_valid = 0;
                w = 0;
                while (!cmd_rsp_valid && w < 20) begin @(posedge clk); w = w + 1; end
                @(negedge clk);
                if (!cmd_rsp_valid) begin err = 4'hF; got = 1'b0; end
                else begin
                    err = cmd_rsp_error; got = 1'b1;
                    cmd_rsp_ready = 1; @(posedge clk); @(negedge clk); cmd_rsp_ready = 0;
                end
            end
        end
    endtask

    initial begin
        $display("TB_WB: enter test initial");
        reset_dut();
        $display("TB_WB: reset done");
        // LOAD 1 row, 48 words
        $display("TB_WB: stage // LOAD 1 row, 48 words");
        send_cmd(2'd0, 32'h11, 32'h22, 10'd1, 16'd48, 2'd0, rd_data[3:0], got_rsp);
        checks = checks + 1;
        if (rd_data[3:0] != 4'd0) begin errors = errors + 1;
            $display("TB_WB: MISMATCH load cmd err=%0d", rd_data[3:0]); end
        // beats
        $display("TB_WB: stage // beats");
        for (i = 0; i < 48; i = i + 1) begin
            exp_data[i] = 32'h1000 + i;
            @(negedge clk); load_valid = 1; load_owner = 32'h11; load_layer = 32'h22;
            load_word_index = i[15:0]; load_data = 32'h1000 + i; load_last = (i == 47);
            @(posedge clk);
            stuck = 0;
            while (!load_ready && stuck < 30) begin
                @(posedge clk); stuck = stuck + 1;
            end
            if (!load_ready) begin
                $display("TB_WB: load stall i=%0d state=%0d done=%0d word=%0d rspv=%0d",
                    i, bank_state, load_done_valid, load_word_index, cmd_rsp_valid);
                i = 48;
            end
            @(negedge clk); load_valid = 0;
        end
        while (!load_done_valid) @(posedge clk);
        $display("TB_WB: stage while (!load_done_valid) @(posedge clk);");
        @(negedge clk);
        checks = checks + 1;
        if (load_done_error != 4'd0 || loaded_words != 16'd48) begin errors = errors + 1;
            $display("TB_WB: MISMATCH load done err=%0d words=%0d", load_done_error, loaded_words); end
        load_done_ready = 1; @(posedge clk); @(negedge clk); load_done_ready = 0;
        // COMPUTE
        $display("TB_WB: stage // COMPUTE");
        send_cmd(2'd1, 32'h11, 32'h22, 10'd0, 16'd0, 2'd0, rd_data[3:0], got_rsp);
        checks = checks + 1;
        if (rd_data[3:0] != 4'd0 || layer_valid !== 1'b1) begin errors = errors + 1;
            $display("TB_WB: MISMATCH compute err=%0d layer_valid=%0d", rd_data[3:0], layer_valid); end
        // READ row 0
        $display("TB_WB: stage // READ row 0");
        @(negedge clk); rd_valid = 1; rd_owner = 32'h11; rd_layer = 32'h22; rd_row = 10'd0; rd_tag = 32'h55;
        @(posedge clk); while (!rd_ready) @(posedge clk);
        @(negedge clk); rd_valid = 0;
        while (!rd_rsp_valid) @(posedge clk);
        @(negedge clk);
        checks = checks + 1;
        if (rd_rsp_error != 4'd0) begin errors = errors + 1;
            $display("TB_WB: MISMATCH read err=%0d", rd_rsp_error); end
        for (i = 0; i < 48; i = i + 1) begin
            checks = checks + 1;
            if (rd_rsp_weights[i*32 +: 32] !== exp_data[i]) begin
                errors = errors + 1;
                $display("TB_WB: MISMATCH read unit=%0d data=%h exp=%h", i, rd_rsp_weights[i*32 +: 32], exp_data[i]);
                if (errors > 8) i = 48;
            end
        end
        rd_rsp_ready = 1; @(posedge clk); @(negedge clk); rd_rsp_ready = 0;
        // RELEASE
        $display("TB_WB: stage // RELEASE");
        send_cmd(2'd2, 32'h11, 32'h22, 10'd0, 16'd0, 2'd0, rd_data[3:0], got_rsp);
        checks = checks + 1;
        if (rd_data[3:0] != 4'd0 || owned !== 1'b0) begin errors = errors + 1;
            $display("TB_WB: MISMATCH release err=%0d owned=%0d", rd_data[3:0], owned); end
        // error: LOAD rows=0 -> E_ROWS=4 (GG1: no public response)
        reset_dut();
        send_cmd(2'd0, 32'h11, 32'h22, 10'd0, 16'd0, 2'd0, rd_data[3:0], got_rsp);
        checks = checks + 1;
        if ((GG == 1 && got_rsp !== 1'b0) || (GG == 0 && (got_rsp !== 1'b1 || rd_data[3:0] != 4'd4))) begin
            errors = errors + 1;
            $display("TB_WB: MISMATCH rows error=%0d got=%0d GG=%0d", rd_data[3:0], got_rsp, GG); end
        if (GG == 1 && !obs_local_sticky && observed_command_error != 4'd4) begin
            errors = errors + 1;
            $display("TB_WB: MISMATCH rows diagnostic err=%0d sticky=%0d", observed_command_error, obs_local_sticky); end
        // error: LOAD words mismatch -> E_LENGTH=5
        reset_dut();
        send_cmd(2'd0, 32'h11, 32'h22, 10'd2, 16'd48, 2'd0, rd_data[3:0], got_rsp);
        checks = checks + 1;
        if ((GG == 1 && got_rsp !== 1'b0) || (GG == 0 && (got_rsp !== 1'b1 || rd_data[3:0] != 4'd5))) begin
            errors = errors + 1;
            $display("TB_WB: MISMATCH length error=%0d got=%0d GG=%0d", rd_data[3:0], got_rsp, GG); end
        // error: bad beat owner -> E_OWNER=2 (GG0 response, GG1 sticky)
        reset_dut();
        send_cmd(2'd0, 32'h11, 32'h22, 10'd1, 16'd48, 2'd0, rd_data[3:0], got_rsp);
        @(negedge clk); load_valid = 1; load_owner = 32'h99; load_layer = 32'h22;
        load_word_index = 16'd0; load_data = 32'h1; load_last = 1'b0;
        @(posedge clk); @(negedge clk); load_valid = 0;
        repeat (4) @(posedge clk);
        checks = checks + 1;
        if (GG == 1) begin
            if (!obs_local_sticky && !obs_W) begin errors = errors + 1;
                $display("TB_WB: MISMATCH bad owner GG1 sticky=%0d W=%0d", obs_local_sticky, obs_W); end
        end else begin
            if (!load_done_valid || load_done_error != 4'd2) begin errors = errors + 1;
                $display("TB_WB: MISMATCH bad owner GG0 done=%0d err=%0d", load_done_valid, load_done_error); end
        end
        // ABORT from LOAD state: accepted, then state FAULT
        reset_dut();
        send_cmd(2'd0, 32'h11, 32'h22, 10'd1, 16'd48, 2'd0, rd_data[3:0], got_rsp);
        send_cmd(2'd3, 32'h11, 32'h22, 10'd0, 16'd0, 2'd0, rd_data[3:0], got_rsp);
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (got_rsp && rd_data[3:0] != 4'd0) begin errors = errors + 1;
            $display("TB_WB: MISMATCH abort err=%0d", rd_data[3:0]); end
        // GG1: guard F blocks command acceptance
        if (GG == 1) begin
            reset_dut(); guard_failed = 1;
            @(negedge clk); cmd_valid = 1; cmd_op = 2'd0; cmd_owner = 32'h11; cmd_layer = 32'h22;
            cmd_rows = 10'd1; cmd_words = 16'd48; cmd_load_mode = 2'd0;
            #1;
            checks = checks + 1;
            if (cmd_ready !== 1'b0) begin errors = errors + 1;
                $display("TB_WB: MISMATCH guard F cmd_ready=%0d", cmd_ready); end
            @(negedge clk); cmd_valid = 0; guard_failed = 0;
        end
        if (errors == 0) $display("TB_WB: PASS checks=%0d errors=0 (GG=%0d)", checks, GG);
        else $display("TB_WB: FAIL checks=%0d errors=%0d (GG=%0d)", checks, errors, GG);
        $finish;
    end
    initial begin #20000000; $display("TB_WB: FAIL watchdog"); $fatal(1); end
endmodule
