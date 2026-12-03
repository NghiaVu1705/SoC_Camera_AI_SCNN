// C3 M1B5 primitive/port boundary only: two full 65536-byte source pools.
// Each pool has 32 native DPB units, each 1024 x 16 data bits (no parity).
// Fixed packing: unit index = pool*32 + unit; unit0 is the LSB slice.
// A row slice has 10 bits, a data slice 16 bits, a byte-enable slice 2 bits.
//
// pool_mode_known=0 or rst_n=0 disables every native CE/write enable.
// With a known mode, pool_mode_load=1 permits port A writes only; port B
// is disabled. pool_mode_load=0 permits A/B reads only; both WEs are zero.
// This excludes cross-port read/write and write/write collisions by mode.
// Simultaneous A/B reads, including the same native address, are permitted.
// The caller must drive defined mode bits in this single clock domain.
//
// Modes are external controls, not ownership or completion proofs. There is
// no command, lease, response-valid, buffering, DMA, layout decoder, window
// formatter, transaction tag or physical ABI in this boundary. Raw DO ports
// must not be interpreted as valid data without a separately bound read
// protocol. Unread/stale/reset data have no semantic validity here. Reset
// affects native output latches/registers, not the memory array contents.
//
// Primary authority: installed Gowin 1.9.12.03 IDE/bin/prim_syn.v DPB
// declaration (lines 3206-3289), SHA256
// 3d8613444b426340066170fb6aa3496a17936be67bea731d7c6d9a3ae3b23a22.
// UG300-1.3.6E pp4,6,12-15: DPB1024x16; word address AD[13:4];
// active-high write byte enables AD[1:0], AD[3:2] unused. READ_MODE0
// bypasses the extra output pipeline; WRITE_MODE00 is normal mode.
// https://cdn.gowinsemi.com.cn/UG300E.pdf
// No memory initialization value, array reset or writable SSRAM is assumed.
// Source/native synthesis screening cannot establish functional or routed
// timing qualification, dense/DW throughput, or whole-chip fit.
module eits_source_pool (
    input wire clk,
    input wire rst_n,
    input wire [1:0] pool_mode_known,
    input wire [1:0] pool_mode_load,

    input wire [63:0] port_a_ce,
    input wire [639:0] port_a_row,
    input wire [127:0] port_a_byte_enable,
    input wire [1023:0] port_a_write_data,
    output wire [1023:0] port_a_read_data,

    input wire [63:0] port_b_ce,
    input wire [639:0] port_b_row,
    output wire [1023:0] port_b_read_data
);
    wire native_reset = !rst_n;

    genvar pool;
    genvar unit;
    generate
        for (pool=0; pool<2; pool=pool+1) begin : g_pool
            wire pool_enabled = rst_n && pool_mode_known[pool];
            wire load_mode = pool_mode_load[pool];
            for (unit=0; unit<32; unit=unit+1) begin : g_unit
                localparam integer INDEX = pool*32 + unit;
                wire native_a_ce = pool_enabled && port_a_ce[INDEX];
                wire native_a_write = native_a_ce && load_mode;
                wire native_b_ce = pool_enabled && !load_mode && port_b_ce[INDEX];
                wire [1:0] native_a_mask = native_a_write
                    ? port_a_byte_enable[INDEX*2 +: 2] : 2'b00;
                wire [13:0] native_a_address =
                    {port_a_row[INDEX*10 +: 10], 2'b00, native_a_mask};
                wire [13:0] native_b_address =
                    {port_b_row[INDEX*10 +: 10], 4'b0000};

                asic_dpb #(
                    .READ_MODE0(1'b0),
                    .READ_MODE1(1'b0),
                    .WRITE_MODE0(2'b00),
                    .WRITE_MODE1(2'b00),
                    .BIT_WIDTH_0(16),
                    .BIT_WIDTH_1(16),
                    .BLK_SEL_0(3'b000),
                    .BLK_SEL_1(3'b000),
                    .RESET_MODE("SYNC")
                ) u_source_dpb (
                    .DOA(port_a_read_data[INDEX*16 +: 16]),
                    .DOB(port_b_read_data[INDEX*16 +: 16]),
                    .DIA(port_a_write_data[INDEX*16 +: 16]),
                    .DIB(16'b0),
                    .BLKSELA(3'b000),
                    .BLKSELB(3'b000),
                    .ADA(native_a_address),
                    .ADB(native_b_address),
                    .WREA(native_a_write),
                    .WREB(1'b0),
                    .CLKA(clk),
                    .CLKB(clk),
                    .CEA(native_a_ce),
                    .CEB(native_b_ce),
                    .OCEA(1'b1),
                    .OCEB(1'b1),
                    .RESETA(native_reset),
                    .RESETB(native_reset)
                );
            end
        end
    endgenerate
endmodule
