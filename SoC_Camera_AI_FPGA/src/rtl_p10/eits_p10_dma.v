// eits_p10_dma - descriptor-driven engine DMA (WDMA/SDMA and ODMA), P8-03d/e.
//
// Descriptor format (64 bit, Spec D.6):
//   [31:0]  addr      byte address, 32-byte aligned
//   [47:32] len       256-bit beats, non-zero
//   [55:48] flags     bit0 0=read/1=write, bit1 last, bit2 irq,
//                     bit3 weight/source, bit4 output, bit5 cpu
//   [63:56] next_idx  next descriptor index, 0xFF = end
//
// Channel 0 (arbiter client 2) is the read side and streams beats to `ld_*`;
// channel 1 (arbiter client 3) is the write side and consumes `st_*`.  The
// 256 x 64 bit descriptor table is loaded through the host port; `next_idx`
// walks it without CPU intervention.  Semantics of busy/done/error/irq and the
// dma_status layout are unchanged.
//
// Throughput: requests of up to 8 beats are issued back to back (the arbiter
// accepts a new one as soon as its queue slot is free), so many requests and
// up to the arbiter response-FIFO depth of beats are in flight.  Read data is
// taken from the arbiter with a ready handshake (back-pressure = the 8-beat
// `ld` FIFO is full); write data is released to the arbiter beat by beat as the
// `st` FIFO provides it.  Both stream FIFOs are 8-beat first-word-fall-through
// FIFOs in distributed RAM (no BSRAM); the only BSRAM of this module is the
// descriptor table (256 x 64 = 2 blocks).
//
// Tags: req2_tag / req3_tag = {2'b0, generation[3:0], 1'b0, final} (read) or
// {2'b0, generation[3:0], 2'b00} (write), where `generation` changes with every
// activated descriptor of the channel and `final` marks the last request of a
// read descriptor.  Beats / completions of an earlier, aborted descriptor carry
// another generation and are drained and ignored, so a timeout never corrupts the
// next descriptor; the 4-bit field keeps the stale beats of the previous
// descriptors apart from the current one.
//
// A descriptor that makes no progress for TIMEOUT cycles while the DMA is
// waiting on memory (not on its own stream consumer / producer) raises the
// channel error.  After a WRITE channel error the arbiter client 3 may hold a
// partially delivered request: recover with a subsystem reset.
module eits_p10_dma #(
    parameter [15:0] TIMEOUT = 16'd4096
) (
    input  wire         clk,
    input  wire         rst_n,

    // descriptor table host load
    input  wire         desc_we,
    input  wire [7:0]   desc_idx,
    input  wire [63:0]  desc_data,

    // channel start
    input  wire         start_valid,
    input  wire         start_ch,
    input  wire [7:0]   start_idx,

    // read stream to the engine (channel 0)
    output wire         ld_valid,
    input  wire         ld_ready,
    output wire [255:0] ld_data,
    output wire         ld_last,

    // write stream from the engine (channel 1)
    input  wire         st_valid,
    output wire         st_ready,
    input  wire [255:0] st_data,

    // arbiter client 2 (read)
    output wire         req2_valid,
    input  wire         req2_ready,
    output wire         req2_write,
    output wire [31:0]  req2_addr,
    output wire [7:0]   req2_beats,
    output wire [7:0]   req2_tag,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire         rsp_done2,
    /* verilator lint_on UNUSEDSIGNAL */

    // arbiter client 3 (write)
    output wire         req3_valid,
    input  wire         req3_ready,
    output wire         req3_write,
    output wire [31:0]  req3_addr,
    output wire [7:0]   req3_beats,
    output wire [7:0]   req3_tag,
    input  wire         rsp_done3,
    input  wire [7:0]   rsp_tag3,

    // arbiter read data (client 2) / write data (client 3, wmask3 = byte enable)
    input  wire         rdata2_valid,
    output wire         rdata2_ready,
    input  wire [255:0] rdata2,
    input  wire         rdata2_last,
    input  wire [7:0]   rdata2_tag,
    input  wire         wdata3_ready,
    output wire         wdata3_valid,
    output wire [255:0] wdata3,
    output wire [31:0]  wmask3,

    // status / IRQ
    output wire         ch2_busy,
    output wire         ch2_done,
    output wire         ch2_error,
    output wire         ch3_busy,
    output wire         ch3_done,
    output wire         ch3_error,
    output wire         irq_done,
    output wire         irq_error,
    output wire [31:0]  dma_status
);
    localparam [2:0] D_IDLE = 3'd0, D_LOAD = 3'd1, D_ACTIVE = 3'd2,
                     D_DONE = 3'd3, D_ERROR = 3'd4;

    (* syn_ramstyle = "block_ram" *)
    reg [63:0] desc_mem [0:255] /* synthesis syn_ramstyle="block_ram" */;
    reg [255:0] desc_written;

    // One independent descriptor fetch per channel: each channel owns its load
    // index, start pulse, fetched descriptor and valid flag, so the two channels
    // and their chained-next fetches never collide.
    reg         desc_start2, desc_start3;
    reg  [63:0] desc_q2, desc_q3;
    reg         desc_qv2, desc_qv3;
    reg  [7:0]  load_idx2, load_idx3;

    reg  [2:0]  ch2_state, ch3_state;
    /* verilator lint_off UNUSEDSIGNAL */
    reg  [7:0]  ch2_flags, ch3_flags;
    /* verilator lint_on UNUSEDSIGNAL */
    reg  [7:0]  ch2_next, ch3_next;
    reg         ch2_last, ch3_last;
    reg         ch2_done_r, ch3_done_r;
    reg         ch2_error_r, ch3_error_r;
    reg         irq_done_r, irq_error_r;

    // read channel
    reg  [31:0] rq2_addr;           // next request address
    reg  [15:0] rq2_rem;            // beats still to request
    reg  [15:0] rx2_rem;            // beats still to receive for the active descriptor
    reg  [3:0]  gen2;
    reg  [15:0] timeout2;
    // write channel
    reg  [31:0] rq3_addr;
    reg  [15:0] rq3_rem;            // beats still to request
    reg  [15:0] wd3_rem;            // data beats still to hand to the arbiter
    reg  [15:0] wq3_out;            // requests of the active descriptor issued and not yet completed
    reg  [3:0]  gen3;
    reg  [15:0] timeout3;

    // ---------------------------------------------------------------- descriptor decode
    wire [31:0] q2_addr  = desc_q2[31:0];
    wire [15:0] q2_len   = desc_q2[47:32];
    wire [7:0]  q2_flags = desc_q2[55:48];
    wire [7:0]  q2_next  = desc_q2[63:56];
    wire        q2_ok = desc_written[load_idx2] && (q2_len != 16'd0) &&
                        (q2_addr[4:0] == 5'd0) && (q2_flags[0] == 1'b0);
    wire        q2_last = q2_flags[1] || (q2_next == 8'hFF);

    wire [31:0] q3_addr  = desc_q3[31:0];
    wire [15:0] q3_len   = desc_q3[47:32];
    wire [7:0]  q3_flags = desc_q3[55:48];
    wire [7:0]  q3_next  = desc_q3[63:56];
    wire        q3_ok = desc_written[load_idx3] && (q3_len != 16'd0) &&
                        (q3_addr[4:0] == 5'd0) && (q3_flags[0] == 1'b1);
    wire        q3_last = q3_flags[1] || (q3_next == 8'hFF);

    // ---------------------------------------------------------------- stream FIFOs (flip-flop arrays, contract MR-3)
    wire         ld_wr_ready;
    wire         ld_wr_en;
    wire [256:0] ld_rd_word;
    wire [3:0]   ld_level;
    wire         ld_rd_valid;

    wire         st_wr_ready, st_rd_valid, st_rd_ready;
    wire [255:0] st_rd_data;
    wire [3:0]   st_level;

    /* verilator lint_off PINCONNECTEMPTY */
    eits_p10_fifo #(.WIDTH(257), .AW(3), .DEPTH(8)) u_ld_fifo (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(ld_wr_en), .wr_ready(ld_wr_ready),
        .wr_data({rdata2_last & rdata2_tag[0], rdata2}),
        .rd_valid(ld_rd_valid), .rd_ready(ld_ready), .rd_data(ld_rd_word),
        .level(ld_level), .empty(), .full());

    eits_p10_fifo #(.WIDTH(256), .AW(3), .DEPTH(8)) u_st_fifo (
        .clk(clk), .rst_n(rst_n),
        .wr_valid(st_valid), .wr_ready(st_wr_ready), .wr_data(st_data),
        .rd_valid(st_rd_valid), .rd_ready(st_rd_ready), .rd_data(st_rd_data),
        .level(st_level), .empty(), .full());
    /* verilator lint_on PINCONNECTEMPTY */

    assign ld_valid = ld_rd_valid;
    assign ld_data  = ld_rd_word[255:0];
    assign ld_last  = ld_rd_word[256];
    assign st_ready = st_wr_ready;

    // ---------------------------------------------------------------- read channel
    wire       ch2_active = (ch2_state == D_ACTIVE);
    wire [7:0] rq2_n      = (rq2_rem > 16'd8) ? 8'd8 : rq2_rem[7:0];
    assign req2_valid = ch2_active && (rq2_rem != 16'd0);
    assign req2_write = 1'b0;
    assign req2_addr  = rq2_addr;
    assign req2_beats = rq2_n;
    assign req2_tag   = {2'd0, gen2, 1'b0, (rq2_rem <= 16'd8)};   // bit0: final request of the descriptor

    // beats of the active descriptor go into the ld FIFO; stale beats (aborted descriptor) are drained
    wire   gen2_ok      = (rdata2_tag[5:2] == gen2);
    wire   rd_accept    = ch2_active && gen2_ok;
    assign rdata2_ready = rd_accept ? ld_wr_ready : 1'b1;
    assign ld_wr_en     = rdata2_valid && rd_accept;
    wire   ld_push      = ld_wr_en && ld_wr_ready;
    wire   rx_last_beat = ld_push && (rx2_rem == 16'd1);
    wire   req2_acc     = req2_valid && req2_ready;

    // ---------------------------------------------------------------- write channel
    wire       ch3_active = (ch3_state == D_ACTIVE);
    wire [7:0] rq3_n      = (rq3_rem > 16'd8) ? 8'd8 : rq3_rem[7:0];
    assign req3_valid = ch3_active && (rq3_rem != 16'd0);
    assign req3_write = 1'b1;
    assign req3_addr  = rq3_addr;
    assign req3_beats = rq3_n;
    assign req3_tag   = {2'd0, gen3, 2'b00};

    assign wdata3_valid = st_rd_valid && ch3_active && (wd3_rem != 16'd0);
    assign wdata3       = st_rd_data;
    assign wmask3       = 32'hFFFF_FFFF;                      // full beat, byte enable 1 = write
    assign st_rd_ready  = wdata3_ready && ch3_active && (wd3_rem != 16'd0);
    wire   wd_take      = wdata3_valid && wdata3_ready;
    wire   req3_acc     = req3_valid && req3_ready;
    wire   cmpl3        = rsp_done3 && ch3_active && (rsp_tag3[5:2] == gen3);
    wire   wr_desc_done = ch3_active && (rq3_rem == 16'd0) && (wd3_rem == 16'd0) && (wq3_out == 16'd0);

    assign ch2_busy  = (ch2_state == D_LOAD) || (ch2_state == D_ACTIVE);
    assign ch2_done  = ch2_done_r;
    assign ch2_error = ch2_error_r;
    assign ch3_busy  = (ch3_state == D_LOAD) || (ch3_state == D_ACTIVE);
    assign ch3_done  = ch3_done_r;
    assign ch3_error = ch3_error_r;
    assign irq_done  = irq_done_r;
    assign irq_error = irq_error_r;

    assign dma_status = {10'd0, st_level, ld_level, 1'b0, ch3_state, 1'b0,
                         ch2_state, ch3_error_r, ch3_done_r, ch3_busy,
                         ch2_error_r, ch2_done_r, ch2_busy};

    // ---------------------------------------------------------------- host descriptor write
    always @(posedge clk) begin
        if (!rst_n) begin
            desc_written <= 256'd0;
        end else if (desc_we) begin
            desc_written[desc_idx] <= 1'b1;
        end
    end
    always @(posedge clk) begin
        if (desc_we) desc_mem[desc_idx] <= desc_data;
    end

    // ---------------------------------------------------------------- descriptor read stage
    // Two independent synchronous read ports on the one table: each channel
    // fetches its own index, including both in the same cycle.
    always @(posedge clk) begin
        if (!rst_n) begin
            desc_q2  <= 64'd0;
            desc_qv2 <= 1'b0;
            desc_q3  <= 64'd0;
            desc_qv3 <= 1'b0;
        end else begin
            desc_qv2 <= desc_start2;
            desc_qv3 <= desc_start3;
            if (desc_start2) desc_q2 <= desc_mem[load_idx2];
            if (desc_start3) desc_q3 <= desc_mem[load_idx3];
        end
    end

    // ---------------------------------------------------------------- channels
    always @(posedge clk) begin
        if (!rst_n) begin
            ch2_state   <= D_IDLE;
            ch3_state   <= D_IDLE;
            ch2_flags   <= 8'd0;
            ch3_flags   <= 8'd0;
            ch2_next    <= 8'd0;
            ch3_next    <= 8'd0;
            ch2_last    <= 1'b0;
            ch3_last    <= 1'b0;
            ch2_done_r  <= 1'b0;
            ch3_done_r  <= 1'b0;
            ch2_error_r <= 1'b0;
            ch3_error_r <= 1'b0;
            irq_done_r  <= 1'b0;
            irq_error_r <= 1'b0;
            rq2_addr    <= 32'd0;
            rq2_rem     <= 16'd0;
            rx2_rem     <= 16'd0;
            gen2        <= 4'd0;
            timeout2    <= 16'd0;
            rq3_addr    <= 32'd0;
            rq3_rem     <= 16'd0;
            wd3_rem     <= 16'd0;
            wq3_out     <= 16'd0;
            gen3        <= 4'd0;
            timeout3    <= 16'd0;
            load_idx2   <= 8'd0;
            load_idx3   <= 8'd0;
            desc_start2 <= 1'b0;
            desc_start3 <= 1'b0;
        end else begin
            irq_done_r  <= 1'b0;
            irq_error_r <= 1'b0;
            desc_start2 <= 1'b0;
            desc_start3 <= 1'b0;

            // ---------------- starts
            if (start_valid) begin
                if (start_ch == 1'b0 && (ch2_state == D_IDLE || ch2_state == D_DONE ||
                                          ch2_state == D_ERROR)) begin
                    ch2_state   <= D_LOAD;
                    ch2_done_r  <= 1'b0;
                    ch2_error_r <= 1'b0;
                    load_idx2   <= start_idx;
                    desc_start2 <= 1'b1;
                end else if (start_ch == 1'b1 && (ch3_state == D_IDLE || ch3_state == D_DONE ||
                                                   ch3_state == D_ERROR)) begin
                    ch3_state   <= D_LOAD;
                    ch3_done_r  <= 1'b0;
                    ch3_error_r <= 1'b0;
                    load_idx3   <= start_idx;
                    desc_start3 <= 1'b1;
                end
            end

            // ---------------- descriptor load completion (each channel on its own fetch)
            if (desc_qv2) begin
                if (!q2_ok) begin
                    ch2_state   <= D_ERROR;
                    ch2_error_r <= 1'b1;
                    irq_error_r <= 1'b1;
                end else begin
                    ch2_state   <= D_ACTIVE;
                    rq2_addr    <= q2_addr;
                    rq2_rem     <= q2_len;
                    rx2_rem     <= q2_len;
                    gen2        <= gen2 + 4'd1;
                    ch2_flags   <= q2_flags;
                    ch2_next    <= q2_next;
                    ch2_last    <= q2_last;
                    timeout2    <= 16'd0;
                end
            end

            if (desc_qv3) begin
                if (!q3_ok) begin
                    ch3_state   <= D_ERROR;
                    ch3_error_r <= 1'b1;
                    irq_error_r <= 1'b1;
                end else begin
                    ch3_state   <= D_ACTIVE;
                    rq3_addr    <= q3_addr;
                    rq3_rem     <= q3_len;
                    wd3_rem     <= q3_len;
                    wq3_out     <= 16'd0;
                    gen3        <= gen3 + 4'd1;
                    ch3_flags   <= q3_flags;
                    ch3_next    <= q3_next;
                    ch3_last    <= q3_last;
                    timeout3    <= 16'd0;
                end
            end

            // ---------------- read channel
            if (ch2_active) begin
                if (req2_acc) begin
                    rq2_addr <= rq2_addr + {19'd0, rq2_n, 5'd0};
                    rq2_rem  <= rq2_rem - {8'd0, rq2_n};
                end
                if (ld_push) rx2_rem <= rx2_rem - 16'd1;
                if (rx_last_beat) begin
                    ch2_done_r <= 1'b1;
                    if (ch2_flags[2]) irq_done_r <= 1'b1;
                    if (ch2_last) begin
                        ch2_state <= D_DONE;
                    end else begin
                        ch2_state   <= D_LOAD;
                        load_idx2   <= ch2_next;
                        desc_start2 <= 1'b1;
                    end
                end
                // progress watchdog: waiting on memory (consumer not blocking), no request taken, no beat returned
                if (req2_acc || ld_push || (rx2_rem == 16'd0) || !ld_wr_ready) begin
                    timeout2 <= 16'd0;
                end else if (timeout2 >= TIMEOUT) begin
                    ch2_state   <= D_ERROR;
                    ch2_error_r <= 1'b1;
                    irq_error_r <= 1'b1;
                    timeout2    <= 16'd0;
                end else begin
                    timeout2 <= timeout2 + 16'd1;
                end
            end

            // ---------------- write channel
            if (ch3_active) begin
                if (req3_acc) begin
                    rq3_addr <= rq3_addr + {19'd0, rq3_n, 5'd0};
                    rq3_rem  <= rq3_rem - {8'd0, rq3_n};
                end
                if (wd_take) wd3_rem <= wd3_rem - 16'd1;
                case ({req3_acc, cmpl3})
                    2'b10:   wq3_out <= wq3_out + 16'd1;
                    2'b01:   wq3_out <= wq3_out - 16'd1;
                    default: wq3_out <= wq3_out;
                endcase
                if (wr_desc_done) begin
                    ch3_done_r <= 1'b1;
                    if (ch3_flags[2]) irq_done_r <= 1'b1;
                    if (ch3_last) begin
                        ch3_state <= D_DONE;
                    end else begin
                        ch3_state   <= D_LOAD;
                        load_idx3   <= ch3_next;
                        desc_start3 <= 1'b1;
                    end
                end
                // watchdog: not counting while the engine has not supplied the data the DMA is waiting for
                if (req3_acc || cmpl3 || wd_take ||
                    ((rq3_rem == 16'd0) && (wq3_out == 16'd0)) ||
                    ((wd3_rem != 16'd0) && !st_rd_valid)) begin
                    timeout3 <= 16'd0;
                end else if (timeout3 >= TIMEOUT) begin
                    ch3_state   <= D_ERROR;
                    ch3_error_r <= 1'b1;
                    irq_error_r <= 1'b1;
                    timeout3    <= 16'd0;
                end else begin
                    timeout3 <= timeout3 + 16'd1;
                end
            end
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused_ok = &{1'b0, rdata2_tag[7:6], rdata2_tag[1], rsp_tag3[7:6], rsp_tag3[1:0]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule
