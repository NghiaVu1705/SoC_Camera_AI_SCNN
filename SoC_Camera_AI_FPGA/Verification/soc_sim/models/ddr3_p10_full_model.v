`timescale 1ns/1ps
// P10 extended ddr3_native_model simulation stand-in (keeps ddr3_native_model.v untouched for V2).
// Models:
//   - Low 6 MiB region    (0x0000_0000..0x005F_FFFF: 3-slot 720p VFB triple buffer)
//   - P10 4.25 MiB region (0x1000_0000..0x1043_FFFF: heap, weight stage, records, out ring, LIF)
//   - Camera 8 MiB ring   (0x2000_0000..0x207F_FFFF: EITS_P10_DDR_CAMERA_BASE, 4x 720p RGB565 frames)
// so real P10 camera + VFB + HDMI + preprocess + engine jobs run concurrently on eits_soc_top_p10.
module ddr3_native_model #(
    parameter [31:0]  SEED       = 32'h1BAD_B002,
    parameter integer P_CMD      = 220,
    parameter integer P_DATA     = 220,
    parameter integer LAT_MIN    = 6,
    parameter integer LAT_MAX    = 14,
    parameter integer REF_PERIOD = 780,
    parameter integer REF_LEN    = 26,
    parameter integer MEM_BEATS  = 196608,  // 0x0000_0000..0x005F_FFFF (6 MiB)
    parameter integer P10_BEATS  = 139264,  // 0x1000_0000..0x1043_FFFF (4 MiB + 256 KiB)
    parameter integer CAM_BEATS  = 262144   // 0x2000_0000..0x207F_FFFF (8 MiB camera ring)
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output wire         cmd_ready,
    output wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire         wr_data_end,
    input  wire [31:0]  wr_data_mask,
    output wire [255:0] rd_data,
    output wire         rd_data_valid,
    output wire         rd_data_end
);
    integer mode       = 0;
    integer p_cmd      = P_CMD;
    integer p_data     = P_DATA;
    integer lat_min    = LAT_MIN;
    integer lat_max    = LAT_MAX;
    reg     ref_on     = (REF_PERIOD != 0);
    reg     stall_all  = 1'b0;
    reg     drop_reads = 1'b0;
    reg     inj_rd     = 1'b0;

    integer n_wr_cmd = 0, n_wr_dat = 0, n_wr_commit = 0, n_rd_cmd = 0, n_rd_ret = 0;
    integer n_bad_cmd = 0, n_oob = 0, n_misal = 0, n_mask_nz = 0, n_end_bad = 0, n_wc_over = 0, n_wd_over = 0;

    // Low 6 MiB (0x0000_0000..0x005F_FFFF -> mi_addr 0x000_0000..0x017_FFF8, bi 0..196607)
    reg [255:0] mem [0:MEM_BEATS-1];
    // P10 4.25 MiB window (0x1000_0000..0x1043_FFFF -> mi_addr 0x0400_0000..0x0410_FFF8, p10_bi 0..139263)
    reg [255:0] p10_mem [0:P10_BEATS-1];
    // Camera 8 MiB ring (0x2000_0000..0x207F_FFFF -> mi_addr 0x0800_0000..0x081F_FFF8, cam_bi 0..262143)
    reg [255:0] cam_mem [0:CAM_BEATS-1];
    integer mi;
    initial begin
        for (mi = 0; mi < MEM_BEATS; mi = mi + 1) mem[mi] = 256'd0;
        for (mi = 0; mi < P10_BEATS; mi = mi + 1) p10_mem[mi] = 256'd0;
        for (mi = 0; mi < CAM_BEATS; mi = mi + 1) cam_mem[mi] = 256'd0;
    end
    task flip_mem(input integer beat, input integer bitpos);
        begin mem[beat][bitpos] = ~mem[beat][bitpos]; end
    endtask

    function automatic is_low_addr(input [28:0] a);
        is_low_addr = (a < 29'h0180000) && (a[28:3] < MEM_BEATS[25:0]);
    endfunction
    function automatic is_p10_addr(input [28:0] a);
        is_p10_addr = (a >= 29'h0400_0000) && (a < 29'h0411_0000);
    endfunction
    function automatic is_cam_addr(input [28:0] a);
        is_cam_addr = (a >= 29'h0800_0000) && (a < 29'h0820_0000);
    endfunction

    localparam integer WQ = 16;
    localparam integer RQ = 64;
    reg [28:0]  wc_addr [0:WQ-1];
    reg [255:0] wd_data [0:WQ-1];
    reg [31:0]  wd_mask [0:WQ-1];
    integer wc_wp = 0, wc_rp = 0, wd_wp = 0, wd_rp = 0;

    reg [255:0] rq_data [0:RQ-1];
    integer     rq_due  [0:RQ-1];
    integer rq_wp = 0, rq_rp = 0;
    integer last_due = 0;

    reg [31:0] rnd = SEED;
    integer    cyc = 0;
    integer    plan_c = 0, plan_d = 0, pend_age = 0;
    reg        pend_c = 1'b0, pend_d = 1'b0;
    integer    ref_cnt = 0;
    integer    ref_left = 0;

    reg        cmd_rdy_q = 1'b0;
    reg        dat_rdy_q = 1'b0;
    reg        rv_q      = 1'b0;
    reg [255:0] rd_q     = 256'd0;
    assign cmd_ready     = cmd_rdy_q;
    assign wr_data_rdy   = dat_rdy_q;
    assign rd_data_valid = rv_q;
    assign rd_data_end   = rv_q;
    assign rd_data       = rd_q;

    integer bi, pbi, cbi, b, lat, off_c, off_d;
    reg       acc_cmd, acc_dat, c_ok, d_ok, stall_next;
    reg [31:0] t;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cmd_rdy_q <= 1'b0;
            dat_rdy_q <= 1'b0;
            rv_q      <= 1'b0;
            wc_wp = 0; wc_rp = 0; wd_wp = 0; wd_rp = 0;
            rq_wp = 0; rq_rp = 0; last_due = 0;
            plan_c = 0; plan_d = 0; pend_c = 1'b0; pend_d = 1'b0; pend_age = 0; ref_cnt = 0; ref_left = 0;
        end else begin
            cyc = cyc + 1;
            t = rnd ^ (rnd << 13); t = t ^ (t >> 17); t = t ^ (t << 5); rnd = t;

            acc_cmd = cmd_en && cmd_rdy_q;
            acc_dat = wr_data_en && dat_rdy_q;
            if (wr_data_en && (wr_data_end !== 1'b1)) n_end_bad = n_end_bad + 1;
            if (acc_cmd) begin
                bi  = addr[28:3];
                pbi = addr[28:3] - 32'h0080_0000;
                cbi = addr[28:3] - 32'h0100_0000;
                if (cmd == 3'b000) begin
                    n_wr_cmd = n_wr_cmd + 1;
                    if (wc_wp - wc_rp >= WQ) n_wc_over = n_wc_over + 1;
                    else begin wc_addr[wc_wp % WQ] = addr; wc_wp = wc_wp + 1; end
                end else if (cmd == 3'b001) begin
                    n_rd_cmd = n_rd_cmd + 1;
                    if (addr[2:0] != 3'b000) n_misal = n_misal + 1;
                    lat = lat_min + ((lat_max > lat_min) ? (rnd[23:8] % (lat_max - lat_min + 1)) : 0);
                    if (lat < 1) lat = 1;
                    if (rq_wp - rq_rp >= RQ) begin
                        n_bad_cmd = n_bad_cmd + 1;
                    end else begin
                        if (addr[2:0] != 3'b000) begin
                            rq_data[rq_wp % RQ] = 256'd0;
                        end else if (is_low_addr(addr)) begin
                            rq_data[rq_wp % RQ] = mem[bi];
                        end else if (is_p10_addr(addr)) begin
                            rq_data[rq_wp % RQ] = p10_mem[pbi];
                        end else if (is_cam_addr(addr)) begin
                            rq_data[rq_wp % RQ] = cam_mem[cbi];
                        end else begin
                            rq_data[rq_wp % RQ] = 256'd0;
                            n_oob = n_oob + 1;
                        end
                        rq_due[rq_wp % RQ] = (cyc + lat - 1 > last_due) ? (cyc + lat - 1) : (last_due + 1);
                        last_due = rq_due[rq_wp % RQ];
                        rq_wp = rq_wp + 1;
                    end
                end else begin
                    n_bad_cmd = n_bad_cmd + 1;
                end
            end
            if (acc_dat) begin
                n_wr_dat = n_wr_dat + 1;
                if (wr_data_mask != 32'd0) n_mask_nz = n_mask_nz + 1;
                if (wd_wp - wd_rp >= WQ) n_wd_over = n_wd_over + 1;
                else begin wd_data[wd_wp % WQ] = wr_data; wd_mask[wd_wp % WQ] = wr_data_mask; wd_wp = wd_wp + 1; end
            end
            while (wc_wp != wc_rp && wd_wp != wd_rp) begin
                if (wc_addr[wc_rp % WQ][2:0] != 3'b000) begin
                    n_misal = n_misal + 1;
                end else if (is_low_addr(wc_addr[wc_rp % WQ])) begin
                    bi = wc_addr[wc_rp % WQ][28:3];
                    for (b = 0; b < 32; b = b + 1)
                        if (!wd_mask[wd_rp % WQ][b]) mem[bi][8*b +: 8] = wd_data[wd_rp % WQ][8*b +: 8];
                end else if (is_p10_addr(wc_addr[wc_rp % WQ])) begin
                    pbi = wc_addr[wc_rp % WQ][28:3] - 32'h0080_0000;
                    for (b = 0; b < 32; b = b + 1)
                        if (!wd_mask[wd_rp % WQ][b]) p10_mem[pbi][8*b +: 8] = wd_data[wd_rp % WQ][8*b +: 8];
                end else if (is_cam_addr(wc_addr[wc_rp % WQ])) begin
                    cbi = wc_addr[wc_rp % WQ][28:3] - 32'h0100_0000;
                    for (b = 0; b < 32; b = b + 1)
                        if (!wd_mask[wd_rp % WQ][b]) cam_mem[cbi][8*b +: 8] = wd_data[wd_rp % WQ][8*b +: 8];
                end else begin
                    n_oob = n_oob + 1;
                end
                n_wr_commit = n_wr_commit + 1;
                wc_rp = wc_rp + 1; wd_rp = wd_rp + 1;
            end
            if (rq_wp != rq_rp && rq_due[rq_rp % RQ] <= cyc) begin
                if (!drop_reads) begin rv_q <= 1'b1; rd_q <= rq_data[rq_rp % RQ]; n_rd_ret = n_rd_ret + 1; end
                else rv_q <= 1'b0;
                rq_rp = rq_rp + 1;
            end else if (inj_rd) begin
                rv_q <= 1'b1; rd_q <= {8{32'hC0DE_0001}}; inj_rd = 1'b0;
            end else begin
                rv_q <= 1'b0;
            end
            if (ref_left > 0) ref_left = ref_left - 1;
            else if (ref_on && REF_PERIOD != 0) begin
                ref_cnt = ref_cnt + 1;
                if (ref_cnt >= REF_PERIOD) begin ref_cnt = 0; ref_left = REF_LEN; end
            end
            stall_next = stall_all || (ref_left > 0);
            c_ok = 1'b0; d_ok = 1'b0;
            if (mode == 0) begin
                c_ok = (rnd[7:0] < p_cmd); d_ok = (rnd[31:24] < p_data);
            end else begin
                if (acc_cmd) begin pend_c = 1'b0; end
                if (acc_dat) begin pend_d = 1'b0; end
                if (pend_c || pend_d) begin
                    pend_age = pend_age + 1;
                    if (pend_age > 64 && !stall_all) begin pend_c = 1'b0; pend_d = 1'b0; plan_c = 0; plan_d = 0; end
                end else pend_age = 0;
                if (!pend_c && !pend_d && !stall_next) begin
                    if ((cmd_en && !acc_cmd) && cmd == 3'b000 && (wr_data_en && !acc_dat)) begin
                        case (mode)
                            1: begin off_c = 1; off_d = 1; end
                            2: begin off_c = 2; off_d = 1; end
                            3: begin off_c = 1; off_d = 2; end
                            default: begin off_c = 1; off_d = 4; end
                        endcase
                        plan_c = off_c; plan_d = off_d; pend_c = 1'b1; pend_d = 1'b1; pend_age = 0;
                    end else if ((cmd_en && !acc_cmd) && cmd != 3'b000) begin
                        plan_c = 1; plan_d = 0; pend_c = 1'b1; pend_age = 0;
                    end
                end
                if (!stall_all) begin
                    if (plan_c > 0) begin plan_c = plan_c - 1; if (plan_c == 0) c_ok = 1'b1; end
                    if (plan_d > 0) begin plan_d = plan_d - 1; if (plan_d == 0) d_ok = 1'b1; end
                end
            end
            cmd_rdy_q <= c_ok && ((mode == 0) ? !stall_next : !stall_all) && (wc_wp - wc_rp < WQ - 4) && (rq_wp - rq_rp < RQ - 4);
            dat_rdy_q <= d_ok && ((mode == 0) ? !stall_next : !stall_all) && (wd_wp - wd_rp < WQ - 4);
        end
    end
endmodule
