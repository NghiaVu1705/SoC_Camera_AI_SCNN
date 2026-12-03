`timescale 1ns/1ps
module tb_eits_p10_async_fifo;
    reg wclk = 0, rclk = 0, wrst_n = 0, rrst_n = 0;
    always #5 wclk = ~wclk;
    always #7 rclk = ~rclk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            // an X/Z condition is a failure, never a silent pass
            if (cond !== 1'b1) begin errors = errors + 1; $display("FAIL: %0s t=%0t", msg, $time); end
        end
    endtask

    reg wr_valid, rd_ready;
    wire wr_ready, rd_valid;
    reg [255:0] wr_data;
    wire [255:0] rd_data;

    eits_p10_async_fifo #(.WIDTH(256), .AW(9), .DEPTH(512)) u_dut (
        .wclk(wclk), .wrst_n(wrst_n), .wr_valid(wr_valid), .wr_ready(wr_ready),
        .wr_data(wr_data),
        .rclk(rclk), .rrst_n(rrst_n), .rd_valid(rd_valid), .rd_ready(rd_ready),
        .rd_data(rd_data)
    );

    integer i;
    integer wi, ri;
    integer ro;
    reg [255:0] exp;

    // one write / one checked read, driven on the clock edges like the loops of the main sequence
    task wr_word(input [255:0] d);
        begin
            @(negedge wclk); wr_valid = 1; wr_data = d;
            @(posedge wclk); while (!wr_ready) @(posedge wclk);
            @(negedge wclk); wr_valid = 0;
        end
    endtask

    task rd_word_check(input [255:0] d, input [1023:0] msg);
        begin
            @(posedge rclk); while (!rd_valid) @(posedge rclk);
            #1 check(rd_data == d, msg);
            @(negedge rclk); rd_ready = 1;
            @(posedge rclk);
            @(negedge rclk); rd_ready = 0;
        end
    endtask

    initial begin
        wr_valid = 0; wr_data = 0; rd_ready = 0;
        repeat (4) @(posedge wclk); wrst_n = 1;
        repeat (4) @(posedge rclk); rrst_n = 1;
        repeat (8) @(posedge wclk);

        // fill and read 512 entries
        for (i = 0; i < 512; i = i + 1) begin
            @(negedge wclk); wr_valid = 1; wr_data = i;
            @(posedge wclk); while (!wr_ready) @(posedge wclk);
            @(negedge wclk); wr_valid = 0;
        end
        repeat (20) @(posedge wclk);
        check(wr_ready == 1'b0, "full after 512 writes");
        // overflow attempt: a producer that ignores wr_ready must neither overwrite nor add a word (the
        // 512 words are read back in order below)
        @(negedge wclk); wr_valid = 1; wr_data = 256'hDEAD_0000;
        repeat (6) @(posedge wclk);
        @(negedge wclk); wr_valid = 0;
        repeat (4) @(posedge wclk);
        check(wr_ready == 1'b0, "still full after an overflow attempt");
        rd_ready = 0;
        for (i = 0; i < 512; i = i + 1) begin
            @(posedge rclk); while (!rd_valid) @(posedge rclk);
            #1 check(rd_data == i, "read order");
            @(negedge rclk); rd_ready = 1;
            @(posedge rclk);
            @(negedge rclk); rd_ready = 0;
        end
        repeat (20) @(posedge rclk);
        check(rd_valid == 1'b0, "empty after 512 reads");
        check(wr_ready == 1'b1, "write ready after drain");
        // underflow attempt: a consumer that ignores rd_valid must not move the read pointer (no phantom word)
        @(negedge rclk); rd_ready = 1;
        repeat (6) @(posedge rclk);
        @(negedge rclk); rd_ready = 0;
        repeat (4) @(posedge rclk);
        check(rd_valid == 1'b0, "still empty after an underflow attempt");
        rd_ready = 0;

        // concurrent traffic
        fork
            begin
                for (wi = 0; wi < 200; wi = wi + 1) begin
                    @(negedge wclk); wr_valid = 1; wr_data = 256'h1000 + wi;
                    @(posedge wclk); while (!wr_ready) @(posedge wclk);
                    @(negedge wclk); wr_valid = 0;
                end
            end
            begin
                for (ri = 0; ri < 200; ri = ri + 1) begin
                    @(posedge rclk); while (!rd_valid) @(posedge rclk);
                    #1 check(rd_data == 256'h1000 + ri, "concurrent read order");
                    @(negedge rclk); rd_ready = 1;
                    @(posedge rclk);
                    @(negedge rclk); rd_ready = 0;
                end
            end
        join

        repeat (10) @(posedge rclk);

        // reset contract (F-FIFO-01, see the header of the RTL): both domains are reset while the FIFO holds
        // words (pointers non-zero), released in either order; afterwards the FIFO is empty, writable and
        // carries new words in order.  A reset of one domain alone is outside the contract and not tested.
        for (ro = 0; ro < 2; ro = ro + 1) begin
            for (i = 0; i < 37; i = i + 1) wr_word(256'h5000 + i);
            repeat (10) @(posedge rclk);
            check(rd_valid == 1'b1, "words are visible before the reset");
            wr_valid = 0; rd_ready = 0;
            @(negedge wclk); wrst_n = 0;
            @(negedge rclk); rrst_n = 0;
            repeat (4) @(posedge wclk);
            repeat (4) @(posedge rclk);
            if (ro == 0) begin                        // write domain released first
                @(negedge wclk); wrst_n = 1;
                repeat (3) @(posedge rclk);
                @(negedge rclk); rrst_n = 1;
            end else begin                            // read domain released first
                @(negedge rclk); rrst_n = 1;
                repeat (3) @(posedge wclk);
                @(negedge wclk); wrst_n = 1;
            end
            repeat (12) @(posedge wclk);
            repeat (12) @(posedge rclk);
            check(rd_valid == 1'b0, "empty after the reset of both domains");
            check(wr_ready == 1'b1, "writable after the reset of both domains");
            for (i = 0; i < 20; i = i + 1) wr_word(256'h7000 + 256 * ro + i);
            for (i = 0; i < 20; i = i + 1) rd_word_check(256'h7000 + 256 * ro + i, "word order after the reset");
            repeat (20) @(posedge rclk);
            check(rd_valid == 1'b0, "empty again after the words are read");
            check(wr_ready == 1'b1, "writable again after the words are read");
        end

        $display("TB_P10_AFIFO: %0s checks=%0d errors=%0d",
                 (errors == 0) ? "PASS" : "FAIL", checks, errors);
        if (errors != 0) $fatal(1, "TB_P10_AFIFO: %0d check(s) failed", errors);
        $finish;
    end
    initial begin
        #2_000_000;
        $display("TB_P10_AFIFO: FAIL timeout");
        $fatal(1, "TB_P10_AFIFO: global timeout");
    end
endmodule
