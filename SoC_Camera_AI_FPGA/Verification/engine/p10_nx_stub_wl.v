// p10_nx_stub_wl - weight loader + weight-bank state model for the independent node_exec testbench
// (block NX, contract S3.1 weight loader job port, S4.1 WGT, W2/W3 bank tags).
//
// Job port semantics (contract S3.1): one job at a time (wl_req_ready only when idle); op 0 LOAD_ARM (bank must be FREE; ends with the
// bank in COMPUTE owned by wl_req_owner / wl_req_layer), op 1 RELEASE (bank COMPUTE with the same tags; ends FREE), op 2 PARAM_FETCH
// (wl_req_paddr = byte address of a 144 B group record in the weight stage, returns wl_pf_data = {shift[71:0], mult[287:0],
// bias[383:0]} with bias[32i+:32] = u32 word i, mult[24i+:24] = word 12+i [23:0], shift[6i+:6] = word 24+i [5:0]).  The weight stage
// image (stage.hex256: 256-bit beats, lowest address byte = least significant byte) is read with $readmemh from +HEXDIR.
// Done is held (wl_done_valid) until wl_done_ready.  A protocol violation of the DUT (LOAD_ARM on a non-FREE bank, RELEASE with foreign
// tags, PARAM_FETCH outside the parameter area / misaligned) is a TESTBENCH ERROR and also raises wl_fault 0x0B like the real loader.
`timescale 1ns/1ps
module p10_nx_stub_wl #(
    parameter [31:0] WSTAGE_BASE = 32'h1020_0000,
    parameter [31:0] SEED = 32'h1357_9BDF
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
    // knobs
    input  wire [15:0]  k_base,
    input  wire [7:0]   k_row,        // cycles per 4 rows of a LOAD_ARM
    input  wire [7:0]   k_rnd,        // random extra cycles (0..k_rnd)
    input  wire         rnd_ready,
    input  wire         hang,         // LOAD_ARM never completes, no progress
    input  wire         inj_fault,    // pulse: sticky fault
    input  wire [7:0]   inj_code,
    input  wire         inj_done_err, // next done carries wl_done_error
    input  wire         silent,       // suppress progress pulses
    // status
    output wire [2:0]   bank_state,
    output wire [31:0]  bank_owner,
    output wire [31:0]  bank_layer,
    output wire [11:0]  bank_row0,
    output wire [9:0]   bank_rows,
    output wire         idle,
    output reg  [31:0]  errs,
    output reg  [31:0]  checks,
    output reg  [31:0]  n_load,
    output reg  [31:0]  n_param,
    output reg  [31:0]  n_rel,
    output reg          pop_pulse
);
    localparam [2:0] B_FREE = 3'd0, B_LOAD = 3'd1, B_COMPUTE = 3'd3;
    reg [255:0] stage [0:16383];
    integer     stage_beats;

    reg [2:0]   bstate;
    reg [31:0]  bowner, blayer;
    reg [11:0]  brow0;
    reg [9:0]   brows;
    reg [1:0]   st;                // 0 idle, 1 busy, 2 done pending
    reg [1:0]   op_q;
    reg [31:0]  tmr;
    reg [743:0] pf_q;
    reg         fault_q;
    reg [7:0]   code_q;
    reg         derr_q;
    reg         derr_arm;
    reg         prog_q;
    reg [31:0]  rng;
    reg [3:0]   pcnt;

    assign wl_req_ready = (st == 2'd0) && !fault_q && (!rnd_ready || rng[4]);
    assign wl_done_valid = (st == 2'd2) && !fault_q;
    assign wl_done_error = (st == 2'd2) && derr_q;
    assign wl_pf_data = pf_q;
    assign wl_fault = fault_q;
    assign wl_fault_code = code_q;
    assign wl_progress = prog_q;
    assign bank_state = bstate;
    assign bank_owner = bowner;
    assign bank_layer = blayer;
    assign bank_row0 = brow0;
    assign bank_rows = brows;
    assign idle = (st == 2'd0);

    function [31:0] xs;
        input [31:0] s;
        reg [31:0] t;
        begin
            t = s;
            t = t ^ (t << 13);
            t = t ^ (t >> 17);
            t = t ^ (t << 5);
            xs = t;
        end
    endfunction

    // PARAM_FETCH data of the 144 B record at byte address `addr` of the weight stage
    reg [1279:0] big;
    reg [1151:0] win;
    reg [383:0]  p_bias;
    reg [287:0]  p_mult;
    reg [71:0]   p_shift;
    integer      pi, pbeat, psh;
    task fetch_param;
        input [31:0] addr;
        begin
            pbeat = (addr - WSTAGE_BASE) >> 5;
            psh = ((addr - WSTAGE_BASE) & 31) * 8;
            big = {stage[pbeat + 4], stage[pbeat + 3], stage[pbeat + 2], stage[pbeat + 1], stage[pbeat]};
            win = big >> psh;
            for (pi = 0; pi < 12; pi = pi + 1) begin
                p_bias[32 * pi +: 32] = win[32 * pi +: 32];
                p_mult[24 * pi +: 24] = win[32 * (12 + pi) +: 24];
                p_shift[6 * pi +: 6] = win[32 * (24 + pi) +: 6];
            end
            pf_q <= {p_shift, p_mult, p_bias};
        end
    endtask

    reg bad;
    always @(posedge clk) begin
        prog_q <= 1'b0;
        pop_pulse <= 1'b0;
        rng <= xs(rng);
        if (!rst_n) begin
            bstate <= B_FREE;
            bowner <= 32'd0;
            blayer <= 32'd0;
            brow0 <= 12'd0;
            brows <= 10'd0;
            st <= 2'd0;
            op_q <= 2'd0;
            tmr <= 32'd0;
            pf_q <= 744'd0;
            fault_q <= 1'b0;
            code_q <= 8'd0;
            derr_q <= 1'b0;
            derr_arm <= 1'b0;
            pcnt <= 4'd0;
        end else begin
            if (inj_done_err) derr_arm <= 1'b1;
            if (inj_fault && !fault_q) begin
                fault_q <= 1'b1;
                code_q <= inj_code;
            end
            // ---- accept
            if (wl_req_valid && wl_req_ready) begin
                bad = 1'b0;
                checks = checks + 1;
                op_q <= wl_req_op;
                st <= 2'd1;
                case (wl_req_op)
                    2'd0: begin  // LOAD_ARM
                        n_load = n_load + 1;
                        if (bstate != B_FREE) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t LOAD_ARM on a non-FREE bank (state %0d)", $time, bstate); end
                        if (wl_req_rows == 0 || wl_req_rows > 512 || wl_req_row0 + wl_req_rows > 2040) begin
                            bad = 1'b1;
                            $display("TB: ERROR [%m] t=%0t LOAD_ARM row0 %0d rows %0d outside the 2040-row weight stage / 512-row bank", $time, wl_req_row0, wl_req_rows);
                        end
                        bstate <= B_LOAD;
                        bowner <= wl_req_owner;
                        blayer <= wl_req_layer;
                        brow0 <= wl_req_row0;
                        brows <= wl_req_rows;
                        tmr <= k_base + ((wl_req_rows * k_row) >> 2) + ((k_rnd != 0) ? (rng[27:12] % (k_rnd + 1)) : 0);
                    end
                    2'd1: begin  // RELEASE
                        n_rel = n_rel + 1;
                        if (bstate != B_COMPUTE) begin bad = 1'b1; $display("TB: ERROR [%m] t=%0t RELEASE on a bank in state %0d (not COMPUTE)", $time, bstate); end
                        if (wl_req_owner !== bowner || wl_req_layer !== blayer) begin
                            bad = 1'b1;
                            $display("TB: ERROR [%m] t=%0t RELEASE with foreign tags owner %h/%h layer %h/%h", $time, wl_req_owner, bowner, wl_req_layer, blayer);
                        end
                        tmr <= 3 + ((k_rnd != 0) ? (rng[27:12] % 6) : 0);
                    end
                    2'd2: begin  // PARAM_FETCH
                        n_param = n_param + 1;
                        if (wl_req_paddr < WSTAGE_BASE + 32'h5FA00 || wl_req_paddr + 144 > WSTAGE_BASE + 32'h6E140 || (wl_req_paddr & 32'hF) != 0) begin
                            bad = 1'b1;
                            $display("TB: ERROR [%m] t=%0t PARAM_FETCH address %h outside the params_g12 area or not 16 B aligned", $time, wl_req_paddr);
                        end else begin
                            fetch_param(wl_req_paddr);
                        end
                        tmr <= 4 + ((k_rnd != 0) ? (rng[27:12] % (k_rnd + 1)) : 0);
                    end
                    default: begin
                        bad = 1'b1;
                        $display("TB: ERROR [%m] t=%0t unknown wl_req_op %0d", $time, wl_req_op);
                    end
                endcase
                if (bad) begin
                    errs = errs + 1;
                    fault_q <= 1'b1;
                    code_q <= 8'h0B;
                end
            end
            // ---- busy
            if (st == 2'd1) begin
                if (!(hang && op_q == 2'd0)) begin
                    if (tmr != 0) tmr <= tmr - 32'd1;
                    pcnt <= pcnt + 4'd1;
                    if (!silent && (pcnt[2:0] == 3'd7)) prog_q <= 1'b1;
                    if (tmr <= 1) begin
                        st <= 2'd2;
                        derr_q <= derr_arm;
                        derr_arm <= 1'b0;
                        if (op_q == 2'd0) bstate <= B_COMPUTE;
                        if (op_q == 2'd1) bstate <= B_FREE;
                    end
                end
            end
            // ---- done pop
            if (st == 2'd2 && wl_done_valid && wl_done_ready) begin
                st <= 2'd0;
                derr_q <= 1'b0;
                pop_pulse <= 1'b1;
                if (!silent) prog_q <= 1'b1;
            end
        end
    end

    initial begin : init_blk
        integer fd, i;
        reg [1023:0] hexdir;
        reg [1023:0] fn;
        errs = 0; checks = 0; n_load = 0; n_param = 0; n_rel = 0;
        rng = SEED;
        stage_beats = 0;
        for (i = 0; i < 16384; i = i + 1) stage[i] = 256'd0;
        if ($value$plusargs("HEXDIR=%s", hexdir)) begin
            $sformat(fn, "%0s/stage.hex256", hexdir);
            fd = $fopen(fn, "r");
            if (fd == 0) begin
                errs = errs + 1;
                $display("TB: ERROR [%m] cannot open %0s (weight stage image)", fn);
            end else begin
                $fclose(fd);
                $readmemh(fn, stage, 0, 14101);
                stage_beats = 14102;
            end
        end else begin
            errs = errs + 1;
            $display("TB: ERROR [%m] +HEXDIR=<dir with stage.hex256> missing");
        end
    end
endmodule
