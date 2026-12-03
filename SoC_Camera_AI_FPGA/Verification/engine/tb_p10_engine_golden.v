`timescale 1ns/1ps
// tb_p10_engine_golden.v - Full 84-node bit-exact golden runner for eits_engine_top_full.
// Drives real APB CSRs, host program table, unified 4 MiB byte-addressed DDR (0x1000_0000..0x103F_FFFF),
// and dumps every node's DDR output tensor at node_done_w plus all HEAD v2 ring commits.
module tb_p10_engine_golden #(
    parameter integer CLK_NS = 10,
    parameter integer OMIT_SCORE_BUSY_FAULT = 0,
    parameter integer PIPELINED_READS = 0
);
    localparam [31:0] HEAP_BASE     = 32'h1000_0000;
    localparam [31:0] WSTAGE_BASE   = 32'h1020_0000;
    localparam [31:0] RECORD_BASE   = 32'h1028_0000;
    localparam [31:0] OUT_RING_BASE = 32'h1030_0000;
    localparam [31:0] RING_SIZE     = 32'h0010_0000;
    localparam integer MEM_BEATS    = 139264; // 4 MiB + 256 KiB LIF shadow (0x1000_0000..0x1043_FFFF)
    localparam integer RD_LAT       = 4;
    localparam integer JOB_LIMIT    = 8000000;

    GSR GSR(.GSRI(1'b1));

    reg clk = 1'b0;
    always #(CLK_NS/2) clk = ~clk;

    reg rst_n = 1'b0;
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [11:0] paddr = 12'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;

    reg         host_valid = 1'b0, host_is_param = 1'b0;
    reg  [6:0]  host_index = 7'd0;
    reg  [127:0] host_wdata = 128'd0;
    wire [83:0] desc_written, param_written;
    wire        param_all_valid;

    wire        mem_rd_req_valid, mem_rd_req_ready, mem_rd_data_ready;
    wire [31:0] mem_rd_req_addr;
    wire [15:0] mem_rd_req_beats;
    reg         mem_rd_data_valid = 1'b0, mem_rd_data_last = 1'b0;
    wire        mem_rd_data_error = 1'b0;
    reg  [255:0] mem_rd_data = 256'd0;

    wire        mem_wr_valid;
    wire        mem_wr_ready = 1'b1;
    wire [31:0] mem_wr_addr, mem_wr_mask;
    wire [255:0] mem_wr_data;
    wire        mem_wr_last;
    reg         mem_wr_rsp_done = 1'b0;
    wire        mem_wr_rsp_error = 1'b0;

    reg         ring_ack_valid = 1'b0;
    reg  [31:0] ring_ack_len = 32'd0;
    wire [31:0] ring_wr_ptr, ring_rd_ptr, ring_free_bytes;

    wire        irq, irq_done, irq_fault, irq_watchdog, plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  cur_node, prog_count, param_count, head_count;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire        busy, quiescent;

    eits_engine_top_full #(
        .CLK_MHZ(1000 / CLK_NS),
        .OMIT_SCORE_BUSY_FAULT(OMIT_SCORE_BUSY_FAULT),
        .RING_SIZE(RING_SIZE),
        .RECORD_BASE(RECORD_BASE),
        .OUT_RING_BASE(OUT_RING_BASE),
        .DMA_TIMEOUT(1024),
        .DP_RST_STRETCH(8),
        .ENG_WD_CYCLES(32'd16384),
        .NODE_MAX_CYCLES(32'h0100_0000)
    ) u_dut (
        .clk(clk), .rst_n(rst_n),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param),
        .host_index(host_index), .host_wdata(host_wdata),
        .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_beats(mem_rd_req_beats),
        .mem_rd_data_ready(mem_rd_data_ready),
        .mem_rd_data_valid(mem_rd_data_valid), .mem_rd_data(mem_rd_data),
        .mem_rd_data_last(mem_rd_data_last), .mem_rd_data_error(mem_rd_data_error),
        .mem_wr_valid(mem_wr_valid), .mem_wr_ready(mem_wr_ready),
        .mem_wr_addr(mem_wr_addr), .mem_wr_data(mem_wr_data),
        .mem_wr_mask(mem_wr_mask), .mem_wr_last(mem_wr_last),
        .mem_wr_rsp_done(mem_wr_rsp_done), .mem_wr_rsp_error(mem_wr_rsp_error),
        .ring_ack_valid(ring_ack_valid), .ring_ack_len(ring_ack_len),
        .ring_wr_ptr(ring_wr_ptr), .ring_rd_ptr(ring_rd_ptr), .ring_free_bytes(ring_free_bytes),
        .ext_dma_done(1'b0), .ext_dma_error(1'b0),
        .ext_cam_frame(1'b0), .ext_vid_shell(1'b0), .ext_spool_event(1'b0),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault),
        .irq_watchdog(irq_watchdog), .plic_irq(plic_irq),
        .fault_info(fault_info), .cur_node(cur_node),
        .score_done(score_done), .score_busy(score_busy), .score_fault(score_fault),
        .owner_status(owner_status), .prog_base(prog_base), .param_base(param_base),
        .prog_count(prog_count), .param_count(param_count), .busy(busy),
        .quiescent(quiescent), .head_count(head_count)
    );

    // ---------------------------------------------------------------- Unified 4 MiB DDR + read/write FSM
    reg [255:0] mem [0:MEM_BEATS-1];

    localparam integer RQ_CAP = 64;
    reg [31:0]  rq_addr_q  [0:RQ_CAP-1];
    reg [15:0]  rq_beats_q [0:RQ_CAP-1];
    reg [31:0]  rq_due_q   [0:RQ_CAP-1];
    reg [31:0]  model_cycle = 0;
    reg [5:0]   rq_head = 0, rq_tail = 0;
    reg [6:0]   rq_cnt = 0;
    reg         rd_act = 1'b0;
    reg [31:0]  rd_cur_addr = 32'd0;
    reg [15:0]  rd_rem = 16'd0;
    reg [3:0]   rd_wait = 4'd0;

    assign mem_rd_req_ready = (rq_cnt < RQ_CAP[6:0]);

    wire [31:0] wr_beat_idx = (mem_wr_addr - HEAP_BASE) >> 5;
    integer kb;
    integer ring_fd = 0;
    reg     ring_log_en = 1'b0;

    always @(posedge clk) begin
        if (!rst_n) begin
            rq_head <= 0; rq_tail <= 0; rq_cnt <= 0;
            model_cycle <= 0;
            rd_act <= 1'b0; rd_rem <= 0; rd_wait <= 0;
            mem_rd_data_valid <= 1'b0; mem_rd_data_last <= 1'b0; mem_rd_data <= 256'd0;
            mem_wr_rsp_done <= 1'b0;
        end else begin
            model_cycle <= model_cycle + 32'd1;
            // Write port
            mem_wr_rsp_done <= mem_wr_valid && mem_wr_ready && mem_wr_last;
            if (mem_wr_valid && mem_wr_ready) begin
                if (mem_wr_addr >= HEAP_BASE && wr_beat_idx < MEM_BEATS) begin
                    for (kb = 0; kb < 32; kb = kb + 1) begin
                        if (mem_wr_mask[kb])
                            mem[wr_beat_idx][kb*8 +: 8] <= mem_wr_data[kb*8 +: 8];
                    end
                end
                if (ring_log_en && ring_fd != 0 &&
                    (mem_wr_addr >= OUT_RING_BASE) && (mem_wr_addr < OUT_RING_BASE + RING_SIZE)) begin
                    $fwrite(ring_fd, "W %08x %064x\n", mem_wr_addr, mem_wr_data);
                end
            end

            // Read queue push + pop
            begin : rd_blk
                reg push_e, pop_e;
                reg [31:0] ridx;
                push_e = mem_rd_req_valid && mem_rd_req_ready;
                pop_e = 1'b0;

                // In the throughput probe each request's latency starts
                // at enqueue. Ready requests may return successive beats
                // across request boundaries on the same 256-bit link.
                if (PIPELINED_READS != 0 && rq_cnt != 0 &&
                    model_cycle >= rq_due_q[rq_head] &&
                    (!rd_act || (mem_rd_data_valid && mem_rd_data_ready && rd_rem == 16'd1))) begin
                    pop_e = 1'b1;
                    ridx = ((rq_addr_q[rq_head] - HEAP_BASE) >> 5);
                    mem_rd_data <= (ridx < MEM_BEATS) ? mem[ridx] : 256'd0;
                    mem_rd_data_valid <= 1'b1;
                    mem_rd_data_last <= (rq_beats_q[rq_head] == 16'd1);
                    rd_cur_addr <= {rq_addr_q[rq_head][31:5], 5'd0} + 32'd32;
                    rd_rem <= rq_beats_q[rq_head];
                    rd_act <= 1'b1;
                    rq_head <= rq_head + 6'd1;
                end else if (mem_rd_data_valid && mem_rd_data_ready) begin
                    if (rd_rem == 16'd1) begin
                        mem_rd_data_valid <= 1'b0;
                        mem_rd_data_last <= 1'b0;
                        rd_act <= 1'b0;
                    end else begin
                        ridx = ((rd_cur_addr - HEAP_BASE) >> 5);
                        mem_rd_data <= (ridx < MEM_BEATS) ? mem[ridx] : 256'd0;
                        mem_rd_data_last <= (rd_rem == 16'd2);
                        rd_cur_addr <= rd_cur_addr + 32'd32;
                        rd_rem <= rd_rem - 16'd1;
                    end
                end else if (PIPELINED_READS == 0 && !rd_act && rq_cnt != 0) begin
                    pop_e = 1'b1;
                    rd_act <= 1'b1;
                    rd_cur_addr <= {rq_addr_q[rq_head][31:5], 5'd0};
                    rd_rem <= rq_beats_q[rq_head];
                    rd_wait <= RD_LAT[3:0];
                    rq_head <= rq_head + 6'd1;
                end else if (rd_act && !mem_rd_data_valid) begin
                    if (rd_wait != 0) begin
                        rd_wait <= rd_wait - 4'd1;
                    end else begin
                        ridx = ((rd_cur_addr - HEAP_BASE) >> 5);
                        mem_rd_data_valid <= 1'b1;
                        mem_rd_data <= (ridx < MEM_BEATS) ? mem[ridx] : 256'd0;
                        mem_rd_data_last <= (rd_rem == 16'd1);
                        rd_cur_addr <= rd_cur_addr + 32'd32;
                    end
                end

                if (push_e) begin
                    rq_addr_q[rq_tail] <= mem_rd_req_addr;
                    rq_beats_q[rq_tail] <= mem_rd_req_beats;
                    rq_due_q[rq_tail] <= model_cycle + RD_LAT;
                    rq_tail <= rq_tail + 6'd1;
                end
                if (push_e && !pop_e) rq_cnt <= rq_cnt + 7'd1;
                else if (!push_e && pop_e) rq_cnt <= rq_cnt - 7'd1;
            end
        end
    end

    // Auto-ack ring commits and log A <rd_ptr> <wr_ptr>
    always @(posedge clk) begin
        if (!rst_n) begin
            ring_ack_valid <= 1'b0;
            ring_ack_len   <= 32'd0;
        end else begin
            ring_ack_valid <= u_dut.tw_head_commit_valid;
            ring_ack_len   <= ring_wr_ptr - ring_rd_ptr;
            if (u_dut.tw_head_commit_valid && ring_log_en && ring_fd != 0)
                $fwrite(ring_fd, "A %08x %08x\n", ring_rd_ptr, ring_wr_ptr);
        end
    end

    // Node dump table
    reg [31:0]  node_info [0:84*4-1];
    reg         dump_en = 1'b0;
    integer     cur_job_id = 0;
    reg [8*512-1:0] vecdir, dumpdir;
    integer rd_reqs, rd_beats, rd_stalls, rd_no_beat, wr_beats;

    always @(posedge clk) begin
        if (!busy) begin
            rd_reqs <= 0;
            rd_beats <= 0;
            rd_stalls <= 0;
            rd_no_beat <= 0;
            wr_beats <= 0;
        end else begin
            if (mem_rd_req_valid && mem_rd_req_ready) rd_reqs <= rd_reqs + 1;
            if (mem_rd_data_valid && mem_rd_data_ready) rd_beats <= rd_beats + 1;
            if (mem_rd_req_valid && !mem_rd_req_ready) rd_stalls <= rd_stalls + 1;
            if ((rq_cnt != 0 || rd_act) && !mem_rd_data_valid) rd_no_beat <= rd_no_beat + 1;
            if (mem_wr_valid && mem_wr_ready) wr_beats <= wr_beats + 1;
        end
    end

    always @(posedge clk) begin
        if (rst_n && dump_en && u_dut.node_done_w) begin : dump_blk
            integer nid, pg, nb, nbt, bi, fd;
            reg [31:0] bidx;
            string fname;
            nid = u_dut.perf_node_w;
            if (node_info[nid*4 + 3] == 32'd0) begin
                pg  = node_info[nid*4 + 0];
                nb  = node_info[nid*4 + 1];
                nbt = (nb + 31) >> 5;
                fname = $sformatf("%0s/job_%0d_node_%0d.hex256", dumpdir, cur_job_id, nid);
                fd = $fopen(fname, "w");
                bidx = pg << 7;
                for (bi = 0; bi < nbt; bi = bi + 1)
                    $fwrite(fd, "%064x\n", mem[bidx + bi]);
                $fclose(fd);
            end
        end
    end

    // ---------------------------------------------------------------- CSR & host load tasks
    task apb_write(input [11:0] a, input [31:0] d);
        begin
            @(posedge clk);
            psel <= 1'b1; penable <= 1'b0; pwrite <= 1'b1; paddr <= a; pwdata <= d;
            @(posedge clk);
            penable <= 1'b1;
            @(posedge clk);
            while (!pready) @(posedge clk);
            psel <= 1'b0; penable <= 1'b0; pwrite <= 1'b0;
        end
    endtask

    task host_load(input isp, input [6:0] idx, input [127:0] val);
        begin
            @(posedge clk);
            host_valid <= 1'b1; host_is_param <= isp; host_index <= idx; host_wdata <= val;
            @(posedge clk);
            host_valid <= 1'b0;
        end
    endtask

    task wait_quiescent;
        integer n;
        begin
            n = 0;
            while (!quiescent && n < 50000) begin @(posedge clk); n = n + 1; end
            if (n >= 50000) begin
                $display("TB_P10_ENGINE_GOLDEN: FAIL quiescent timeout");
                $fatal(1);
            end
        end
    endtask

    task soft_reset;
        begin
            apb_write(12'h004, 32'h0000_0003);
            repeat (10) @(posedge clk);
            wait_quiescent;
        end
    endtask

    // Program images & inputs
    reg [127:0] desc_mem   [0:83];
    reg [127:0] param_mem  [0:83];
    reg [255:0] stage_mem  [0:16383];
    reg [255:0] bundle_mem [0:4095];
    reg [255:0] in_pool    [0:81919];
    reg [31:0]  job_cfg    [0:255];

    integer ji, njobs, j_mod, j_snode, j_fid, j_wrow, j_wpar, j_rst, j_inb, j_ioff;
    integer i, bi, cyc, only_job, executed_jobs;
    integer job_reads, job_read_beats, job_read_stalls, job_read_no_beat, job_writes;
    reg latency_only;
    string  rname;

    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir) || !$value$plusargs("DUMPDIR=%s", dumpdir)) begin
            $display("TB_P10_ENGINE_GOLDEN: FAIL missing +VECDIR / +DUMPDIR");
            $fatal(1);
        end
        if (!$value$plusargs("ONLYJOB=%d", only_job)) only_job = -1;
        latency_only = $test$plusargs("LATENCY_ONLY");
        executed_jobs = 0;

        for (i = 0; i < MEM_BEATS; i = i + 1) mem[i] = 256'd0;
        for (i = 0; i < 16384; i = i + 1) stage_mem[i] = 256'd0;
        for (i = 0; i < 4096; i = i + 1)  bundle_mem[i] = 256'd0;
        for (i = 0; i < 81920; i = i + 1) in_pool[i] = 256'd0;

        $readmemh({vecdir, "/desc.hex"}, desc_mem);
        $readmemh({vecdir, "/param.hex"}, param_mem);
        $readmemh({vecdir, "/stage.hex256"}, stage_mem);
        $readmemh({vecdir, "/bundle.hex256"}, bundle_mem);
        $readmemh({vecdir, "/all_inputs.hex256"}, in_pool);
        $readmemh({vecdir, "/node_info.hex"}, node_info);
        $readmemh({vecdir, "/job_cfg.hex"}, job_cfg);

        // Place stage @ 0x1020_0000 and bundle @ 0x1028_0000 into unified mem
        for (i = 0; i < 16384; i = i + 1)
            mem[((WSTAGE_BASE - HEAP_BASE) >> 5) + i] = stage_mem[i];
        for (i = 0; i < 4096; i = i + 1)
            mem[((RECORD_BASE - HEAP_BASE) >> 5) + i] = bundle_mem[i];

        rst_n = 1'b0;
        repeat (20) @(posedge clk);
        rst_n = 1'b1;
        repeat (10) @(posedge clk);

        for (i = 0; i < 84; i = i + 1) begin
            host_load(1'b0, i[6:0], desc_mem[i]);
            host_load(1'b1, i[6:0], param_mem[i]);
        end
        repeat (5) @(posedge clk);
        apb_write(12'h004, 32'h0000_0001); // ENABLE
        apb_write(12'h028, 32'd1048576);    // WATCHDOG generous for long node
        wait_quiescent;

        njobs = job_cfg[0];
        for (ji = 0; ji < njobs; ji = ji + 1) begin
            j_mod   = job_cfg[1 + ji*8 + 0];
            j_snode = job_cfg[1 + ji*8 + 1];
            j_fid   = job_cfg[1 + ji*8 + 2];
            j_wrow  = job_cfg[1 + ji*8 + 3];
            j_wpar  = job_cfg[1 + ji*8 + 4];
            j_rst   = job_cfg[1 + ji*8 + 5];
            j_inb   = job_cfg[1 + ji*8 + 6];
            j_ioff  = job_cfg[1 + ji*8 + 7];

            if (only_job < 0 || only_job == ji) begin
                if (j_rst != 0) soft_reset;

                // Load model input to HEAP page 0
                for (bi = 0; bi < j_inb; bi = bi + 1)
                    mem[bi] = in_pool[j_ioff + bi];

                cur_job_id = ji;
                rname = $sformatf("%0s/job_%0d_ring.txt", dumpdir, ji);
                ring_fd = $fopen(rname, "w");
                ring_log_en = 1'b1;
                dump_en = !latency_only;

                apb_write(12'h090, j_wrow[31:0]);
                apb_write(12'h094, j_wpar[31:0]);
                apb_write(12'h010, {j_fid[15:0], 6'd0, j_mod[1:0], j_snode[7:0]});
                apb_write(12'h014, 32'h200 + ji);

                cyc = 0;
                while (!busy && cyc < 100) begin @(posedge clk); cyc = cyc + 1; end
                if (!busy) $fatal(1, "job %0d never entered busy; fault_info=%h", ji, fault_info);
                cyc = 0;
                while (busy && cyc < JOB_LIMIT) begin @(posedge clk); cyc = cyc + 1; end
                job_reads = rd_reqs;
                job_read_beats = rd_beats;
                job_read_stalls = rd_stalls;
                job_read_no_beat = rd_no_beat;
                job_writes = wr_beats;
                repeat (4) @(posedge clk);

                dump_en = 1'b0;
                ring_log_en = 1'b0;
                $fclose(ring_fd);
                ring_fd = 0;

                if (cyc >= JOB_LIMIT || fault_info != 15'd0) begin
                    $display("TB_P10_ENGINE_GOLDEN: FAIL job=%0d model=%0d cyc=%0d fault_info=0x%04x cur_node=%0d nc_fault=%b%02x lif_fault=%b%02x",
                             ji, j_mod, cyc, fault_info, cur_node,
                             u_dut.nc_fault_raw_nc, u_dut.nc_fault_code_nc,
                             u_dut.nc_fault_raw_lif, u_dut.nc_fault_code_lif);
                    $fatal(1);
                end
                $display("TB_P10_ENGINE_GOLDEN: job=%0d model=%0d start=%0d fid=%0d cyc=%0d DONE",
                         ji, j_mod, j_snode, j_fid, cyc);
                if (latency_only)
                    $display("ENGINE_LATENCY job=%0d model=%0d fid=%0d cyc=%0d clock_ns=%0d completed_nodes=%0d rreq=%0d rbeat=%0d rreq_stall=%0d wbeat=%0d rd_pending_no_valid=%0d pipelined_reads=%0d",
                             ji, j_mod, j_fid, cyc, CLK_NS, $countones(score_done),
                             job_reads, job_read_beats, job_read_stalls, job_writes, job_read_no_beat,
                             PIPELINED_READS);
                executed_jobs = executed_jobs + 1;
            end
        end

        if (executed_jobs == 0) $fatal(1, "no jobs selected");
        if (latency_only)
            $display("ENGINE_LATENCY: COMPLETE synthetic_jobs=%0d", executed_jobs);
        else
            $display("TB_P10_ENGINE_GOLDEN: PASS jobs=%0d", executed_jobs);
        $finish;
    end
endmodule
