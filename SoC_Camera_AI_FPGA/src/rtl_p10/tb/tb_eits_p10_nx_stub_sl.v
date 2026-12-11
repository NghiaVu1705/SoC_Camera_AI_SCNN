`timescale 1ns/1ps
// tb_eits_p10_nx_stub_sl - behavioural stand-in of eits_p10_source_loader (contract S3.2) for the node_exec TB.
//
// Job channel: sl_req_ready is high while fewer than two jobs are queued or active (the real loader accepts a
// second job while the first one streams, depth 2); jobs complete in order, sl_done_valid is held until popped.
// A job starts only when its pool is free (free_q set by sl_pool_free_pulse, cleared when a job on that pool
// starts): at start loaded[p]=0, mode_load[p]=1, generation[p]=sl_gen; at completion loaded[p]=1, mode_load[p]=0
// (hub flag protocol, W4).  The load takes k_min..k_max random cycles (run-time inputs).  sl_init_done rises INIT_CYCLES
// (or k_init when nonzero) after reset (the pool init sweep of the real loader, 2,048 cycles in S3.2).  Faults: geometry outside the loader limits (hp > 24,
// wp > 40, nchan > 128, layout > 6) 0x02; a job for a pool that still has an incomplete job 0x0B; inj_fault.
// start_evt / start_pool / done_evt are one-cycle pulses for the testbench monitors.
module tb_eits_p10_nx_stub_sl #(
    parameter integer INIT_CYCLES = 64,
    parameter [31:0]  SEED        = 32'h0BAD_F00D
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         sl_req_valid,
    output wire         sl_req_ready,
    input  wire [2:0]   sl_layout,
    input  wire         sl_pool,
    input  wire [63:0]  sl_gen,
    input  wire [31:0]  sl_src_base,
    input  wire [9:0]   sl_in_h,
    input  wire [9:0]   sl_in_w,
    input  wire [7:0]   sl_cbase,
    input  wire [7:0]   sl_nchan,
    input  wire [5:0]   sl_hp,
    input  wire [5:0]   sl_wp,
    input  wire [15:0]  sl_oy,
    input  wire [15:0]  sl_ox,
    output wire         sl_done_valid,
    input  wire         sl_done_ready,
    input  wire [1:0]   sl_pool_free_pulse,
    output wire         sl_init_done,
    output wire         sl_fault,
    output wire [7:0]   sl_fault_code,
    output wire         sl_progress,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire [15:0]  k_min,
    input  wire [15:0]  k_max,
    input  wire         inj_spurious,       // a completion without a job (protocol violation of the child)
    input  wire [15:0]  k_rdy,              // percent of cycles in which sl_req_ready is held low
    input  wire [15:0]  k_init,             // init sweep length in cycles (0: INIT_CYCLES), sampled while in reset
    output wire [1:0]   pool_loaded,
    output wire [1:0]   pool_mode_load,
    output wire [127:0] pool_generation,
    output wire [1:0]   free_flags,
    output wire         busy,
    output reg          start_evt,
    output reg          start_pool,
    output reg          done_evt,
    output reg  [31:0]  n_jobs
);
    function [31:0] xs;
        input [31:0] s;
        reg   [31:0] t;
        begin
            t = s ^ (s << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    reg [31:0] rnd_q;
    reg [31:0] init_q;
    reg [31:0] init_len_q;
    reg        init_done_q;
    reg [63:0] gen_q   [0:1];
    reg [1:0]  free_q;
    reg [1:0]  loaded_q, mload_q;
    reg [1:0]  inc_q;                  // per pool: a job is queued or active (not complete)
    reg        jq_pool [0:1];
    reg [63:0] jq_gen  [0:1];
    reg        wr_q, rd_q;
    reg [1:0]  jq_cnt;                 // queued, not started
    reg        act_q;
    reg        act_pool_q;
    reg [31:0] timer_q;
    reg [1:0]  dn_cnt;
    reg        fault_q;
    reg [7:0]  code_q;
    reg        prog_q;

    reg gate_q;
    assign sl_req_ready  = init_done_q && ((jq_cnt + {1'b0, act_q}) < 2'd2) && !gate_q;
    assign sl_init_done  = init_done_q;
    assign sl_done_valid = (dn_cnt != 2'd0);
    assign sl_fault      = fault_q;
    assign sl_fault_code = code_q;
    assign sl_progress   = prog_q;
    assign pool_loaded   = loaded_q;
    assign pool_mode_load = mload_q;
    assign pool_generation = {gen_q[1], gen_q[0]};
    assign free_flags    = free_q;
    assign busy          = (jq_cnt != 2'd0) || act_q || (dn_cnt != 2'd0);

    wire push  = sl_req_valid && sl_req_ready;
    wire pop   = sl_done_valid && sl_done_ready;
    wire hp_q  = jq_pool[rd_q];
    wire start = !act_q && (jq_cnt != 2'd0) && free_q[hp_q] && !fault_q;
    wire fin   = act_q && (timer_q <= 32'd1);
    wire bad_geo = (sl_hp > 6'd24) || (sl_wp > 6'd40) || (sl_nchan > 8'd128) || (sl_layout > 3'd6) ||
                   (sl_hp == 6'd0) || (sl_wp == 6'd0);
    always @(posedge clk) begin
        if (!rst_n) begin
            rnd_q       <= SEED;
            gate_q      <= 1'b0;
            init_q      <= 32'd0;
            init_len_q  <= (k_init != 16'd0) ? {16'd0, k_init} : INIT_CYCLES;
            init_done_q <= 1'b0;
            free_q      <= 2'b00;
            loaded_q    <= 2'b00;
            mload_q     <= 2'b00;
            inc_q       <= 2'b00;
            jq_cnt      <= 2'd0;
            wr_q        <= 1'b0;
            rd_q        <= 1'b0;
            act_q       <= 1'b0;
            dn_cnt      <= 2'd0;
            fault_q     <= 1'b0;
            code_q      <= 8'd0;
            prog_q      <= 1'b0;
            start_evt   <= 1'b0;
            start_pool  <= 1'b0;
            done_evt    <= 1'b0;
            n_jobs      <= 32'd0;
            gen_q[0]    <= 64'd1;
            gen_q[1]    <= 64'd1;
        end else begin
            rnd_q     <= xs(rnd_q);
            gate_q    <= (k_rdy != 0) && ((rnd_q % 100) < k_rdy);
            prog_q    <= 1'b0;
            start_evt <= 1'b0;
            done_evt  <= 1'b0;
            if (!init_done_q) begin
                if (init_q >= init_len_q) init_done_q <= 1'b1;
                else init_q <= init_q + 32'd1;
            end
            if (inj_fault && !fault_q) begin fault_q <= 1'b1; code_q <= inj_code; end
            // free flags: pulse sets, a started job on the pool clears
            free_q <= (free_q | sl_pool_free_pulse) & ~(start ? (hp_q ? 2'b10 : 2'b01) : 2'b00);
            if (push) begin
                prog_q        <= 1'b1;
                n_jobs        <= n_jobs + 32'd1;
                jq_pool[wr_q] <= sl_pool;
                jq_gen[wr_q]  <= sl_gen;
                wr_q          <= ~wr_q;
                if (bad_geo) begin fault_q <= 1'b1; code_q <= 8'h02; end
                if (inc_q[sl_pool]) begin fault_q <= 1'b1; code_q <= 8'h0B; end
            end
            if (start) begin
                rd_q       <= ~rd_q;
                act_q      <= 1'b1;
                act_pool_q <= hp_q;
                timer_q    <= k_min + ((k_max > k_min) ? (rnd_q % (k_max - k_min + 1)) : 0);
                loaded_q[hp_q] <= 1'b0;
                mload_q[hp_q]  <= 1'b1;
                gen_q[hp_q]    <= jq_gen[rd_q];
                start_evt  <= 1'b1;
                start_pool <= hp_q;
            end else if (act_q) begin
                timer_q <= timer_q - 32'd1;
            end
            if (fin) begin
                act_q                <= 1'b0;
                loaded_q[act_pool_q] <= 1'b1;
                mload_q[act_pool_q]  <= 1'b0;
                prog_q               <= 1'b1;
                done_evt             <= 1'b1;
            end
            inc_q <= (inc_q | (push ? (sl_pool ? 2'b10 : 2'b01) : 2'b00)) &
                     ~(fin ? (act_pool_q ? 2'b10 : 2'b01) : 2'b00);
            case ({push, start})
                2'b10: jq_cnt <= jq_cnt + 2'd1;
                2'b01: jq_cnt <= jq_cnt - 2'd1;
                default: ;
            endcase
            case ({fin | inj_spurious, pop})
                2'b10: dn_cnt <= dn_cnt + 2'd1;
                2'b01: dn_cnt <= dn_cnt - 2'd1;
                default: ;
            endcase
        end
    end
    wire unused_ok = &{1'b0, sl_src_base, sl_in_h, sl_in_w, sl_cbase, sl_oy, sl_ox, 1'b0};
endmodule
