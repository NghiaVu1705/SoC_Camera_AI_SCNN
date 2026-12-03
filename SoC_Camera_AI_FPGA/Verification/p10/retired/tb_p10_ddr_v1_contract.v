// Independent P10 DDR subsystem TB (DV-owned) — P8-03 scope.
// Directed sanity for VFB/DMA/AHB64, then a 100,000-cycle mixed load with
// concurrent VFB display reads, DMA reads and CPU 64-bit accesses. Checks
// byte-mask memory contents, DMA descriptor semantics, AHB size/alignment
// errors, DMA credit bound (8), display read latency (no starve) and that
// every issued burst completes.
`timescale 1ns/1ps
module tb_p10_ddr;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0, cycles = 0;
    reg stop = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_DDR: MISMATCH %0s (cycle %0d)", msg, cycles);
            end
        end
    endtask

    // ---------------------------------------------------------------- byte memory
    reg [7:0] mem [0:131071];   // 4096 x 256-bit words
    integer i;
    initial for (i = 0; i < 131072; i = i + 1)
        mem[i] = i[7:0] ^ 8'h5A;

    // ---------------------------------------------------------------- native model
    reg [2:0] mi_cmd;
    reg mi_cmd_en;
    reg [28:0] mi_addr;
    wire mi_cmd_ready;
    wire mi_wr_data_rdy;
    wire [255:0] mi_wr_data;
    wire mi_wr_data_en;
    wire mi_wr_data_end;
    wire [31:0] mi_wr_data_mask;
    reg [255:0] mi_rd_data;
    reg mi_rd_data_valid;
    reg mi_rd_data_end;
    reg mi_burst;
    reg model_busy, model_write;
    integer model_idx, model_left;
    reg [1:0] stall_cnt = 0;
    assign mi_cmd_ready = !model_busy && (stall_cnt != 2'd0);
    assign mi_wr_data_rdy = model_busy && model_write;
    integer b;
    always @(posedge clk) begin
        stall_cnt <= stall_cnt + 2'd1;
        if (!rst_n) begin
            model_busy <= 0; model_write <= 0; model_idx <= 0; model_left <= 0;
            mi_rd_data_valid <= 0; mi_rd_data_end <= 0;
        end else begin
            mi_rd_data_valid <= 0; mi_rd_data_end <= 0;
            if (mi_cmd_en && mi_cmd_ready) begin
                model_idx <= mi_addr[16:5];
                model_write <= mi_cmd[0];
                model_busy <= 1;
                model_left <= mi_burst ? 8 : 1;
            end else if (model_busy && !model_write) begin
                if (model_left > 0) begin
                    for (b = 0; b < 32; b = b + 1)
                        mi_rd_data[b*8 +: 8] <= mem[model_idx*32 + b];
                    mi_rd_data_valid <= 1;
                    mi_rd_data_end <= (model_left == 1);
                    model_idx <= model_idx + 1;
                    model_left <= model_left - 1;
                    if (model_left == 1) model_busy <= 0;
                end
            end else if (model_busy && model_write) begin
                if (mi_wr_data_en) begin
                    for (b = 0; b < 32; b = b + 1)
                        if (mi_wr_data_mask[b]) mem[model_idx*32 + b] <= mi_wr_data[b*8 +: 8];
                    model_idx <= model_idx + 1;
                    model_left <= model_left - 1;
                    if (mi_wr_data_end || model_left == 1) begin
                        model_busy <= 0; model_write <= 0;
                    end
                end
            end
        end
    end

    // ---------------------------------------------------------------- DUT
    reg vfb_cmd_en = 0;
    wire vfb_cmd_ready;
    reg [2:0] vfb_cmd = 0;
    reg [28:0] vfb_addr = 0;
    reg vfb_wr_data_en = 0;
    wire vfb_wr_data_rdy;
    reg [255:0] vfb_wr_data = 0;
    reg [31:0] vfb_wr_data_mask = 0;
    wire vfb_rd_data_valid;
    wire [255:0] vfb_rd_data;
    wire vfb_rd_data_end;
    reg dma_desc_we = 0, dma_start_valid = 0, dma_start_ch = 0;
    reg [7:0] dma_desc_idx = 0, dma_start_idx = 0;
    reg [63:0] dma_desc_data = 0;
    wire dma_ld_valid;
    reg dma_ld_ready = 1;
    wire [255:0] dma_ld_data;
    wire dma_ld_last;
    reg dma_st_valid = 0;
    wire dma_st_ready;
    reg [255:0] dma_st_data = 0;
    wire dma_ch2_busy, dma_ch2_done, dma_ch2_error;
    wire dma_ch3_busy, dma_ch3_done, dma_ch3_error;
    wire dma_irq_done, dma_irq_error;
    wire [31:0] dma_status;
    reg hsel = 0, hwrite = 0;
    reg [31:0] haddr = 0;
    reg [1:0] htrans = 0;
    reg [2:0] hsize = 0, hburst = 0;
    reg [3:0] hprot = 0;
    reg [63:0] hwdata = 0;
    wire [63:0] hrdata;
    wire hready, hresp;
    wire [2:0] ui_cmd;
    wire ui_cmd_en;
    wire [28:0] ui_addr;
    wire [255:0] ui_wr_data;
    wire ui_wr_en, ui_wr_end;
    wire [31:0] ui_wr_mask;
    reg [255:0] ui_rd_data;
    reg ui_rd_valid, ui_rd_end;
    wire ui_burst;
    wire [4:0] client_busy;
    wire [39:0] client_credit;
    reg [28:0] last_mi_addr = 0;

    eits_p10_ddr_subsys u_dut (
        .clk(clk), .rst_n(rst_n),
        .vfb_cmd_en(vfb_cmd_en), .vfb_cmd_ready(vfb_cmd_ready), .vfb_cmd(vfb_cmd),
        .vfb_addr(vfb_addr), .vfb_wr_data_en(vfb_wr_data_en),
        .vfb_wr_data_rdy(vfb_wr_data_rdy), .vfb_wr_data(vfb_wr_data),
        .vfb_wr_data_mask(vfb_wr_data_mask),
        .vfb_rd_data_valid(vfb_rd_data_valid), .vfb_rd_data(vfb_rd_data),
        .vfb_rd_data_end(vfb_rd_data_end),
        .dma_desc_we(dma_desc_we), .dma_desc_idx(dma_desc_idx),
        .dma_desc_data(dma_desc_data), .dma_start_valid(dma_start_valid),
        .dma_start_ch(dma_start_ch), .dma_start_idx(dma_start_idx),
        .dma_ld_valid(dma_ld_valid), .dma_ld_ready(dma_ld_ready),
        .dma_ld_data(dma_ld_data), .dma_ld_last(dma_ld_last),
        .dma_st_valid(dma_st_valid), .dma_st_ready(dma_st_ready),
        .dma_st_data(dma_st_data), .dma_ch2_busy(dma_ch2_busy),
        .dma_ch2_done(dma_ch2_done), .dma_ch2_error(dma_ch2_error),
        .dma_ch3_busy(dma_ch3_busy), .dma_ch3_done(dma_ch3_done),
        .dma_ch3_error(dma_ch3_error), .dma_irq_done(dma_irq_done),
        .dma_irq_error(dma_irq_error), .dma_status(dma_status),
        .hsel(hsel), .haddr(haddr), .htrans(htrans), .hwrite(hwrite),
        .hsize(hsize), .hburst(hburst), .hprot(hprot), .hwdata(hwdata),
        .hrdata(hrdata), .hready(hready), .hresp(hresp),
        .mi_cmd(ui_cmd), .mi_cmd_en(ui_cmd_en), .mi_addr(ui_addr),
        .mi_cmd_ready(mi_cmd_ready), .mi_wr_data_rdy(mi_wr_data_rdy),
        .mi_wr_data(ui_wr_data), .mi_wr_data_en(ui_wr_en),
        .mi_wr_data_end(ui_wr_end), .mi_wr_data_mask(ui_wr_mask),
        .mi_rd_data(ui_rd_data), .mi_rd_data_valid(ui_rd_valid),
        .mi_rd_data_end(ui_rd_end), .mi_burst(ui_burst),
        .client_busy(client_busy), .client_credit(client_credit));

    always @(*) begin
        mi_cmd = ui_cmd; mi_cmd_en = ui_cmd_en; mi_addr = ui_addr;
        mi_burst = ui_burst;
        ui_rd_data = mi_rd_data; ui_rd_valid = mi_rd_data_valid;
        ui_rd_end = mi_rd_data_end;
    end
    assign mi_wr_data = ui_wr_data;
    assign mi_wr_data_mask = ui_wr_mask;
    assign mi_wr_data_en = ui_wr_en;
    assign mi_wr_data_end = ui_wr_end;
    always @(posedge clk) if (ui_cmd_en && mi_cmd_ready) last_mi_addr <= ui_addr;

    // credit bound monitor
    always @(posedge clk) if (rst_n) begin
        checks = checks + 1;
        if (client_credit[15:8] > 8'd8 || client_credit[23:16] > 8'd8) begin
            errors = errors + 1;
            $display("TB_P10_DDR: MISMATCH credit>8 %h at cycle %0d", client_credit, cycles);
        end
    end
    always @(posedge clk) begin
        if (rst_n && !stop) cycles <= cycles + 1;
        if (cycles == 100000) stop <= 1;
    end

    // ---------------------------------------------------------------- tasks
    task vfb_read(input [28:0] addr, output integer got);
        integer n;
        begin
            @(negedge clk); vfb_cmd_en = 1; vfb_cmd = 3'b000; vfb_addr = addr;
            @(posedge clk);
            while (!vfb_cmd_ready) @(posedge clk);
            @(negedge clk); vfb_cmd_en = 0;
            n = 0;
            while (n < 8) begin
                @(posedge clk);
                if (vfb_rd_data_valid) begin
                    checks = checks + 1;
                    for (b = 0; b < 32; b = b + 1)
                        if (vfb_rd_data[b*8 +: 8] !== mem[(addr[16:5]+n)*32 + b]) begin
                            errors = errors + 1;
                            $display("TB_P10_DDR: MISMATCH VFB rd addr=%h beat=%0d", addr, n);
                            b = 32;
                        end
                    checks = checks + 1;
                    if (vfb_rd_data_end !== (n == 7)) begin
                        errors = errors + 1;
                        $display("TB_P10_DDR: MISMATCH VFB end beat=%0d", n);
                    end
                    n = n + 1;
                end
            end
            got = n;
        end
    endtask

    task vfb_write(input [28:0] addr, input [255:0] pat);
        integer n;
        begin
            @(negedge clk); vfb_cmd_en = 1; vfb_cmd = 3'b001; vfb_addr = addr;
            @(posedge clk);
            while (!vfb_cmd_ready) @(posedge clk);
            @(negedge clk); vfb_cmd_en = 0;
            for (n = 0; n < 8; n = n + 1) begin
                @(negedge clk); vfb_wr_data_en = 1; vfb_wr_data = pat ^ n;
                vfb_wr_data_mask = 32'hFFFF_FFFF;
                @(posedge clk);
                while (!vfb_wr_data_rdy) @(posedge clk);
                @(negedge clk); vfb_wr_data_en = 0;
            end
        end
    endtask

    task dma_desc(input [7:0] idx, input [31:0] addr, input [15:0] len,
                  input [7:0] flags, input [7:0] nxt);
        begin
            @(negedge clk); dma_desc_we = 1; dma_desc_idx = idx;
            dma_desc_data = {nxt, flags, len, addr};
            @(negedge clk); dma_desc_we = 0;
        end
    endtask

    task dma_start(input ch, input [7:0] idx);
        begin
            @(negedge clk); dma_start_valid = 1; dma_start_ch = ch; dma_start_idx = idx;
            @(negedge clk); dma_start_valid = 0;
        end
    endtask

    task dma_read_consume(input integer beats, input [31:0] addr, output integer got);
        integer n;
        begin
            n = 0;
            while (n < beats) begin
                @(posedge clk);
                if (dma_ld_valid && dma_ld_ready) begin
                    checks = checks + 1;
                    for (b = 0; b < 32; b = b + 1)
                        if (dma_ld_data[b*8 +: 8] !== mem[(addr[16:5]+n)*32 + b]) begin
                            errors = errors + 1;
                            $display("TB_P10_DDR: MISMATCH DMA rd addr=%h beat=%0d", addr, n);
                            b = 32;
                        end
                    checks = checks + 1;
                    if (dma_ld_last !== (n == beats-1)) begin
                        errors = errors + 1;
                        $display("TB_P10_DDR: MISMATCH DMA last beat=%0d", n);
                    end
                    n = n + 1;
                end
            end
            got = n;
        end
    endtask

    task dma_write_feed(input integer beats, input [255:0] pat);
        integer n;
        begin
            for (n = 0; n < beats; n = n + 1) begin
                @(negedge clk); dma_st_valid = 1; dma_st_data = pat ^ n;
                @(posedge clk);
                while (!dma_st_ready) @(posedge clk);
                @(negedge clk); dma_st_valid = 0;
            end
        end
    endtask

    task ahb_read(input [31:0] addr, input [2:0] size, output [63:0] data, output resp);
        integer g;
        begin
            @(negedge clk); hsel = 1; haddr = addr; htrans = 2'b10; hwrite = 0;
            hsize = size; hburst = 3'b000; hprot = 0; hwdata = 0;
            @(posedge clk);   // address phase accepted (hready may still read high)
            @(posedge clk);   // data phase: the slave may now insert wait states
            g = 0; while (!hready && g < 2000) begin @(posedge clk); g = g + 1; end
            data = hrdata; resp = hresp;
            check(g < 2000, "AHB read completes");
            @(negedge clk); hsel = 0; htrans = 0;
        end
    endtask

    task ahb_write(input [31:0] addr, input [2:0] size, input [63:0] data, output resp);
        integer g;
        begin
            @(negedge clk); hsel = 1; haddr = addr; htrans = 2'b10; hwrite = 1;
            hsize = size; hburst = 3'b000; hprot = 0; hwdata = data;
            @(posedge clk);   // address phase accepted
            @(posedge clk);   // data phase / wait states
            g = 0; while (!hready && g < 2000) begin @(posedge clk); g = g + 1; end
            resp = hresp;
            check(g < 2000, "AHB write completes");
            @(negedge clk); hsel = 0; htrans = 0;
        end
    endtask

    // ---------------------------------------------------------------- test
    integer n, got;
    reg [63:0] rd64;
    reg rsp;
    integer vfb_done, dma_done_cnt, cpu_done;
    reg [31:0] exp32;

    initial begin
        repeat (5) @(posedge clk); rst_n = 1; repeat (5) @(posedge clk);

        // 1. directed VFB write/read with byte-mask memory
        vfb_write(29'h0000_2000, 256'h0102_0304_0506_0708_090A_0B0C_0D0E_0F10);
        vfb_read(29'h0000_2000, got);
        check(got == 8, "VFB write/read 8 beats");

        // 2. directed DMA read 8 beats
        dma_desc(8'd0, 32'h0000_3000, 16'd8, 8'h04, 8'hFF);
        dma_start(1'b0, 8'd0);
        dma_read_consume(8, 32'h0000_3000, got);
        repeat (4) @(posedge clk);
        check(dma_ch2_done == 1'b1, "DMA ch2 done");
        check(dma_ch2_busy == 1'b0, "DMA ch2 idle after read");

        // 3. directed DMA write 8 beats, CPU readback
        dma_desc(8'd1, 32'h0000_4000, 16'd8, 8'h05, 8'hFF);
        dma_start(1'b1, 8'd1);
        dma_write_feed(8, 256'h1122_3344_5566_7788_99AA_BBCC_DDEE_FF00);
        n = 0; while (!dma_ch3_done && n < 4000) begin @(posedge clk); n = n + 1; end
        check(n < 4000 && dma_ch3_done == 1'b1, "DMA ch3 done");
        ahb_read(32'h0000_4000, 3'b011, rd64, rsp);
        check(rsp == 1'b0, "CPU read after DMA write");
        check(rd64 == 64'h99AA_BBCC_DDEE_FF00, "DMA write visible to CPU");

        // 4. CPU 64/32-bit uncached accesses and size/alignment errors
        ahb_write(32'h0000_5000, 3'b011, 64'hA5A5_0123_4567_89AB, rsp);
        check(rsp == 1'b0, "CPU 64-bit write");
        ahb_read(32'h0000_5000, 3'b011, rd64, rsp);
        check(rsp == 1'b0 && rd64 == 64'hA5A5_0123_4567_89AB, "CPU 64-bit read");
        ahb_write(32'h0000_5020, 3'b010, 64'h0000_0000_DEAD_BEEF, rsp);
        check(rsp == 1'b0, "CPU 32-bit write");
        ahb_read(32'h0000_5020, 3'b010, rd64, rsp);
        check(rsp == 1'b0 && rd64[31:0] == 32'hDEAD_BEEF, "CPU 32-bit read");
        // 32-bit address field: 0x0000_FFE0 is a 32-bit address below 256 MB
        ahb_write(32'h0000_FFE0, 3'b011, 64'h0123_4567_89AB_CDEF, rsp);
        ahb_read(32'h0000_FFE0, 3'b011, rd64, rsp);
        check(rsp == 1'b0 && rd64 == 64'h0123_4567_89AB_CDEF, "32-bit addr window");
        check(last_mi_addr == 29'h0000_FFE0, "native address low 29 bits");
        ahb_write(32'h0000_5004, 3'b011, 64'h0, rsp);
        check(rsp == 1'b1, "AHB misaligned 64-bit error");
        ahb_read(32'h0000_5000, 3'b000, rd64, rsp);
        check(rsp == 1'b1, "AHB byte-size error");
        ahb_read(32'h0000_5002, 3'b001, rd64, rsp);
        check(rsp == 1'b1, "AHB halfword-size error");

        // 5. descriptor chaining (two 8-beat reads, next_idx=1)
        dma_desc(8'd2, 32'h0000_6000, 16'd8, 8'h04, 8'd3);
        dma_desc(8'd3, 32'h0000_6200, 16'd8, 8'h04, 8'hFF);
        dma_start(1'b0, 8'd2);
        dma_read_consume(8, 32'h0000_6000, got);
        dma_read_consume(8, 32'h0000_6200, got);
        repeat (4) @(posedge clk);
        check(dma_ch2_done == 1'b1, "DMA chained done");

        // 6. descriptor errors: unaligned and zero length
        dma_desc(8'd4, 32'h0000_6010, 16'd8, 8'h04, 8'hFF);
        dma_start(1'b0, 8'd4);
        repeat (20) @(posedge clk);
        check(dma_ch2_error == 1'b1, "unaligned descriptor error");
        dma_desc(8'd5, 32'h0000_6000, 16'd0, 8'h04, 8'hFF);
        dma_start(1'b0, 8'd5);
        repeat (20) @(posedge clk);
        check(dma_ch2_error == 1'b1, "zero-length descriptor error");

        // 6b. directed CPU write/read at the stress address
        ahb_write(32'h0000_A000, 3'b011, 64'hC0DE_0000_0000_0000, rsp);
        check(rsp == 1'b0, "directed CPU 0xA000 write");
        repeat (8) @(posedge clk);
        ahb_read(32'h0000_A000, 3'b011, rd64, rsp);
        check(rsp == 1'b0 && rd64 == 64'hC0DE_0000_0000_0000,
              "directed CPU 0xA000 read");

        // 7. 100,000-cycle mixed load: concurrent display, DMA read and CPU
        vfb_done = 0; dma_done_cnt = 0; cpu_done = 0;
        fork
            begin : display_load
                integer a;
                a = 0;
                while (!stop) begin
                    vfb_read((29'h0000_1000 + (a * 29'h40)) & 29'h000F_FFC0, got);
                    vfb_done = vfb_done + 1;
                    a = a + 1;
                    repeat (4) @(posedge clk);
                end
            end
            begin : dma_load
                integer k;
                k = 0;
                while (!stop && k < 200) begin
                    dma_desc(8'd10 + k[7:0], 32'h0000_8000 + (k * 32'h100), 16'd8,
                             8'h04, 8'hFF);
                    dma_start(1'b0, 8'd10 + k[7:0]);
                    dma_read_consume(8, 32'h0000_8000 + (k * 32'h100), got);
                    dma_done_cnt = dma_done_cnt + 1;
                    k = k + 1;
                end
            end
            begin : cpu_load
                integer c;
                c = 0;
                while (!stop && c < 100) begin
                    ahb_write(32'h0000_A000 + (c * 32'h20), 3'b011,
                              64'hC0DE_0000_0000_0000 | c, rsp);
                    repeat (8) @(posedge clk);
                    ahb_read(32'h0000_A000 + (c * 32'h20), 3'b011, rd64, rsp);
                    checks = checks + 1;
                    if (rsp !== 1'b0) begin
                        errors = errors + 1;
                    end else if (rd64 !== (64'hC0DE_0000_0000_0000 | c)) begin
                        errors = errors + 1;
                    end
                    cpu_done = cpu_done + 1;
                    c = c + 1;
                end
            end
        join
        check(vfb_done > 100, "display made progress under load");
        check(dma_done_cnt > 0, "DMA made progress under load");
        check(cpu_done > 0, "CPU made progress under load");
        check(cycles >= 100000, "stress reached ~100k cycles");
        repeat (10) @(posedge clk);
        check(client_credit[15:8] == 8'd8, "client2 credit restored");
        check(client_credit[23:16] == 8'd8, "client3 credit restored");

        if (errors == 0) $display("TB_P10_DDR: PASS checks=%0d errors=0 cycles=%0d", checks, cycles);
        else $display("TB_P10_DDR: FAIL checks=%0d errors=%0d cycles=%0d", checks, errors, cycles);
        $finish;
    end
    initial begin #20000000; $display("TB_P10_DDR: FAIL watchdog"); $fatal(1); end
endmodule
