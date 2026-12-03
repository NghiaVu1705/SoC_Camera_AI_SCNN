// cdc_cases.v - fixtures of cdc_lint_p10.py (read by p10_lint_selftest.py; not part of any RTL list).
//
// Each design below is a CLEAN base (a case without p10lint-mutate lines must PASS).  A mutant is the same text
// with ONE seeded defect: the p10lint-mutate lines after a p10lint-case line replace the text "old ==> new" in the
// base module (the old text must occur exactly once, else the selftest reports an ERROR, never a pass).
// Case keys: id tool top expect=PASS|FAIL rules=<rule ids that must appear in FAIL rows> clocks=net:DOM,..
//            ports=glob:DOM,.. registered=glob,.. include=<files, @src/ = package src> config=<JSON, rest of line>
//
// ---------------------------------------------------------------------------------------------------------------
// base 1: dual-clock Gray FIFO (the structure of eits_p10_xfifo_a): Gray pointers are flop outputs, synchronisers carry
// the full attribute set, the store is crossed under the pointer handshake.
module cdc_gray_fifo #(
    parameter integer W  = 8,
    parameter integer AW = 2
) (
    input  wire         wclk,
    input  wire         wrst_n,
    input  wire         wr_valid,
    output wire         wr_ready,
    input  wire [W-1:0] wr_data,
    input  wire         rclk,
    input  wire         rrst_n,
    output wire         rd_valid,
    input  wire         rd_ready,
    output wire [W-1:0] rd_data
);
    (* syn_ramstyle = "registers" *) reg [W-1:0] mem [0:(1<<AW)-1];
    reg [AW:0] wptr_b, wptr_g, rptr_b, rptr_g;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] rptr_gs1, rptr_gs2;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_gs1, wptr_gs2;

    function [AW:0] b2g(input [AW:0] b);
        b2g = b ^ (b >> 1);
    endfunction

    wire [AW:0] wnext = wptr_b + 1'b1;
    wire [AW:0] rnext = rptr_b + 1'b1;
    wire full  = (wptr_g == {~rptr_gs2[AW:AW-1], rptr_gs2[AW-2:0]});
    wire empty = (rptr_g == wptr_gs2);
    assign wr_ready = !full;
    assign rd_valid = !empty;
    wire do_wr = wr_valid && wr_ready;
    wire do_rd = rd_valid && rd_ready;

    always @(posedge wclk) begin
        if (!wrst_n) begin
            wptr_b <= {(AW+1){1'b0}};
            wptr_g <= {(AW+1){1'b0}};
        end else if (do_wr) begin
            mem[wptr_b[AW-1:0]] <= wr_data;
            wptr_b <= wnext;
            wptr_g <= b2g(wnext);
        end
    end
    always @(posedge wclk) begin // wr_rptr_sync
        rptr_gs1 <= rptr_g;
        rptr_gs2 <= rptr_gs1;
    end
    always @(posedge rclk) begin
        if (!rrst_n) begin
            rptr_b <= {(AW+1){1'b0}};
            rptr_g <= {(AW+1){1'b0}};
        end else if (do_rd) begin
            rptr_b <= rnext;
            rptr_g <= b2g(rnext);
        end
    end
    always @(posedge rclk) begin // rd_wptr_sync
        wptr_gs1 <= wptr_g;
        wptr_gs2 <= wptr_gs1;
    end
    assign rd_data = mem[rptr_b[AW-1:0]];
endmodule

// p10lint-case: id=cdc_clean_gray_fifo tool=cdc top=cdc_gray_fifo expect=PASS clocks=wclk:W,rclk:R ports=w*:W,r*:R
//
// p10lint-case: id=cdc_mut_no_sync_attr tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-2 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_gs1, wptr_gs2; ==> reg [AW:0] wptr_gs1, wptr_gs2;
//
// p10lint-case: id=cdc_mut_lowercase_async_reg tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-2 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] rptr_gs1, rptr_gs2; ==> (* async_reg = "true" *) reg [AW:0] rptr_gs1, rptr_gs2;
//
// p10lint-case: id=cdc_mut_missing_syn_keep tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-2 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [AW:0] wptr_gs1, wptr_gs2; ==> (* ASYNC_REG = "TRUE", syn_preserve = 1 *) reg [AW:0] wptr_gs1, wptr_gs2;
//
// p10lint-case: id=cdc_mut_comb_gray_sampled tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-1,CDC-4 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: wptr_gs1 <= wptr_g; ==> wptr_gs1 <= (wptr_b ^ (wptr_b >> 1));
//
// p10lint-case: id=cdc_mut_comb_gray_wire tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-1 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: wptr_gs1 <= wptr_g; ==> wptr_gs1 <= wgc;
// p10lint-mutate: wire do_wr = wr_valid && wr_ready; ==> wire do_wr = wr_valid && wr_ready; wire [AW:0] wgc = wptr_b ^ (wptr_b >> 1);
//
// p10lint-case: id=cdc_mut_binary_pointer tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-4 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: wptr_g <= b2g(wnext); ==> wptr_g <= wnext;
//
// p10lint-case: id=cdc_mut_direct_use tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-5 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: wire empty = (rptr_g == wptr_gs2); ==> wire empty = (rptr_g == wptr_g);
//
// p10lint-case: id=cdc_mut_single_flop tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-3 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: wire empty = (rptr_g == wptr_gs2); ==> wire empty = (rptr_g == wptr_gs1);
//
// p10lint-case: id=cdc_mut_two_domain_register tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-8 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: endmodule ==> always @(posedge rclk) wptr_b <= {(AW+1){1'b0}}; endmodule
//
// p10lint-case: id=cdc_mut_array_one_handshake tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-7 clocks=wclk:W,rclk:R ports=w*:W,r*:R
// p10lint-mutate: rptr_gs1 <= rptr_g; ==> rptr_gs1 <= {(AW+1){1'b0}};
// p10lint-mutate: rptr_gs2 <= rptr_gs1; ==> rptr_gs2 <= {(AW+1){1'b0}};
//
// p10lint-case: id=cdc_mut_unresolved_clock tool=cdc top=cdc_gray_fifo expect=FAIL rules=CDC-8 nocompile=1 clocks=wclk:W ports=w*:W,r*:R
// p10lint-mutate: always @(posedge rclk) begin // rd_wptr_sync ==> always @(posedge rclk_typo) begin // rd_wptr_sync
//
// p10lint-case: id=cdc_waived_direct_use tool=cdc top=cdc_gray_fifo expect=PASS clocks=wclk:W,rclk:R ports=w*:W,r*:R config={"waivers":[{"match":"wptr_g","rule":"CDC-5","reason":"fixture: reviewed"}]}
// p10lint-mutate: wire empty = (rptr_g == wptr_gs2); ==> wire empty = (rptr_g == wptr_g);
//
// p10lint-case: id=cdc_baseline_module_not_judged tool=cdc top=cdc_gray_fifo expect=PASS clocks=wclk:W,rclk:R ports=w*:W,r*:R config={"judge":["eits_p10_*"]}
// p10lint-mutate: wire empty = (rptr_g == wptr_gs2); ==> wire empty = (rptr_g == wptr_g);
//
// ---------------------------------------------------------------------------------------------------------------
// base 2: single-bit levels through the project primitives (flop source, primitive synchronisers, reset synchroniser)
module cdc_levels (
    input  wire aclk,
    input  wire arst_n,
    input  wire go,
    input  wire bclk,
    output wire go_b,
    output wire rst_b_n,
    output reg  seen_b
);
    reg go_q;
    always @(posedge aclk or negedge arst_n) begin
        if (!arst_n) go_q <= 1'b0;
        else         go_q <= go;
    end
    eits_vid_sync1 u_s (.clk(bclk), .d(go_q), .q(go_b));
    snn_reset_sync #(.STAGES(3)) u_r (.clk(bclk), .arst_n(arst_n), .srst_n(rst_b_n));
    always @(posedge bclk or negedge rst_b_n) begin
        if (!rst_b_n) seen_b <= 1'b0;
        else if (go_b) seen_b <= 1'b1;
    end
endmodule

// p10lint-case: id=cdc_clean_levels tool=cdc top=cdc_levels expect=PASS clocks=aclk:A,bclk:B ports=a*:A,go:A include=@src/rtl_soc/vid/eits_vid_sync1.v,@src/rtl_soc/vid/snn_reset_sync.v
//
// p10lint-case: id=cdc_mut_prim_logic_in_front tool=cdc top=cdc_levels expect=FAIL rules=CDC-1 clocks=aclk:A,bclk:B ports=a*:A,go:A include=@src/rtl_soc/vid/eits_vid_sync1.v,@src/rtl_soc/vid/snn_reset_sync.v
// p10lint-mutate: .d(go_q), ==> .d(go_q & go),
//
// p10lint-case: id=cdc_mut_prim_port_source tool=cdc top=cdc_levels expect=FAIL rules=CDC-1 clocks=aclk:A,bclk:B ports=a*:A,go:A include=@src/rtl_soc/vid/eits_vid_sync1.v,@src/rtl_soc/vid/snn_reset_sync.v
// p10lint-mutate: .d(go_q), ==> .d(go),
//
// p10lint-case: id=cdc_mut_reset_from_other_domain tool=cdc top=cdc_levels expect=FAIL rules=CDC-6 clocks=aclk:A,bclk:B ports=a*:A,go:A include=@src/rtl_soc/vid/eits_vid_sync1.v,@src/rtl_soc/vid/snn_reset_sync.v
// p10lint-mutate: always @(posedge bclk or negedge rst_b_n) begin ==> always @(posedge bclk or negedge arst_n) begin
// p10lint-mutate: if (!rst_b_n) seen_b <= 1'b0; ==> if (!arst_n) seen_b <= 1'b0;
//
// p10lint-case: id=cdc_mut_prim_replaced_by_wire tool=cdc top=cdc_levels expect=FAIL rules=CDC-5 clocks=aclk:A,bclk:B ports=a*:A,go:A include=@src/rtl_soc/vid/eits_vid_sync1.v,@src/rtl_soc/vid/snn_reset_sync.v
// p10lint-mutate: eits_vid_sync1 u_s (.clk(bclk), .d(go_q), .q(go_b)); ==> assign go_b = go_q;
//
// ---------------------------------------------------------------------------------------------------------------
// base 3: a held bundle with a qualifier level (four-phase handshake of the CPU bridge, contract S3.6)
module cdc_bundle (
    input  wire       aclk,
    input  wire       arst_n,
    input  wire       start,
    input  wire [7:0] din,
    input  wire       bclk,
    output reg  [7:0] dout,
    output reg        done_b
);
    reg       req_lvl;
    reg [7:0] hold;
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg req_s1, req_s2;
    always @(posedge aclk) begin
        if (!arst_n) req_lvl <= 1'b0;
        else if (start) begin
            hold    <= din;
            req_lvl <= 1'b1;
        end
    end
    always @(posedge bclk) begin
        req_s1 <= req_lvl;
        req_s2 <= req_s1;
    end
    always @(posedge bclk) begin
        done_b <= req_s2;
        if (req_s2) dout <= hold;
    end
endmodule

// p10lint-case: id=cdc_clean_bundle tool=cdc top=cdc_bundle expect=PASS clocks=aclk:A,bclk:B ports=a*:A,start:A,din:A config={"bundles":[{"module":"cdc_bundle","signals":["hold"],"qualifier":"req_s2","note":"held while req_lvl"}]}
//
// p10lint-case: id=cdc_mut_bundle_unqualified tool=cdc top=cdc_bundle expect=FAIL rules=CDC-4 clocks=aclk:A,bclk:B ports=a*:A,start:A,din:A config={"bundles":[{"module":"cdc_bundle","signals":["hold"],"qualifier":"req_s2","note":"held while req_lvl"}]}
// p10lint-mutate: if (req_s2) dout <= hold; ==> dout <= hold;
//
// p10lint-case: id=cdc_mut_bundle_undeclared tool=cdc top=cdc_bundle expect=FAIL rules=CDC-4 clocks=aclk:A,bclk:B ports=a*:A,start:A,din:A
//
// ---------------------------------------------------------------------------------------------------------------
// base 4: inline shift-register synchroniser
module cdc_shift (
    input  wire aclk,
    input  wire a_q,
    input  wire bclk,
    output wire q_b
);
    (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [2:0] sh;
    always @(posedge bclk) sh <= {sh[1:0], a_q};
    assign q_b = sh[2];
endmodule

// p10lint-case: id=cdc_clean_shiftreg tool=cdc top=cdc_shift expect=PASS clocks=aclk:A,bclk:B ports=a_q:A registered=a_q
//
// p10lint-case: id=cdc_mut_shiftreg_no_attr tool=cdc top=cdc_shift expect=FAIL rules=CDC-2 clocks=aclk:A,bclk:B ports=a_q:A registered=a_q
// p10lint-mutate: (* ASYNC_REG = "TRUE", syn_preserve = 1, syn_keep = 1 *) reg [2:0] sh; ==> reg [2:0] sh;
//
// p10lint-case: id=cdc_mut_shiftreg_source_not_flop tool=cdc top=cdc_shift expect=FAIL rules=CDC-1 clocks=aclk:A,bclk:B ports=a_q:A
//
// ---------------------------------------------------------------------------------------------------------------
// base 5: snapshot of a counter through the project primitive
module cdc_snap (
    input  wire        aclk,
    input  wire        bclk,
    output wire [15:0] cnt_b,
    output wire        vld_b
);
    reg [15:0] cnt;
    always @(posedge aclk) cnt <= cnt + 16'd1;
    eits_vid_snap #(.WIDTH(16)) u_snap (.src_clk(aclk), .src_data(cnt), .dst_clk(bclk), .dst_data(cnt_b), .dst_valid(vld_b));
endmodule

// p10lint-case: id=cdc_clean_snapshot tool=cdc top=cdc_snap expect=PASS clocks=aclk:A,bclk:B include=@src/rtl_soc/vid/eits_vid_snap.v
//
// p10lint-case: id=cdc_mut_snapshot_wrong_domain tool=cdc top=cdc_snap expect=FAIL rules=CDC-4 clocks=aclk:A,bclk:B include=@src/rtl_soc/vid/eits_vid_snap.v
// p10lint-mutate: always @(posedge aclk) cnt <= cnt + 16'd1; ==> always @(posedge bclk) cnt <= cnt + 16'd1;
//
// ---------------------------------------------------------------------------------------------------------------
// base 6: the project level synchroniser (eits_p10_cdc_sync) with several independent levels
module cdc_multi_levels (
    input  wire       aclk,
    input  wire       bclk,
    output wire [3:0] lv_b
);
    reg [3:0] lv_q;
    always @(posedge aclk) lv_q <= lv_q + 4'd1;
    eits_p10_cdc_sync #(.W(4)) u_lv (.clk(bclk), .d(lv_q), .q(lv_b));
endmodule

// p10lint-case: id=cdc_clean_declared_levels tool=cdc top=cdc_multi_levels expect=PASS clocks=aclk:A,bclk:B include=@src/rtl_p10/eits_p10_cdc_sync.v config={"levels":["u_lv"]}
//
// p10lint-case: id=cdc_mut_bus_through_level_sync tool=cdc top=cdc_multi_levels expect=FAIL rules=CDC-4 clocks=aclk:A,bclk:B include=@src/rtl_p10/eits_p10_cdc_sync.v
//
// ---------------------------------------------------------------------------------------------------------------
// base 7: a reset formed from a flop of another domain and a local reset, into the project reset synchroniser
module cdc_reset_tree (
    input  wire aclk,
    input  wire a_rst_n,
    input  wire b_rst_n_in,
    input  wire bclk,
    output wire srst_b_n
);
    reg ra_q;
    always @(posedge aclk or negedge a_rst_n) begin
        if (!a_rst_n) ra_q <= 1'b0;
        else          ra_q <= 1'b1;
    end
    wire both_n = ra_q & b_rst_n_in;
    snn_reset_sync #(.STAGES(2)) u_r (.clk(bclk), .arst_n(both_n), .srst_n(srst_b_n));
endmodule

// p10lint-case: id=cdc_clean_reset_and_tree tool=cdc top=cdc_reset_tree expect=PASS clocks=aclk:A,bclk:B ports=a_*:A,b_*:B include=@src/rtl_soc/vid/snn_reset_sync.v
//
// p10lint-case: id=cdc_mut_reset_tree_xor tool=cdc top=cdc_reset_tree expect=FAIL rules=CDC-1 clocks=aclk:A,bclk:B ports=a_*:A,b_*:B include=@src/rtl_soc/vid/snn_reset_sync.v
// p10lint-mutate: wire both_n = ra_q & b_rst_n_in; ==> wire both_n = ra_q ^ b_rst_n_in;
