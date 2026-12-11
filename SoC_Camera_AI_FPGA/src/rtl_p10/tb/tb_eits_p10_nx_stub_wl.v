`timescale 1ns/1ps
// tb_eits_p10_nx_stub_wl - behavioural stand-in of eits_p10_weight_loader (contract S3.1) for the node_exec TB.
//
// One job at a time, wl_req_ready high only when idle, one wl_done per request held until popped.  The bank is
// modelled as FREE / COMPUTE: LOAD_ARM on a non-FREE bank is fault 0x0B (no done effect), rows outside 1..512 or
// beyond the stage are fault 0x02.  LOAD_ARM takes LOAD_BASE + rows * k_per_row (+ random k_rnd) cycles; PARAM_FETCH reads
// the 144-byte group record at wl_req_paddr from the weight stage image (+VECDIR/stage.hex256, 256-bit beats at
// WSTAGE_BASE) and presents it as wl_pf_data = {shift[71:0], mult[287:0], bias[383:0]} (raw record words, lanes
// beyond the live lanes are not zeroed; lanes in pollute_mask carry garbage), RELEASE needs COMPUTE.  Every accepted job is logged in the n_* / last_*
// outputs for the testbench.  inj_fault raises a sticky fault with inj_code (the running job completes with
// wl_done_error).
module tb_eits_p10_nx_stub_wl #(
    parameter [31:0]  WSTAGE_BASE = 32'h1020_0000,
    parameter integer LOAD_BASE   = 12,
    parameter integer PARAM_LAT   = 14,
    parameter integer REL_LAT     = 3,
    parameter [31:0]  SEED        = 32'h1357_9BDF
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         wl_req_valid,
    output wire         wl_req_ready,
    input  wire [1:0]   wl_req_op,
    input  wire [11:0]  wl_req_row0,
    input  wire [9:0]   wl_req_rows,
    input  wire [31:0]  wl_req_owner,
    input  wire [31:0]  wl_req_layer,
    input  wire [31:0]  wl_req_paddr,
    output wire         wl_done_valid,
    input  wire         wl_done_ready,
    output wire         wl_done_error,
    output wire [743:0] wl_pf_data,
    output wire         wl_fault,
    output wire [7:0]   wl_fault_code,
    output wire         wl_progress,
    input  wire         inj_fault,
    input  wire [7:0]   inj_code,
    input  wire [15:0]  k_per_row,
    input  wire [15:0]  k_rnd,
    input  wire [15:0]  k_rdy,          // percent of cycles in which wl_req_ready is held low
    input  wire         inj_err_done,       // the next job completes with wl_done_error but no wl_fault
    input  wire [11:0]  pollute_mask,       // PARAM_FETCH: lanes set here carry garbage (the node must mask inactive lanes)
    output wire [2:0]   bank_state,
    output wire         idle,
    output reg  [31:0]  n_load,
    output reg  [31:0]  n_param,
    output reg  [31:0]  n_rel,
    output reg  [11:0]  last_row0,
    output reg  [9:0]   last_rows,
    output reg  [31:0]  last_owner,
    output reg  [31:0]  last_layer,
    output reg  [31:0]  last_paddr,
    output reg  [1:0]   last_op
);
    reg [255:0] stage [0:14101];
    string vecdir;
    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NODE_EXEC: FAIL missing +VECDIR (weight loader stub)");
            $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
        end
        $readmemh({vecdir, "/stage.hex256"}, stage);
        if ((^stage[0] === 1'bx) || (^stage[14101] === 1'bx)) begin
            $display("TB_P10_NODE_EXEC: FAIL stage.hex256 missing or short in %0s", vecdir);
            $fatal(1, "TB_P10_NODE_EXEC: FAIL vector files");
        end
    end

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

    localparam [2:0] BK_FREE = 3'd0, BK_COMPUTE = 3'd3;
    reg [31:0] rnd_q;
    reg [1:0]  st_q;               // 0 idle, 1 busy, 2 done pending
    reg [31:0] timer_q;
    reg [2:0]  bank_q;
    reg        fault_q;
    reg [7:0]  code_q;
    reg        err_q;
    reg [743:0] pf_q;
    reg        prog_q;
    reg [1:0]  op_q;
    reg gate_q;
    assign wl_req_ready  = rst_n && (st_q == 2'd0) && !gate_q;
    assign wl_done_valid = (st_q == 2'd2);
    assign wl_done_error = err_q;
    assign wl_pf_data    = pf_q;
    assign wl_fault      = fault_q;
    assign wl_fault_code = code_q;
    assign wl_progress   = prog_q;
    assign bank_state    = bank_q;
    assign idle          = (st_q == 2'd0);

    // 144-byte record at byte address paddr -> {shift, mult, bias}
    reg [1279:0] win;
    reg [1151:0] rec;
    reg [31:0]   w [0:35];
    integer      wi, bi;
    reg [31:0]   off;
    reg [743:0]  pf_v;
    task fetch_record;
        input [31:0] addr;
        begin
            off = addr - WSTAGE_BASE;
            win = {stage[(off >> 5) + 4], stage[(off >> 5) + 3], stage[(off >> 5) + 2], stage[(off >> 5) + 1],
                   stage[off >> 5]};
            rec = win >> (8 * (off & 31));
            for (wi = 0; wi < 36; wi = wi + 1) w[wi] = rec[32 * wi +: 32];
            for (bi = 0; bi < 12; bi = bi + 1) begin
                pf_v[32 * bi +: 32]       = pollute_mask[bi] ? 32'hDEAD_BEEF : w[bi];
                pf_v[384 + 24 * bi +: 24] = pollute_mask[bi] ? 24'hABC_DEF     : w[12 + bi][23:0];
                pf_v[672 + 6 * bi +: 6]   = pollute_mask[bi] ? 6'h2A           : w[24 + bi][5:0];
            end
            pf_q <= pf_v;
        end
    endtask

    always @(posedge clk) begin
        if (!rst_n) begin
            rnd_q   <= SEED;
            gate_q  <= 1'b0;
            st_q    <= 2'd0;
            timer_q <= 32'd0;
            bank_q  <= BK_FREE;
            fault_q <= 1'b0;
            code_q  <= 8'd0;
            err_q   <= 1'b0;
            prog_q  <= 1'b0;
            n_load  <= 32'd0;
            n_param <= 32'd0;
            n_rel   <= 32'd0;
        end else begin
            rnd_q  <= xs(rnd_q);
            gate_q <= (k_rdy != 0) && ((rnd_q % 100) < k_rdy);
            prog_q <= 1'b0;
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                code_q  <= inj_code;
            end
            case (st_q)
                2'd0: if (wl_req_valid && wl_req_ready) begin
                    prog_q    <= 1'b1;
                    last_op   <= wl_req_op;
                    last_row0 <= wl_req_row0;
                    last_rows <= wl_req_rows;
                    last_owner <= wl_req_owner;
                    last_layer <= wl_req_layer;
                    last_paddr <= wl_req_paddr;
                    op_q      <= wl_req_op;
                    err_q     <= fault_q || inj_err_done;
                    st_q      <= 2'd1;
                    case (wl_req_op)
                        2'd0: begin
                            n_load  <= n_load + 32'd1;
                            timer_q <= LOAD_BASE + k_per_row * wl_req_rows + ((k_rnd != 0) ? (rnd_q % k_rnd) : 0);
                            if (bank_q != BK_FREE) begin
                                fault_q <= 1'b1; code_q <= 8'h0B; err_q <= 1'b1;
                            end else if (wl_req_rows == 10'd0 || wl_req_rows > 10'd512 ||
                                         ({20'd0, wl_req_row0} + {22'd0, wl_req_rows} > 32'd2040)) begin
                                fault_q <= 1'b1; code_q <= 8'h02; err_q <= 1'b1;
                            end
                        end
                        2'd1: begin
                            n_rel   <= n_rel + 32'd1;
                            timer_q <= REL_LAT + ((k_rnd != 0) ? (rnd_q % k_rnd) : 0);
                            if (bank_q != BK_COMPUTE) begin
                                err_q <= 1'b1; fault_q <= 1'b1; code_q <= 8'h09;
                            end
                        end
                        2'd2: begin
                            n_param <= n_param + 32'd1;
                            timer_q <= PARAM_LAT + ((k_rnd != 0) ? (rnd_q % k_rnd) : 0);
                            if (wl_req_paddr[3:0] != 4'd0 || wl_req_paddr < WSTAGE_BASE) begin
                                fault_q <= 1'b1; code_q <= 8'h02; err_q <= 1'b1;
                            end else begin
                                fetch_record(wl_req_paddr);
                            end
                        end
                        default: begin
                            fault_q <= 1'b1; code_q <= 8'h0B; err_q <= 1'b1; timer_q <= 32'd2;
                        end
                    endcase
                end
                2'd1: begin
                    if (timer_q > 32'd1) timer_q <= timer_q - 32'd1;
                    else begin
                        if (!err_q) begin
                            if (op_q == 2'd0) bank_q <= BK_COMPUTE;
                            if (op_q == 2'd1) bank_q <= BK_FREE;
                        end
                        st_q <= 2'd2;
                    end
                end
                2'd2: if (wl_done_ready) begin
                    prog_q <= 1'b1;
                    st_q   <= 2'd0;
                end
                default: st_q <= 2'd0;
            endcase
        end
    end
endmodule
