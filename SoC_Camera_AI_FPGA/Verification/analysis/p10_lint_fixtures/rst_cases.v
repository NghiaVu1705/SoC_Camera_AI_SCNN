// rst_cases.v - fixtures of rst_fanout_lint.py (read by p10_lint_selftest.py; not part of any RTL list).
// Syntax of the p10lint-case / p10lint-mutate lines: see cdc_cases.v.  The JSON after config= is a rst_fanout_lint config
// (clocks as [glob, domain] pairs, limits per domain, replicas, sink_rules, roots, budgets).  Rule ids of the FAIL
// lines: RST-1 limit exceeded, RST-2 replica group (count / recipe / syn_keep / root), RST-3 sink rule (R-RST-3).
//
// ---------------------------------------------------------------------------------------------------------------
// base 1: one registered replica (async clear from the root, D = 1, syn_keep) driving LOADS control flip-flops
module rst_rep_load #(
    parameter integer LOADS = 300
) (
    input  wire             clk,
    input  wire             arst_n,
    input  wire [LOADS-1:0] d,
    output reg  [LOADS-1:0] q
);
    (* syn_keep = 1, syn_preserve = 1 *) reg rep_q;
    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) rep_q <= 1'b0;
        else         rep_q <= 1'b1;
    end
    always @(posedge clk) begin
        if (!rep_q) q <= {LOADS{1'b0}};
        else        q <= d;
    end
endmodule

// p10lint-case: id=rst_clean_replica_300 tool=rst top=rst_rep_load expect=PASS config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}],"sink_rules":[{"name":"R-RST-3","net":"arst_n","allowed":["*rep_q*"]}]}
//
// p10lint-case: id=rst_mut_replica_301_loads tool=rst top=rst_rep_load expect=FAIL rules=RST-1 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
// p10lint-mutate: parameter integer LOADS = 300 ==> parameter integer LOADS = 301
//
// p10lint-case: id=rst_mut_replica_not_async tool=rst top=rst_rep_load expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
// p10lint-mutate: always @(posedge clk or negedge arst_n) begin ==> always @(posedge clk) begin
//
// p10lint-case: id=rst_mut_replica_d_not_one tool=rst top=rst_rep_load expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
// p10lint-mutate: else         rep_q <= 1'b1; ==> else         rep_q <= d[0];
//
// p10lint-case: id=rst_mut_replica_no_syn_keep tool=rst top=rst_rep_load expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
// p10lint-mutate: (* syn_keep = 1, syn_preserve = 1 *) reg rep_q; ==> (* syn_preserve = 1 *) reg rep_q;
//
// p10lint-case: id=rst_mut_replica_wrong_root tool=rst top=rst_rep_load expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replica","match":"*rep_q","domain":"dma","min_count":1,"max_loads":300,"recipe":"async_clear_d1","root":"root_n","keep":true,"required":true}]}
//
// p10lint-case: id=rst_mut_extra_load_on_root tool=rst top=rst_rep_load expect=FAIL rules=RST-3 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"sink_rules":[{"name":"R-RST-3","net":"arst_n","allowed":["*rep_q*"]}]}
// p10lint-mutate: endmodule ==> (* keep *) reg extra_q; always @(posedge clk or negedge arst_n) begin if (!arst_n) extra_q <= 1'b0; else extra_q <= d[0]; end endmodule
//
// ---------------------------------------------------------------------------------------------------------------
// base 2: a group of N identical replicas (the shape of eits_p10_rst_rep) each with a few loads
module rst_rep_group #(
    parameter integer N = 6
) (
    input  wire         clk,
    input  wire         arst_n,
    input  wire [N-1:0] d,
    output wire [N-1:0] q
);
    genvar k;
    generate
        for (k = 0; k < N; k = k + 1) begin : g_rep
            (* syn_keep = 1, syn_preserve = 1 *) reg rep_q;
            always @(posedge clk or negedge arst_n) begin
                if (!arst_n) rep_q <= 1'b0;
                else         rep_q <= 1'b1;
            end
            reg qq;
            always @(posedge clk) begin
                if (!rep_q) qq <= 1'b0;
                else        qq <= d[k];
            end
            assign q[k] = qq;
        end
    endgenerate
endmodule

// p10lint-case: id=rst_clean_replica_list_6 tool=rst top=rst_rep_group expect=PASS config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replicas","match":"*rep_q","domain":"dma","min_count":6,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
//
// p10lint-case: id=rst_mut_replica_list_5 tool=rst top=rst_rep_group expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replicas","match":"*rep_q","domain":"dma","min_count":6,"max_loads":300,"recipe":"async_clear_d1","root":"arst_n","keep":true,"required":true}]}
// p10lint-mutate: parameter integer N = 6 ==> parameter integer N = 5
//
// p10lint-case: id=rst_mut_replica_list_missing tool=rst top=rst_rep_group expect=FAIL rules=RST-2 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"replicas":[{"name":"dma replicas","match":"*no_such_replica*","domain":"dma","min_count":6,"max_loads":300,"required":true}]}
//
// ---------------------------------------------------------------------------------------------------------------
// base 3: a reset formed by logic (the soft-reset idiom): one derived reset net carries all the flop loads
module rst_derived #(
    parameter integer LOADS = 200
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             flush,
    input  wire [LOADS-1:0] d,
    output reg  [LOADS-1:0] q
);
    always @(posedge clk) begin
        if (!rst_n || flush) q <= {LOADS{1'b0}};
        else                 q <= d;
    end
endmodule

// p10lint-case: id=rst_clean_derived_200 tool=rst top=rst_derived expect=PASS config={"clocks":[["clk","dma"]],"limits":{"dma":300}}
//
// p10lint-case: id=rst_mut_derived_net_400 tool=rst top=rst_derived expect=FAIL rules=RST-1 config={"clocks":[["clk","dma"]],"limits":{"dma":300}}
// p10lint-mutate: parameter integer LOADS = 200 ==> parameter integer LOADS = 400
//
// p10lint-case: id=rst_mut_neural_limit_3001 tool=rst top=rst_derived expect=FAIL rules=RST-1 config={"clocks":[["clk","neural"]],"limits":{"neural":3000}}
// p10lint-mutate: parameter integer LOADS = 200 ==> parameter integer LOADS = 3001
//
// p10lint-case: id=rst_clean_neural_limit_3000 tool=rst top=rst_derived expect=PASS config={"clocks":[["clk","neural"]],"limits":{"neural":3000}}
// p10lint-mutate: parameter integer LOADS = 200 ==> parameter integer LOADS = 3000
//
// ---------------------------------------------------------------------------------------------------------------
// base 4: a top-level reset input with a budget (the parent must provide that many replicas)
module rst_port_budget #(
    parameter integer LOADS = 600
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire [LOADS-1:0] d,
    output reg  [LOADS-1:0] q
);
    always @(posedge clk) begin
        if (!rst_n) q <= {LOADS{1'b0}};
        else        q <= d;
    end
endmodule

// p10lint-case: id=rst_clean_port_within_budget tool=rst top=rst_port_budget expect=PASS config={"clocks":[["clk","dma"]],"limits":{"dma":300},"budgets":{"rst_n":900}}
//
// p10lint-case: id=rst_mut_port_over_budget tool=rst top=rst_port_budget expect=FAIL rules=RST-1 config={"clocks":[["clk","dma"]],"limits":{"dma":300},"budgets":{"rst_n":900}}
// p10lint-mutate: parameter integer LOADS = 600 ==> parameter integer LOADS = 901
