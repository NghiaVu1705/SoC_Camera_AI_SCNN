`timescale 1ns/1ps

// Exact-part Gowin DDR3 integration shell.
//
// This module is intentionally only structural.  It binds the portable
// project-owned reset controller to the public Gowin_PLL and
// EITS_DDR3_HYNIX_400M boundaries and passes the native DDR UI through
// without recoding.  Transaction semantics remain owned by
// eits_ddr_native_adapter; arbitration remains outside this shell.
//
// Production activation still requires the vendor-evidence, exact hierarchy,
// timing, mask-polarity, ready-overlap, P&R and board gates frozen in
// EITS_DDR_RESET_SHELL_PUBLIC_CONTRACT_DRAFT.md and
// EITS_DDR_RESET_ADAPTER_PORTABLE_FREEZE_MANIFEST.md.
module eits_ddr3_exact_shell (
    input  wire         ref_clk_50m,
    input  wire         system_resetn,

    input  wire         restart_req_valid_ref,
    output wire         restart_req_ready_ref,
    input  wire         diag_w1c_ref,
    input  wire         diag_w1c_ddr,

    input  wire         adapter_fault,
    input  wire [7:0]   adapter_fault_code,
    input  wire         fabric_watchdog_fault,
    input  wire [7:0]   fabric_watchdog_code,

    output wire         camera_clk_24m,
    output wire         snn_clk_40m,
    output wire         memory_clk,
    output wire         ddr_clk,

    output wire         pll_reset,
    output wire         pll_enclk2,
    output wire         generated_core_resetn,

    output wire         ddr_resetn,
    output wire         fresh_calib_valid_ddr,
    output wire         ddr_fabric_epoch_resetn_src,
    output wire         main_pll_epoch_resetn_src,
    output wire         cnn_common_resetn_src,
    output wire         cnn_resetn,
    output wire         shell_ready,
    output wire [3:0]   shell_state,

    output wire         raw_pll_lock,
    output wire         qualified_pll_lock,
    output wire         generated_pll_stop,
    output wire         generated_ddr_rst,
    output wire         generated_calib_complete,
    output wire         vendor_fault_armed,

    output wire         adapter_diag_sticky_ddr,
    output wire [7:0]   adapter_diag_code_ddr,
    output wire         shell_diag_sticky_ref,
    output wire [3:0]   shell_diag_cause_ref,
    output wire [7:0]   shell_diag_detail_ref,

    output wire         mi_cmd_ready,
    input  wire [2:0]   mi_cmd,
    input  wire         mi_cmd_en,
    input  wire [28:0]  mi_addr,

    output wire         mi_wr_data_rdy,
    input  wire [255:0] mi_wr_data,
    input  wire         mi_wr_data_en,
    input  wire         mi_wr_data_end,
    input  wire [31:0]  mi_wr_data_mask,

    output wire [255:0] mi_rd_data,
    output wire         mi_rd_data_valid,
    output wire         mi_rd_data_end,

    input  wire         mi_burst,
    input  wire         mi_sr_req,
    output wire         mi_sr_ack,
    input  wire         mi_ref_req,
    output wire         mi_ref_ack,

    output wire [15:0]  ddr_addr,
    output wire [2:0]   ddr_ba,
    output wire         ddr_cs_n,
    output wire         ddr_ras_n,
    output wire         ddr_cas_n,
    output wire         ddr_we_n,
    output wire         ddr_ck_p,
    output wire         ddr_ck_n,
    output wire         ddr_cke,
    output wire         ddr_odt,
    output wire         ddr_reset_n,
    output wire [3:0]   ddr_dm,
    inout  wire [31:0]  ddr_dq,
    inout  wire [3:0]   ddr_dqs_p,
    inout  wire [3:0]   ddr_dqs_n
);

    // The generated DDR profile exposes only A[14:0].  The retail product
    // board has a physical A15 pin, owned by the project and tied low.
    assign ddr_addr[15] = 1'b0;

    // Exact high-level PLL boundary.  enclk2 is the non-inverted active-low
    // stop output of the generated DDR core, as required for GW5AST-138K.
    // The direct reset connection preserves project active-high intent but
    // remains a provisional activation mapping until one official PLL_INIT
    // helper and the complete generated high-level path are qualified.
    Gowin_PLL u_main_pll (
        .clkin   (ref_clk_50m),
        .init_clk(ref_clk_50m),
        .enclk0  (1'b1),
        .enclk1  (1'b1),
        .enclk2  (pll_enclk2),
        .clkout0 (camera_clk_24m),
        .clkout1 (snn_clk_40m),
        .clkout2 (memory_clk),
        .lock    (raw_pll_lock),
        .reset   (pll_reset)
    );

    // Portable controller owns all project reset/epoch sequencing.  Raw PLL
    // lock still reaches the generated DDR core directly below; only the
    // separately qualified copy controls project readiness.
    eits_ddr_reset_ctrl u_reset_ctrl (
        .ref_clk_50m                    (ref_clk_50m),
        .system_resetn                  (system_resetn),
        .ddr_clk                        (ddr_clk),
        .raw_pll_lock_async             (raw_pll_lock),
        .generated_pll_stop             (generated_pll_stop),
        .generated_ddr_rst              (generated_ddr_rst),
        .generated_calib_complete       (generated_calib_complete),
        .restart_req_valid_ref          (restart_req_valid_ref),
        .restart_req_ready_ref          (restart_req_ready_ref),
        .diag_w1c_ref                   (diag_w1c_ref),
        .diag_w1c_ddr                   (diag_w1c_ddr),
        .adapter_fault                  (adapter_fault),
        .adapter_fault_code             (adapter_fault_code),
        .fabric_watchdog_fault          (fabric_watchdog_fault),
        .fabric_watchdog_code           (fabric_watchdog_code),
        .pll_reset                      (pll_reset),
        .pll_enclk2                     (pll_enclk2),
        .generated_core_resetn          (generated_core_resetn),
        .ddr_resetn                     (ddr_resetn),
        .fresh_calib_valid_ddr          (fresh_calib_valid_ddr),
        .ddr_fabric_epoch_resetn_src    (ddr_fabric_epoch_resetn_src),
        .main_pll_epoch_resetn_src      (main_pll_epoch_resetn_src),
        .cnn_common_resetn_src          (cnn_common_resetn_src),
        .cnn_resetn                     (cnn_resetn),
        .shell_ready                    (shell_ready),
        .qualified_pll_lock             (qualified_pll_lock),
        .vendor_fault_armed             (vendor_fault_armed),
        .shell_state                    (shell_state),
        .adapter_diag_sticky_ddr        (adapter_diag_sticky_ddr),
        .adapter_diag_code_ddr          (adapter_diag_code_ddr),
        .shell_diag_sticky_ref          (shell_diag_sticky_ref),
        .shell_diag_cause_ref           (shell_diag_cause_ref),
        .shell_diag_detail_ref          (shell_diag_detail_ref)
    );

    // Exact generated DDR3 boundary.  Native command, data, mask, refresh and
    // response signals are literal pass-through connections: no width,
    // polarity, address or handshake transformation is permitted here.
    EITS_DDR3_HYNIX_400M u_ddr3_exact (
        .clk                   (ref_clk_50m),
        .pll_stop              (generated_pll_stop),
        .memory_clk            (memory_clk),
        .pll_lock              (raw_pll_lock),
        .rst_n                 (generated_core_resetn),
        .clk_out               (ddr_clk),
        .ddr_rst               (generated_ddr_rst),
        .init_calib_complete   (generated_calib_complete),
        .cmd_ready             (mi_cmd_ready),
        .cmd                   (mi_cmd),
        .cmd_en                (mi_cmd_en),
        .addr                  (mi_addr),
        .wr_data_rdy           (mi_wr_data_rdy),
        .wr_data               (mi_wr_data),
        .wr_data_en            (mi_wr_data_en),
        .wr_data_end           (mi_wr_data_end),
        .wr_data_mask          (mi_wr_data_mask),
        .rd_data               (mi_rd_data),
        .rd_data_valid         (mi_rd_data_valid),
        .rd_data_end           (mi_rd_data_end),
        .sr_req                (mi_sr_req),
        .ref_req               (mi_ref_req),
        .sr_ack                (mi_sr_ack),
        .ref_ack               (mi_ref_ack),
        .burst                 (mi_burst),
        .O_ddr_addr            (ddr_addr[14:0]),
        .O_ddr_ba              (ddr_ba),
        .O_ddr_cs_n            (ddr_cs_n),
        .O_ddr_ras_n           (ddr_ras_n),
        .O_ddr_cas_n           (ddr_cas_n),
        .O_ddr_we_n            (ddr_we_n),
        .O_ddr_clk             (ddr_ck_p),
        .O_ddr_clk_n           (ddr_ck_n),
        .O_ddr_cke             (ddr_cke),
        .O_ddr_odt             (ddr_odt),
        .O_ddr_reset_n         (ddr_reset_n),
        .O_ddr_dqm             (ddr_dm),
        .IO_ddr_dq             (ddr_dq),
        .IO_ddr_dqs            (ddr_dqs_p),
        .IO_ddr_dqs_n          (ddr_dqs_n)
    );

endmodule
