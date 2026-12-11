`timescale 1ns/1ps

// Portable project-owned DDR reset and epoch controller.
//
// This module implements the frozen portable semantics in
// EITS_DDR_RESET_ADAPTER_PORTABLE_FREEZE_MANIFEST.md.  It deliberately has no
// dependency on generated or protected Gowin HDL.
module eits_ddr_reset_ctrl (
    input  wire       ref_clk_50m,
    input  wire       system_resetn,
    input  wire       ddr_clk,

    input  wire       raw_pll_lock_async,
    input  wire       generated_pll_stop,
    input  wire       generated_ddr_rst,
    input  wire       generated_calib_complete,

    input  wire       restart_req_valid_ref,
    output wire       restart_req_ready_ref,
    input  wire       diag_w1c_ref,
    input  wire       diag_w1c_ddr,

    input  wire       adapter_fault,
    input  wire [7:0] adapter_fault_code,
    input  wire       fabric_watchdog_fault,
    input  wire [7:0] fabric_watchdog_code,

    output wire       pll_reset,
    output wire       pll_enclk2,
    output wire       generated_core_resetn,

    output wire       ddr_resetn,
    output wire       fresh_calib_valid_ddr,
    output wire       ddr_fabric_epoch_resetn_src,
    output wire       main_pll_epoch_resetn_src,
    output wire       cnn_common_resetn_src,
    output wire       cnn_resetn,
    output wire       shell_ready,
    output wire       qualified_pll_lock,
    output wire       vendor_fault_armed,
    output wire [3:0] shell_state,

    output wire       adapter_diag_sticky_ddr,
    output wire [7:0] adapter_diag_code_ddr,
    output wire       shell_diag_sticky_ref,
    output wire [3:0] shell_diag_cause_ref,
    output wire [7:0] shell_diag_detail_ref
);

    localparam [3:0] STATE_SYSTEM_HOLD       = 4'h0;
    localparam [3:0] STATE_PLL_RESET_HOLD    = 4'h1;
    localparam [3:0] STATE_PLL_LOCK_WAIT     = 4'h2;
    localparam [3:0] STATE_CORE_RESET_HOLD   = 4'h3;
    localparam [3:0] STATE_CORE_RELEASE_WAIT = 4'h4;
    localparam [3:0] STATE_CALIB_WAIT        = 4'h5;
    localparam [3:0] STATE_COMMON_RELEASE    = 4'h6;
    localparam [3:0] STATE_RUN               = 4'h7;
    localparam [3:0] STATE_CORE_RESTART_HOLD = 4'h8;
    localparam [3:0] STATE_PLL_RESTART_HOLD  = 4'h9;

    localparam [3:0] CAUSE_NONE                  = 4'h0;
    localparam [3:0] CAUSE_MANUAL_RESTART        = 4'h1;
    localparam [3:0] CAUSE_PLL_LOCK_TIMEOUT      = 4'h2;
    localparam [3:0] CAUSE_PLL_LOSS              = 4'h3;
    localparam [3:0] CAUSE_DDR_START_TIMEOUT     = 4'h4;
    localparam [3:0] CAUSE_CALIB_TIMEOUT         = 4'h5;
    localparam [3:0] CAUSE_GENERATED_DDR_RST     = 4'h6;
    localparam [3:0] CAUSE_CALIB_LOSS            = 4'h7;
    localparam [3:0] CAUSE_ADAPTER_FAULT         = 4'h8;
    localparam [3:0] CAUSE_FABRIC_WATCHDOG       = 4'h9;
    localparam [3:0] CAUSE_ILLEGAL_STATE         = 4'hA;
    localparam [3:0] CAUSE_MEMORY_CLOCK_STOP     = 4'hB;
    localparam [3:0] CAUSE_DDR_HEARTBEAT_TIMEOUT = 4'hC;

    localparam [23:0] REF_RELEASE_LAST        = 24'd2;
    localparam [23:0] PLL_RESET_HOLD_LAST     = 24'd255;
    // UG306-1.0.9E Section 5.1 requires LOCK to be monitored continuously
    // for at least 2 ms because it may glitch during acquisition.  At the
    // contracted 50 MHz reference, the 100,000th consecutive synchronized
    // high sample occurs with the pre-edge counter at 99,999.
    localparam [16:0] PLL_LOCK_HIGH_LAST      = 17'd99999;
    localparam [23:0] PLL_LOCK_TIMEOUT_LAST   = 24'd2499999;
    localparam [23:0] CORE_RESET_HOLD_LAST    = 24'd255;
    localparam [23:0] DDR_START_TIMEOUT_LAST  = 24'd999999;
    localparam [23:0] CALIB_TIMEOUT_LAST      = 24'd12499999;
    localparam [23:0] FAULT_HOLD_LAST         = 24'd255;

    reg [3:0]  state_reg;
    reg [3:0]  state_next;
    reg [23:0] state_timer_reg;
    reg        reload_state_timer;
    reg        restart_class_pll_reg;

    wire state_is_legal;
    wire illegal_state;
    wire state_core_release;
    wire state_pll_reset_hold;

    assign state_is_legal = (state_reg <= STATE_PLL_RESTART_HOLD);
    assign illegal_state = !state_is_legal;
    assign state_core_release = (state_reg == STATE_CORE_RELEASE_WAIT) ||
                                (state_reg == STATE_CALIB_WAIT) ||
                                (state_reg == STATE_COMMON_RELEASE) ||
                                (state_reg == STATE_RUN);
    assign state_pll_reset_hold = (state_reg == STATE_SYSTEM_HOLD) ||
                                  (state_reg == STATE_PLL_RESET_HOLD) ||
                                  (state_reg == STATE_PLL_RESTART_HOLD) ||
                                  illegal_state;

    // ---------------------------------------------------------------------
    // Raw-lock synchronization, qualification, and level-aware loss capture
    // ---------------------------------------------------------------------

    (* async_reg = "true" *) reg raw_lock_sync1_ref;
    (* async_reg = "true" *) reg raw_lock_sync2_ref;
    reg [16:0] lock_high_count_reg;
    reg       qualified_pll_lock_reg;
    reg       pll_loss_armed_reg;
    reg       pll_arm_handoff_done_reg;

    wire pll_health_async_resetn;
    wire pll_monitor_expected;
    wire pll_loss_async_kill;
    wire prearm_raw_low_catchup;
    wire armed_sync_low_catchup;
    wire pll_loss_event_ref;
    wire lock_qualification_success;

    assign pll_health_async_resetn = system_resetn && raw_pll_lock_async;
    assign pll_monitor_expected =
        (state_reg == STATE_CORE_RESET_HOLD) ||
        (state_reg == STATE_CORE_RELEASE_WAIT) ||
        (state_reg == STATE_CALIB_WAIT) ||
        (state_reg == STATE_COMMON_RELEASE) ||
        (state_reg == STATE_RUN) ||
        (state_reg == STATE_CORE_RESTART_HOLD);
    assign prearm_raw_low_catchup =
        (state_reg == STATE_PLL_LOCK_WAIT) && raw_lock_sync2_ref &&
        (lock_high_count_reg == PLL_LOCK_HIGH_LAST) &&
        !raw_pll_lock_async;
    assign armed_sync_low_catchup = pll_loss_armed_reg &&
                                    !raw_lock_sync2_ref;
    // Once qualification has completed, raw lock asynchronously clears the
    // health/arm token.  The cleared token is the persistent event record
    // until the reference FSM takes ownership on its next edge.  This is a
    // legal single-asynchronous-clear topology; no register has both an
    // asynchronous set and an asynchronous reset.
    assign pll_loss_async_kill = pll_monitor_expected &&
                                 (!qualified_pll_lock_reg ||
                                  !pll_loss_armed_reg);
    assign pll_loss_event_ref = pll_loss_async_kill ||
                                prearm_raw_low_catchup ||
                                armed_sync_low_catchup;

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            raw_lock_sync1_ref <= 1'b0;
            raw_lock_sync2_ref <= 1'b0;
        end else begin
            raw_lock_sync1_ref <= raw_pll_lock_async;
            raw_lock_sync2_ref <= raw_lock_sync1_ref;
        end
    end

    // The consecutive-high counter intentionally is not asynchronously reset
    // by raw lock.  Retaining terminal count 99,999 until the next reference
    // edge is what makes the specified hidden pre-arm fall observable.
    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            lock_high_count_reg <= 17'd0;
        end else if (state_pll_reset_hold || pll_loss_event_ref ||
                     (state_reg != STATE_PLL_LOCK_WAIT)) begin
            lock_high_count_reg <= 17'd0;
        end else if (state_reg == STATE_PLL_LOCK_WAIT) begin
            if (!raw_lock_sync2_ref) begin
                lock_high_count_reg <= 17'd0;
            end else if (lock_high_count_reg == PLL_LOCK_HIGH_LAST) begin
                lock_high_count_reg <= 17'd0;
            end else begin
                lock_high_count_reg <= lock_high_count_reg + 17'd1;
            end
        end
    end

    always @(posedge ref_clk_50m or negedge pll_health_async_resetn) begin
        if (!pll_health_async_resetn) begin
            qualified_pll_lock_reg <= 1'b0;
            pll_loss_armed_reg     <= 1'b0;
        end else if (state_pll_reset_hold || pll_loss_event_ref) begin
            qualified_pll_lock_reg <= 1'b0;
            pll_loss_armed_reg     <= 1'b0;
        end else if (lock_qualification_success) begin
            qualified_pll_lock_reg <= 1'b1;
            pll_loss_armed_reg     <= 1'b1;
        end
    end

    always @(posedge ref_clk_50m or negedge pll_health_async_resetn) begin
        if (!pll_health_async_resetn) begin
            pll_arm_handoff_done_reg <= 1'b0;
        end else if (state_pll_reset_hold || pll_loss_event_ref ||
                     !qualified_pll_lock_reg || !pll_loss_armed_reg ||
                     !raw_pll_lock_async || !raw_lock_sync2_ref) begin
            pll_arm_handoff_done_reg <= 1'b0;
        end else begin
            // This edge is one complete reference edge after the arm edge,
            // because the arm is observed here through its pre-edge value.
            pll_arm_handoff_done_reg <= 1'b1;
        end
    end

    // ---------------------------------------------------------------------
    // DDR-domain calibration epoch and qualified generated-output monitoring
    // ---------------------------------------------------------------------

    reg calib_epoch_low_seen_ddr_reg;
    reg ddr_resetn_seen_epoch_reg;
    reg fresh_calib_accepted_epoch_reg;
    reg fresh_calib_valid_ddr_reg;
    reg vendor_monitor_epoch_reg;
    reg vendor_memstop_safe_reg;
    reg vendor_ddrrst_safe_reg;

    wire fresh_calib_arm_candidate_ddr;
    wire vendor_monitor_async_resetn;
    wire vendor_memstop_safe_async_resetn;
    wire vendor_ddrrst_safe_async_resetn;
    wire vendor_memory_stop_event_async;
    wire vendor_generated_ddrrst_event_async;
    wire core_epoch_storage_resetn;

    wire ddr_restart_pending_reg;
    reg  ddr_restart_owned_ref_reg;
    wire unowned_ddr_restart_kill;
    wire asynchronous_core_fault_kill;
    wire core_epoch_kill_async;

    assign unowned_ddr_restart_kill = ddr_restart_pending_reg &&
                                      !ddr_restart_owned_ref_reg;
    assign fresh_calib_arm_candidate_ddr =
        calib_epoch_low_seen_ddr_reg && generated_calib_complete &&
        !vendor_monitor_epoch_reg &&
        (ddr_resetn || ddr_resetn_seen_epoch_reg);

    // The monitor epoch persists until the reference FSM leaves a
    // core-released state.  Each health token has one asynchronous clear only.
    // Clearing a token both asserts the public epoch kills immediately and
    // retains the exact cause until the next reference edge owns the restart.
    assign vendor_monitor_async_resetn = system_resetn &&
        state_core_release && !illegal_state && !pll_loss_async_kill &&
        !unowned_ddr_restart_kill;
    assign vendor_memstop_safe_async_resetn =
        vendor_monitor_async_resetn &&
        !(vendor_monitor_epoch_reg && !generated_pll_stop);
    assign vendor_ddrrst_safe_async_resetn =
        vendor_monitor_async_resetn &&
        !(vendor_monitor_epoch_reg && generated_ddr_rst);

    assign vendor_memory_stop_event_async =
        vendor_monitor_epoch_reg && !vendor_memstop_safe_reg;
    // MEMORY_CLOCK_STOP has the frozen priority when both levels are unsafe.
    assign vendor_generated_ddrrst_event_async =
        vendor_monitor_epoch_reg && vendor_memstop_safe_reg &&
        !vendor_ddrrst_safe_reg;

    assign asynchronous_core_fault_kill = pll_loss_async_kill ||
                                          vendor_memory_stop_event_async ||
                                          vendor_generated_ddrrst_event_async ||
                                          unowned_ddr_restart_kill;
    assign core_epoch_kill_async = !system_resetn || !state_core_release ||
                                   illegal_state ||
                                   asynchronous_core_fault_kill;
    assign core_epoch_storage_resetn = system_resetn &&
                                       !core_epoch_kill_async;

    always @(posedge ddr_clk or negedge vendor_monitor_async_resetn) begin
        if (!vendor_monitor_async_resetn)
            vendor_monitor_epoch_reg <= 1'b0;
        else if (fresh_calib_arm_candidate_ddr)
            vendor_monitor_epoch_reg <= 1'b1;
    end

    always @(posedge ddr_clk or
             negedge vendor_memstop_safe_async_resetn) begin
        if (!vendor_memstop_safe_async_resetn)
            vendor_memstop_safe_reg <= 1'b0;
        else if (fresh_calib_arm_candidate_ddr)
            vendor_memstop_safe_reg <= 1'b1;
    end

    always @(posedge ddr_clk or
             negedge vendor_ddrrst_safe_async_resetn) begin
        if (!vendor_ddrrst_safe_async_resetn)
            vendor_ddrrst_safe_reg <= 1'b0;
        else if (fresh_calib_arm_candidate_ddr)
            vendor_ddrrst_safe_reg <= 1'b1;
    end

    always @(posedge ddr_clk or negedge core_epoch_storage_resetn) begin
        if (!core_epoch_storage_resetn) begin
            calib_epoch_low_seen_ddr_reg    <= 1'b0;
            ddr_resetn_seen_epoch_reg       <= 1'b0;
            fresh_calib_accepted_epoch_reg  <= 1'b0;
            fresh_calib_valid_ddr_reg       <= 1'b0;
        end else begin
            if (ddr_resetn)
                ddr_resetn_seen_epoch_reg <= 1'b1;

            if (!generated_calib_complete) begin
                calib_epoch_low_seen_ddr_reg <= 1'b1;
                fresh_calib_valid_ddr_reg    <= 1'b0;
            end

            if (fresh_calib_arm_candidate_ddr &&
                !fresh_calib_accepted_epoch_reg) begin
                if (!generated_pll_stop) begin
                    fresh_calib_valid_ddr_reg <= 1'b0;
                end else if (generated_ddr_rst) begin
                    fresh_calib_valid_ddr_reg <= 1'b0;
                end else if (ddr_resetn) begin
                    fresh_calib_accepted_epoch_reg <= 1'b1;
                    fresh_calib_valid_ddr_reg      <= 1'b1;
                end
            end
        end
    end

    // ---------------------------------------------------------------------
    // Local reset-release pipelines and return synchronizers
    // ---------------------------------------------------------------------

    reg [2:0] ddr_release_pipe_reg;
    reg [2:0] common_release_pipe_reg;
    reg [2:0] cnn_release_pipe_reg;

    wire ddr_release_allow;
    wire common_release_allow;
    wire cnn_release_allow;

    assign ddr_release_allow = system_resetn && generated_core_resetn &&
                               qualified_pll_lock_reg &&
                               !generated_ddr_rst &&
                               !asynchronous_core_fault_kill;

    always @(posedge ddr_clk or negedge ddr_release_allow) begin
        if (!ddr_release_allow)
            ddr_release_pipe_reg <= 3'b000;
        else
            ddr_release_pipe_reg <= {ddr_release_pipe_reg[1:0], 1'b1};
    end

    assign common_release_allow = system_resetn &&
                                  ((state_reg == STATE_COMMON_RELEASE) ||
                                   (state_reg == STATE_RUN)) &&
                                  !illegal_state &&
                                  !asynchronous_core_fault_kill;

    always @(posedge ref_clk_50m or negedge common_release_allow) begin
        if (!common_release_allow)
            common_release_pipe_reg <= 3'b000;
        else
            common_release_pipe_reg <=
                {common_release_pipe_reg[1:0], 1'b1};
    end

    assign cnn_release_allow = common_release_pipe_reg[2] &&
                               ddr_release_pipe_reg[2] &&
                               !asynchronous_core_fault_kill;

    always @(posedge ddr_clk or negedge cnn_release_allow) begin
        if (!cnn_release_allow)
            cnn_release_pipe_reg <= 3'b000;
        else
            cnn_release_pipe_reg <= {cnn_release_pipe_reg[1:0], 1'b1};
    end

    (* async_reg = "true" *) reg ddr_resetn_sync1_ref;
    (* async_reg = "true" *) reg ddr_resetn_sync2_ref;
    (* async_reg = "true" *) reg fresh_calib_sync1_ref;
    (* async_reg = "true" *) reg fresh_calib_sync2_ref;
    (* async_reg = "true" *) reg vendor_arm_sync1_ref;
    (* async_reg = "true" *) reg vendor_arm_sync2_ref;
    (* async_reg = "true" *) reg cnn_resetn_sync1_ref;
    (* async_reg = "true" *) reg cnn_resetn_sync2_ref;

    always @(posedge ref_clk_50m or negedge core_epoch_storage_resetn) begin
        if (!core_epoch_storage_resetn) begin
            ddr_resetn_sync1_ref   <= 1'b0;
            ddr_resetn_sync2_ref   <= 1'b0;
            fresh_calib_sync1_ref  <= 1'b0;
            fresh_calib_sync2_ref  <= 1'b0;
            vendor_arm_sync1_ref   <= 1'b0;
            vendor_arm_sync2_ref   <= 1'b0;
            cnn_resetn_sync1_ref   <= 1'b0;
            cnn_resetn_sync2_ref   <= 1'b0;
        end else begin
            ddr_resetn_sync1_ref  <= ddr_release_pipe_reg[2];
            ddr_resetn_sync2_ref  <= ddr_resetn_sync1_ref;
            fresh_calib_sync1_ref <= fresh_calib_valid_ddr;
            fresh_calib_sync2_ref <= fresh_calib_sync1_ref;
            vendor_arm_sync1_ref  <= vendor_fault_armed;
            vendor_arm_sync2_ref  <= vendor_arm_sync1_ref;
            cnn_resetn_sync1_ref  <= cnn_release_pipe_reg[2];
            cnn_resetn_sync2_ref  <= cnn_resetn_sync1_ref;
        end
    end

    // ---------------------------------------------------------------------
    // DDR heartbeat.  The toggle is data; it is not used as a clock.
    // ---------------------------------------------------------------------

    reg [3:0] heartbeat_divider_ddr_reg;
    reg       heartbeat_toggle_ddr_reg;
    wire      heartbeat_resetn_ddr;

    assign heartbeat_resetn_ddr = system_resetn &&
                                  !core_epoch_kill_async && ddr_resetn;

    always @(posedge ddr_clk or negedge heartbeat_resetn_ddr) begin
        if (!heartbeat_resetn_ddr) begin
            heartbeat_divider_ddr_reg <= 4'd0;
            heartbeat_toggle_ddr_reg  <= 1'b0;
        end else if (heartbeat_divider_ddr_reg == 4'd15) begin
            heartbeat_divider_ddr_reg <= 4'd0;
            heartbeat_toggle_ddr_reg  <= ~heartbeat_toggle_ddr_reg;
        end else begin
            heartbeat_divider_ddr_reg <= heartbeat_divider_ddr_reg + 4'd1;
        end
    end

    (* async_reg = "true" *) reg heartbeat_sync1_ref;
    (* async_reg = "true" *) reg heartbeat_sync2_ref;
    reg heartbeat_seen_ref_reg;
    reg [9:0] heartbeat_watchdog_count_reg;

    wire heartbeat_watch_active;
    wire heartbeat_change_ref;
    wire heartbeat_timeout_ref;

    assign heartbeat_watch_active = (state_reg == STATE_CALIB_WAIT) ||
                                    (state_reg == STATE_COMMON_RELEASE) ||
                                    (state_reg == STATE_RUN);
    assign heartbeat_change_ref = heartbeat_sync2_ref !=
                                  heartbeat_seen_ref_reg;
    assign heartbeat_timeout_ref = heartbeat_watch_active &&
                                   !heartbeat_change_ref &&
                                   (heartbeat_watchdog_count_reg == 10'd1023);

    always @(posedge ref_clk_50m or negedge core_epoch_storage_resetn) begin
        if (!core_epoch_storage_resetn) begin
            heartbeat_sync1_ref            <= 1'b0;
            heartbeat_sync2_ref            <= 1'b0;
            heartbeat_seen_ref_reg         <= 1'b0;
            heartbeat_watchdog_count_reg   <= 10'd0;
        end else begin
            heartbeat_sync1_ref <= heartbeat_toggle_ddr_reg;
            heartbeat_sync2_ref <= heartbeat_sync1_ref;

            if (!heartbeat_watch_active) begin
                heartbeat_seen_ref_reg       <= heartbeat_sync2_ref;
                heartbeat_watchdog_count_reg <= 10'd0;
            end else if (heartbeat_change_ref) begin
                heartbeat_seen_ref_reg       <= heartbeat_sync2_ref;
                heartbeat_watchdog_count_reg <= 10'd0;
            end else if (!heartbeat_timeout_ref) begin
                heartbeat_watchdog_count_reg <=
                    heartbeat_watchdog_count_reg + 10'd1;
            end
        end
    end

    // ---------------------------------------------------------------------
    // DDR fault capture and exact F+1 / L+2 escalation scheduling
    // ---------------------------------------------------------------------

    reg calibration_loss_wait_adapter_reg;
    reg calibration_diag_due_reg;
    reg escalation_pending_ddr_reg;
    reg [3:0] escalation_cause_ddr_reg;

    wire adapter_new_event_ddr;
    wire watchdog_new_event_ddr;
    wire calib_loss_sample_ddr;
    wire ddr_escalation_event_valid;
    reg  [3:0] ddr_escalation_event_cause;
    wire ddr_diag_capture_event_valid;
    reg  [3:0] ddr_diag_capture_event_cause;
    reg  [7:0] ddr_diag_capture_event_detail;
    wire launch_restart_ddr;

    reg adapter_fault_seen_diag_reg;
    reg ddr_resetn_diag_prev_reg;

    assign adapter_new_event_ddr = adapter_fault &&
                                   !adapter_fault_seen_diag_reg;
    assign watchdog_new_event_ddr = fabric_watchdog_fault &&
                                    !core_epoch_kill_async;
    assign calib_loss_sample_ddr = fresh_calib_valid_ddr_reg &&
                                   !generated_calib_complete &&
                                   !core_epoch_kill_async;
    assign ddr_escalation_event_valid = adapter_new_event_ddr ||
        (!adapter_new_event_ddr && calibration_loss_wait_adapter_reg) ||
        (!adapter_new_event_ddr && !calibration_loss_wait_adapter_reg &&
         watchdog_new_event_ddr);

    // Calibration restart scheduling happens at L+1, but the diagnostic
    // decision waits through L+2 so a registered adapter has one full edge to
    // expose CALIBRATION_LOST (8'h06).  The adapter cause then wins; otherwise
    // the shell publishes the CALIB_LOSS fallback.  A watchdog cannot bypass
    // a calibration decision already waiting for that adapter observation.
    assign ddr_diag_capture_event_valid = adapter_new_event_ddr ||
        (!adapter_new_event_ddr && calibration_diag_due_reg) ||
        (!adapter_new_event_ddr && !calibration_diag_due_reg &&
         !calibration_loss_wait_adapter_reg && watchdog_new_event_ddr);

    always @* begin
        ddr_escalation_event_cause = CAUSE_NONE;
        if (adapter_new_event_ddr) begin
            ddr_escalation_event_cause = CAUSE_ADAPTER_FAULT;
        end else if (calibration_loss_wait_adapter_reg) begin
            ddr_escalation_event_cause = CAUSE_CALIB_LOSS;
        end else if (watchdog_new_event_ddr) begin
            ddr_escalation_event_cause = CAUSE_FABRIC_WATCHDOG;
        end
    end

    always @* begin
        ddr_diag_capture_event_cause  = CAUSE_NONE;
        ddr_diag_capture_event_detail = 8'h00;
        if (adapter_new_event_ddr) begin
            ddr_diag_capture_event_cause  = CAUSE_ADAPTER_FAULT;
            ddr_diag_capture_event_detail = adapter_fault_code;
        end else if (calibration_diag_due_reg) begin
            ddr_diag_capture_event_cause = CAUSE_CALIB_LOSS;
        end else if (!calibration_loss_wait_adapter_reg &&
                     watchdog_new_event_ddr) begin
            ddr_diag_capture_event_cause  = CAUSE_FABRIC_WATCHDOG;
            ddr_diag_capture_event_detail = fabric_watchdog_code;
        end
    end

    assign launch_restart_ddr = escalation_pending_ddr_reg &&
                                !core_epoch_kill_async;

    // The exact adapter-code capture is intentionally outside every core and
    // local reset.  It therefore still records an F edge concurrent with a
    // higher-priority asynchronous PLL loss.  A sampled new ddr_resetn epoch
    // rearms first-fault detection without clearing the sticky bank itself.
    always @(posedge ddr_clk or negedge system_resetn) begin
        if (!system_resetn) begin
            adapter_fault_seen_diag_reg <= 1'b0;
            ddr_resetn_diag_prev_reg    <= 1'b0;
        end else begin
            ddr_resetn_diag_prev_reg <= ddr_resetn;
            if (ddr_resetn && !ddr_resetn_diag_prev_reg)
                adapter_fault_seen_diag_reg <= 1'b0;
            if (adapter_new_event_ddr)
                adapter_fault_seen_diag_reg <= 1'b1;
        end
    end

    always @(posedge ddr_clk or negedge core_epoch_storage_resetn) begin
        if (!core_epoch_storage_resetn) begin
            calibration_loss_wait_adapter_reg  <= 1'b0;
            calibration_diag_due_reg           <= 1'b0;
            escalation_pending_ddr_reg         <= 1'b0;
            escalation_cause_ddr_reg           <= CAUSE_NONE;
        end else begin
            if (calib_loss_sample_ddr)
                calibration_loss_wait_adapter_reg <= 1'b1;

            if (ddr_escalation_event_valid) begin
                escalation_pending_ddr_reg        <= 1'b1;
                escalation_cause_ddr_reg          <=
                    ddr_escalation_event_cause;
                if (calibration_loss_wait_adapter_reg &&
                    !adapter_new_event_ddr)
                    calibration_diag_due_reg <= 1'b1;
                calibration_loss_wait_adapter_reg <= 1'b0;
            end

            if (ddr_diag_capture_event_valid)
                calibration_diag_due_reg <= 1'b0;

            if (launch_restart_ddr)
                escalation_pending_ddr_reg <= 1'b0;
        end
    end

    // Persistent DDR-to-reference restart request.  The pending level is the
    // asynchronous kill until the reference FSM owns the request.  Ownership
    // then allows the fixed hold to complete even if the DDR-side ack has not
    // yet clocked back.
    reg       ddr_restart_pending_storage_reg;
    reg       ddr_restart_req_toggle_reg;
    reg [3:0] ddr_restart_cause_shadow_reg;
    (* async_reg = "true" *) reg ddr_restart_ack_sync1_ddr;
    (* async_reg = "true" *) reg ddr_restart_ack_sync2_ddr;
    reg ddr_restart_ack_toggle_ref_reg;

    assign ddr_restart_pending_reg = ddr_restart_pending_storage_reg;

    always @(posedge ddr_clk or negedge system_resetn) begin
        if (!system_resetn) begin
            ddr_restart_pending_storage_reg <= 1'b0;
            ddr_restart_req_toggle_reg       <= 1'b0;
            ddr_restart_cause_shadow_reg     <= CAUSE_NONE;
            ddr_restart_ack_sync1_ddr        <= 1'b0;
            ddr_restart_ack_sync2_ddr        <= 1'b0;
        end else begin
            ddr_restart_ack_sync1_ddr <= ddr_restart_ack_toggle_ref_reg;
            ddr_restart_ack_sync2_ddr <= ddr_restart_ack_sync1_ddr;

            if (ddr_restart_pending_storage_reg &&
                (ddr_restart_ack_sync2_ddr ==
                 ddr_restart_req_toggle_reg)) begin
                ddr_restart_pending_storage_reg <= 1'b0;
            end

            if (launch_restart_ddr &&
                !ddr_restart_pending_storage_reg) begin
                ddr_restart_pending_storage_reg <= 1'b1;
                ddr_restart_req_toggle_reg <=
                    ~ddr_restart_req_toggle_reg;
                ddr_restart_cause_shadow_reg  <=
                    escalation_cause_ddr_reg;
            end
        end
    end

    (* async_reg = "true" *) reg ddr_restart_req_sync1_ref;
    (* async_reg = "true" *) reg ddr_restart_req_sync2_ref;
    (* async_reg = "true" *) reg ddr_restart_pending_sync1_ref;
    (* async_reg = "true" *) reg ddr_restart_pending_sync2_ref;
    reg ddr_restart_req_seen_ref_reg;

    wire ddr_restart_event_ref;

    assign ddr_restart_event_ref = ddr_restart_req_sync2_ref !=
                                   ddr_restart_req_seen_ref_reg;

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            ddr_restart_req_sync1_ref       <= 1'b0;
            ddr_restart_req_sync2_ref       <= 1'b0;
            ddr_restart_pending_sync1_ref   <= 1'b0;
            ddr_restart_pending_sync2_ref   <= 1'b0;
            ddr_restart_req_seen_ref_reg    <= 1'b0;
            ddr_restart_ack_toggle_ref_reg  <= 1'b0;
            ddr_restart_owned_ref_reg       <= 1'b0;
        end else begin
            ddr_restart_req_sync1_ref     <= ddr_restart_req_toggle_reg;
            ddr_restart_req_sync2_ref     <= ddr_restart_req_sync1_ref;
            ddr_restart_pending_sync1_ref <=
                ddr_restart_pending_storage_reg;
            ddr_restart_pending_sync2_ref <=
                ddr_restart_pending_sync1_ref;

            if (ddr_restart_event_ref) begin
                ddr_restart_req_seen_ref_reg   <=
                    ddr_restart_req_sync2_ref;
                ddr_restart_ack_toggle_ref_reg <=
                    ddr_restart_req_sync2_ref;
                ddr_restart_owned_ref_reg      <= 1'b1;
            end else if (ddr_restart_owned_ref_reg &&
                         !ddr_restart_pending_sync2_ref) begin
                ddr_restart_owned_ref_reg <= 1'b0;
            end
        end
    end

    // ---------------------------------------------------------------------
    // DDR diagnostic bank and stable-bus toggle/acknowledge transfer
    // ---------------------------------------------------------------------

    reg       adapter_diag_sticky_ddr_reg;
    reg [7:0] adapter_diag_code_ddr_reg;
    reg       ddr_diag_inflight_reg;
    reg       ddr_diag_clear_pending_reg;
    reg       ddr_diag_req_toggle_reg;
    reg [3:0] ddr_diag_cause_shadow_reg;
    reg [7:0] ddr_diag_detail_shadow_reg;
    (* async_reg = "true" *) reg ddr_diag_ack_sync1_ddr;
    (* async_reg = "true" *) reg ddr_diag_ack_sync2_ddr;
    reg ddr_diag_ack_toggle_ref_reg;

    wire ddr_diag_ack_event;

    assign ddr_diag_ack_event = ddr_diag_inflight_reg &&
                                (ddr_diag_ack_sync2_ddr ==
                                 ddr_diag_req_toggle_reg);

    always @(posedge ddr_clk or negedge system_resetn) begin
        if (!system_resetn) begin
            adapter_diag_sticky_ddr_reg <= 1'b0;
            adapter_diag_code_ddr_reg   <= 8'h00;
            ddr_diag_inflight_reg       <= 1'b0;
            ddr_diag_clear_pending_reg  <= 1'b0;
            ddr_diag_req_toggle_reg     <= 1'b0;
            ddr_diag_cause_shadow_reg   <= CAUSE_NONE;
            ddr_diag_detail_shadow_reg  <= 8'h00;
            ddr_diag_ack_sync1_ddr      <= 1'b0;
            ddr_diag_ack_sync2_ddr      <= 1'b0;
        end else begin
            ddr_diag_ack_sync1_ddr <= ddr_diag_ack_toggle_ref_reg;
            ddr_diag_ack_sync2_ddr <= ddr_diag_ack_sync1_ddr;

            if (ddr_diag_inflight_reg && diag_w1c_ddr)
                ddr_diag_clear_pending_reg <= 1'b1;

            if (ddr_diag_ack_event) begin
                ddr_diag_inflight_reg      <= 1'b0;
                ddr_diag_clear_pending_reg <= 1'b0;

                if (adapter_new_event_ddr &&
                    (!adapter_diag_sticky_ddr_reg ||
                     ddr_diag_clear_pending_reg || diag_w1c_ddr)) begin
                    adapter_diag_sticky_ddr_reg <= 1'b1;
                    adapter_diag_code_ddr_reg   <= adapter_fault_code;
                end else if (ddr_diag_clear_pending_reg || diag_w1c_ddr) begin
                    adapter_diag_sticky_ddr_reg <= 1'b0;
                    adapter_diag_code_ddr_reg   <= 8'h00;
                end

                if (ddr_diag_capture_event_valid) begin
                    ddr_diag_inflight_reg     <= 1'b1;
                    ddr_diag_req_toggle_reg   <=
                        ~ddr_diag_req_toggle_reg;
                    ddr_diag_cause_shadow_reg <=
                        ddr_diag_capture_event_cause;
                    ddr_diag_detail_shadow_reg <=
                        ddr_diag_capture_event_detail;
                end
            end else if (!ddr_diag_inflight_reg) begin
                if (adapter_new_event_ddr &&
                    (!adapter_diag_sticky_ddr_reg || diag_w1c_ddr)) begin
                    adapter_diag_sticky_ddr_reg <= 1'b1;
                    adapter_diag_code_ddr_reg   <= adapter_fault_code;
                end else if (diag_w1c_ddr && !adapter_new_event_ddr) begin
                    adapter_diag_sticky_ddr_reg <= 1'b0;
                    adapter_diag_code_ddr_reg   <= 8'h00;
                end

                if (ddr_diag_capture_event_valid) begin
                    ddr_diag_inflight_reg     <= 1'b1;
                    ddr_diag_req_toggle_reg   <=
                        ~ddr_diag_req_toggle_reg;
                    ddr_diag_cause_shadow_reg <=
                        ddr_diag_capture_event_cause;
                    ddr_diag_detail_shadow_reg <=
                        ddr_diag_capture_event_detail;
                end
            end else if (adapter_new_event_ddr &&
                         !adapter_diag_sticky_ddr_reg) begin
                // An older cause may own the immutable CDC shadow, but the
                // dedicated DDR adapter bank must still capture the first
                // exact adapter code on its F edge.  It does not enqueue or
                // mutate the in-flight reference-domain generation.
                adapter_diag_sticky_ddr_reg <= 1'b1;
                adapter_diag_code_ddr_reg   <= adapter_fault_code;
            end
        end
    end

    (* async_reg = "true" *) reg ddr_diag_req_sync1_ref;
    (* async_reg = "true" *) reg ddr_diag_req_sync2_ref;
    reg ddr_diag_req_seen_ref_reg;

    wire ddr_diag_event_ref;

    assign ddr_diag_event_ref = ddr_diag_req_sync2_ref !=
                                ddr_diag_req_seen_ref_reg;

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            ddr_diag_req_sync1_ref      <= 1'b0;
            ddr_diag_req_sync2_ref      <= 1'b0;
            ddr_diag_req_seen_ref_reg   <= 1'b0;
            ddr_diag_ack_toggle_ref_reg <= 1'b0;
        end else begin
            ddr_diag_req_sync1_ref <= ddr_diag_req_toggle_reg;
            ddr_diag_req_sync2_ref <= ddr_diag_req_sync1_ref;
            if (ddr_diag_event_ref) begin
                ddr_diag_req_seen_ref_reg   <= ddr_diag_req_sync2_ref;
                ddr_diag_ack_toggle_ref_reg <= ddr_diag_req_sync2_ref;
            end
        end
    end

    // ---------------------------------------------------------------------
    // Reference-domain event selection, watchdog terminals, and diagnostics
    // ---------------------------------------------------------------------

    wire pll_lock_timeout_ref;
    wire ddr_start_success_ref;
    wire ddr_start_timeout_ref;
    wire calib_success_ref;
    wire calib_timeout_ref;
    wire cnn_release_success_ref;

    assign lock_qualification_success =
        (state_reg == STATE_PLL_LOCK_WAIT) && raw_lock_sync2_ref &&
        raw_pll_lock_async &&
        (lock_high_count_reg == PLL_LOCK_HIGH_LAST);
    assign pll_lock_timeout_ref =
        (state_reg == STATE_PLL_LOCK_WAIT) &&
        !lock_qualification_success &&
        (state_timer_reg == PLL_LOCK_TIMEOUT_LAST);
    assign ddr_start_success_ref =
        (state_reg == STATE_CORE_RELEASE_WAIT) && ddr_resetn_sync2_ref;
    assign ddr_start_timeout_ref =
        (state_reg == STATE_CORE_RELEASE_WAIT) &&
        !ddr_start_success_ref &&
        (state_timer_reg == DDR_START_TIMEOUT_LAST);
    assign calib_success_ref =
        (state_reg == STATE_CALIB_WAIT) && fresh_calib_sync2_ref &&
        vendor_arm_sync2_ref;
    assign calib_timeout_ref =
        (state_reg == STATE_CALIB_WAIT) && !calib_success_ref &&
        (state_timer_reg == CALIB_TIMEOUT_LAST);
    assign cnn_release_success_ref =
        (state_reg == STATE_COMMON_RELEASE) && cnn_resetn_sync2_ref;

    reg manual_request_seen_reg;
    wire manual_restart_event_ref;

    assign restart_req_ready_ref = state_reg != STATE_SYSTEM_HOLD;
    assign manual_restart_event_ref = restart_req_valid_ref &&
                                      restart_req_ready_ref &&
                                      !manual_request_seen_reg;

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn)
            manual_request_seen_reg <= 1'b0;
        else if (!restart_req_valid_ref)
            manual_request_seen_reg <= 1'b0;
        else if (restart_req_ready_ref && !manual_request_seen_reg)
            manual_request_seen_reg <= 1'b1;
    end

    reg control_event_valid;

    always @* begin
        control_event_valid  = 1'b0;

        if (pll_loss_event_ref) begin
            control_event_valid = 1'b1;
        end else if (vendor_memory_stop_event_async) begin
            control_event_valid = 1'b1;
        end else if (vendor_generated_ddrrst_event_async) begin
            control_event_valid = 1'b1;
        end else if (heartbeat_timeout_ref) begin
            control_event_valid = 1'b1;
        end else if (ddr_restart_event_ref &&
                     (ddr_restart_cause_shadow_reg ==
                      CAUSE_ADAPTER_FAULT)) begin
            control_event_valid = 1'b1;
        end else if (ddr_restart_event_ref &&
                     (ddr_restart_cause_shadow_reg ==
                      CAUSE_CALIB_LOSS)) begin
            control_event_valid = 1'b1;
        end else if (ddr_restart_event_ref &&
                     (ddr_restart_cause_shadow_reg ==
                      CAUSE_FABRIC_WATCHDOG)) begin
            control_event_valid = 1'b1;
        end else if (pll_lock_timeout_ref) begin
            control_event_valid = 1'b1;
        end else if (ddr_start_timeout_ref) begin
            control_event_valid = 1'b1;
        end else if (calib_timeout_ref) begin
            control_event_valid = 1'b1;
        end else if (illegal_state) begin
            control_event_valid = 1'b1;
        end else if (manual_restart_event_ref) begin
            control_event_valid = 1'b1;
        end
    end

    wire any_pll_class_event_ref;
    assign any_pll_class_event_ref = pll_loss_event_ref ||
                                     pll_lock_timeout_ref ||
                                     illegal_state;

    reg       diagnostic_event_valid;
    reg [3:0] diagnostic_event_cause;
    reg [7:0] diagnostic_event_detail;

    always @* begin
        diagnostic_event_valid  = 1'b0;
        diagnostic_event_cause  = CAUSE_NONE;
        diagnostic_event_detail = 8'h00;

        if (pll_loss_event_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_PLL_LOSS;
        end else if (vendor_memory_stop_event_async) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_MEMORY_CLOCK_STOP;
        end else if (vendor_generated_ddrrst_event_async) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_GENERATED_DDR_RST;
        end else if (heartbeat_timeout_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_DDR_HEARTBEAT_TIMEOUT;
        end else if (ddr_diag_event_ref &&
                     (ddr_diag_cause_shadow_reg == CAUSE_ADAPTER_FAULT)) begin
            diagnostic_event_valid  = 1'b1;
            diagnostic_event_cause  = CAUSE_ADAPTER_FAULT;
            diagnostic_event_detail = ddr_diag_detail_shadow_reg;
        end else if (ddr_diag_event_ref &&
                     (ddr_diag_cause_shadow_reg == CAUSE_CALIB_LOSS)) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_CALIB_LOSS;
        end else if (ddr_diag_event_ref &&
                     (ddr_diag_cause_shadow_reg ==
                      CAUSE_FABRIC_WATCHDOG)) begin
            diagnostic_event_valid  = 1'b1;
            diagnostic_event_cause  = CAUSE_FABRIC_WATCHDOG;
            diagnostic_event_detail = ddr_diag_detail_shadow_reg;
        end else if (pll_lock_timeout_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_PLL_LOCK_TIMEOUT;
        end else if (ddr_start_timeout_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_DDR_START_TIMEOUT;
        end else if (calib_timeout_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_CALIB_TIMEOUT;
        end else if (illegal_state) begin
            diagnostic_event_valid  = 1'b1;
            diagnostic_event_cause  = CAUSE_ILLEGAL_STATE;
            diagnostic_event_detail = {4'h0, state_reg};
        end else if (manual_restart_event_ref) begin
            diagnostic_event_valid = 1'b1;
            diagnostic_event_cause = CAUSE_MANUAL_RESTART;
        end
    end

    reg       shell_diag_sticky_ref_reg;
    reg [3:0] shell_diag_cause_ref_reg;
    reg [7:0] shell_diag_detail_ref_reg;

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            shell_diag_sticky_ref_reg <= 1'b0;
            shell_diag_cause_ref_reg  <= CAUSE_NONE;
            shell_diag_detail_ref_reg <= 8'h00;
        end else if (diagnostic_event_valid &&
                     (!shell_diag_sticky_ref_reg || diag_w1c_ref)) begin
            shell_diag_sticky_ref_reg <= 1'b1;
            shell_diag_cause_ref_reg  <= diagnostic_event_cause;
            shell_diag_detail_ref_reg <= diagnostic_event_detail;
        end else if (diag_w1c_ref) begin
            shell_diag_sticky_ref_reg <= 1'b0;
            shell_diag_cause_ref_reg  <= CAUSE_NONE;
            shell_diag_detail_ref_reg <= 8'h00;
        end
    end

    // ---------------------------------------------------------------------
    // Fixed state machine and exact edge-count semantics
    // ---------------------------------------------------------------------

    always @* begin
        state_next         = state_reg;
        reload_state_timer = 1'b0;

        // Normal sequence progress is computed first.  A core-class event in
        // an already stronger PLL phase records the event but does not pause
        // or reload that phase's counter.
        case (state_reg)
            STATE_SYSTEM_HOLD: begin
                if (state_timer_reg == REF_RELEASE_LAST)
                    state_next = STATE_PLL_RESET_HOLD;
            end
            STATE_PLL_RESET_HOLD: begin
                if (state_timer_reg == PLL_RESET_HOLD_LAST)
                    state_next = STATE_PLL_LOCK_WAIT;
            end
            STATE_PLL_LOCK_WAIT: begin
                if (lock_qualification_success)
                    state_next = STATE_CORE_RESET_HOLD;
            end
            STATE_CORE_RESET_HOLD: begin
                if (state_timer_reg == CORE_RESET_HOLD_LAST)
                    state_next = STATE_CORE_RELEASE_WAIT;
            end
            STATE_CORE_RELEASE_WAIT: begin
                if (ddr_start_success_ref)
                    state_next = STATE_CALIB_WAIT;
            end
            STATE_CALIB_WAIT: begin
                if (calib_success_ref)
                    state_next = STATE_COMMON_RELEASE;
            end
            STATE_COMMON_RELEASE: begin
                if (cnn_release_success_ref)
                    state_next = STATE_RUN;
            end
            STATE_RUN: begin
                state_next = STATE_RUN;
            end
            STATE_CORE_RESTART_HOLD: begin
                if (state_timer_reg == FAULT_HOLD_LAST)
                    state_next = STATE_CORE_RELEASE_WAIT;
            end
            STATE_PLL_RESTART_HOLD: begin
                if (state_timer_reg == FAULT_HOLD_LAST)
                    state_next = STATE_PLL_LOCK_WAIT;
            end
            default: begin
                state_next = STATE_PLL_RESTART_HOLD;
                reload_state_timer = 1'b1;
            end
        endcase

        if ((state_reg != STATE_SYSTEM_HOLD) &&
            (control_event_valid || any_pll_class_event_ref)) begin
            if (any_pll_class_event_ref) begin
                state_next = STATE_PLL_RESTART_HOLD;
                reload_state_timer = 1'b1;
            end else begin
                case (state_reg)
                    STATE_PLL_RESET_HOLD,
                    STATE_PLL_LOCK_WAIT,
                    STATE_PLL_RESTART_HOLD: begin
                        // Continue the in-progress stronger sequence.
                    end
                    STATE_CORE_RESTART_HOLD: begin
                        state_next = STATE_CORE_RESTART_HOLD;
                        reload_state_timer = 1'b1;
                    end
                    STATE_CORE_RESET_HOLD,
                    STATE_CORE_RELEASE_WAIT,
                    STATE_CALIB_WAIT,
                    STATE_COMMON_RELEASE,
                    STATE_RUN: begin
                        state_next = STATE_CORE_RESTART_HOLD;
                        reload_state_timer = 1'b1;
                    end
                    default: begin
                        state_next = STATE_PLL_RESTART_HOLD;
                        reload_state_timer = 1'b1;
                    end
                endcase
            end
        end

        // Defensive monotonicity recovery: an impossible retained PLL class
        // beside a core-hold encoding upgrades to the PLL hold immediately.
        if (restart_class_pll_reg &&
            (state_reg == STATE_CORE_RESTART_HOLD)) begin
            state_next = STATE_PLL_RESTART_HOLD;
            reload_state_timer = 1'b1;
        end
    end

    always @(posedge ref_clk_50m or negedge system_resetn) begin
        if (!system_resetn) begin
            state_reg                 <= STATE_SYSTEM_HOLD;
            state_timer_reg           <= 24'd0;
            restart_class_pll_reg     <= 1'b0;
        end else begin
            state_reg <= state_next;

            if ((state_next != state_reg) || reload_state_timer) begin
                state_timer_reg <= 24'd0;
            end else begin
                case (state_reg)
                    STATE_SYSTEM_HOLD,
                    STATE_PLL_RESET_HOLD,
                    STATE_PLL_LOCK_WAIT,
                    STATE_CORE_RESET_HOLD,
                    STATE_CORE_RELEASE_WAIT,
                    STATE_CALIB_WAIT,
                    STATE_CORE_RESTART_HOLD,
                    STATE_PLL_RESTART_HOLD:
                        state_timer_reg <= state_timer_reg + 24'd1;
                    default:
                        state_timer_reg <= 24'd0;
                endcase
            end

            if (any_pll_class_event_ref)
                restart_class_pll_reg <= 1'b1;
            else if ((state_reg == STATE_PLL_LOCK_WAIT) &&
                     lock_qualification_success)
                restart_class_pll_reg <= 1'b0;
            else if ((state_reg == STATE_RUN) &&
                     control_event_valid)
                restart_class_pll_reg <= 1'b0;
        end
    end

    // ---------------------------------------------------------------------
    // Public outputs.  Asynchronous pending events gate epoch outputs only
    // until the reference FSM owns them; state then supplies the fixed hold.
    // ---------------------------------------------------------------------

    assign pll_reset = !system_resetn || state_pll_reset_hold ||
                       pll_loss_async_kill || armed_sync_low_catchup;
    assign pll_enclk2 = generated_pll_stop;
    assign generated_core_resetn = system_resetn && state_core_release &&
                                   !illegal_state &&
                                   !asynchronous_core_fault_kill;

    assign ddr_resetn = ddr_release_pipe_reg[2];
    assign fresh_calib_valid_ddr = fresh_calib_valid_ddr_reg &&
                                   !core_epoch_kill_async;
    assign ddr_fabric_epoch_resetn_src = common_release_pipe_reg[2];
    assign cnn_common_resetn_src = common_release_pipe_reg[2];
    assign cnn_resetn = cnn_release_pipe_reg[2];

    assign main_pll_epoch_resetn_src = system_resetn &&
        pll_arm_handoff_done_reg && qualified_pll_lock_reg &&
        pll_loss_armed_reg && raw_pll_lock_async && raw_lock_sync2_ref &&
        !pll_loss_async_kill && !state_pll_reset_hold;

    assign shell_ready = system_resetn && (state_reg == STATE_RUN) &&
                         cnn_resetn_sync2_ref &&
                         !asynchronous_core_fault_kill && !illegal_state;
    assign qualified_pll_lock = qualified_pll_lock_reg;
    assign vendor_fault_armed = vendor_monitor_epoch_reg &&
                                vendor_memstop_safe_reg &&
                                vendor_ddrrst_safe_reg &&
                                !core_epoch_kill_async;
    assign shell_state = state_reg;

    assign adapter_diag_sticky_ddr = adapter_diag_sticky_ddr_reg;
    assign adapter_diag_code_ddr = adapter_diag_code_ddr_reg;
    assign shell_diag_sticky_ref = shell_diag_sticky_ref_reg;
    assign shell_diag_cause_ref = shell_diag_cause_ref_reg;
    assign shell_diag_detail_ref = shell_diag_detail_ref_reg;

endmodule
