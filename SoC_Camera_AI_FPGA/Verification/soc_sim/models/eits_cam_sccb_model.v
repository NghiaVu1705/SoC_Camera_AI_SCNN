`timescale 1ns/1ps
// eits_cam_sccb_model - SCCB / I2C slave model for the camera front-end testbench.
//
// ACK mode (nack_mode = 0): every byte of every transaction (after a START) is acknowledged by pulling
// SDA low during the 9th clock; the model does not look at the device address. NACK mode (nack_mode = 1):
// SDA is never driven, so the master reads every 9th bit as 1 (not acknowledged). SCL is only observed
// (this model never stretches the clock). The pull-ups are provided by the testbench (tri1 nets).
//
// Log: every transaction (START .. STOP) is stored in tx_mem[4*i + j] (first 4 bytes, j = 0..3) with its
// byte count in tx_len[i]; n_tx counts the transactions that were closed by a STOP.
module eits_cam_sccb_model #(
    parameter integer MAXTX = 512
) (
    input  wire        nack_mode,
    input  wire        scl,
    inout  wire        sda,
    output reg  [31:0] n_start,
    output reg  [31:0] n_stop,
    output reg  [31:0] n_bytes,
    output reg  [31:0] n_tx
);
    reg        sda_low = 1'b0;
    assign sda = sda_low ? 1'b0 : 1'bz;

    reg  [7:0] tx_mem [0:4*MAXTX-1];
    integer    tx_len [0:MAXTX-1];

    reg        active = 1'b0;
    integer    bitcnt = 0;
    integer    byte_idx = 0;
    reg  [7:0] shreg = 8'h00;

    initial begin
        n_start = 32'd0; n_stop = 32'd0; n_bytes = 32'd0; n_tx = 32'd0;
    end

    // START / repeated START: SDA falls while SCL is high
    always @(negedge sda) begin
        if (scl === 1'b1) begin
            active   = 1'b1;
            bitcnt   = 0;
            byte_idx = 0;
            sda_low  = 1'b0;
            n_start  = n_start + 32'd1;
        end
    end

    // STOP: SDA rises while SCL is high
    always @(posedge sda) begin
        if (scl === 1'b1) begin
            if (active) begin
                n_stop = n_stop + 32'd1;
                if (n_tx < MAXTX) tx_len[n_tx] = byte_idx;
                n_tx = n_tx + 32'd1;
            end
            active  = 1'b0;
            sda_low = 1'b0;
        end
    end

    always @(posedge scl) begin
        if (active) begin
            bitcnt = bitcnt + 1;
            if (bitcnt <= 8) shreg = {shreg[6:0], (sda === 1'b0) ? 1'b0 : 1'b1};
            if (bitcnt == 8) begin
                if (n_tx < MAXTX && byte_idx < 4) tx_mem[4 * n_tx + byte_idx] = shreg;
                byte_idx = byte_idx + 1;
                n_bytes  = n_bytes + 32'd1;
            end
        end
    end

    always @(negedge scl) begin
        if (active) begin
            if (bitcnt == 8) begin
                if (!nack_mode) sda_low = 1'b1;     // ACK slot follows the 8th bit
            end else if (bitcnt == 9) begin
                sda_low = 1'b0;                     // release after the ACK clock
                bitcnt  = 0;
            end
        end
    end
endmodule
