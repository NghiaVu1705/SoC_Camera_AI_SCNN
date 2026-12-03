// eits_cam_ram - dual-clock simple-dual-port RAM (one write port, one read port, synchronous read).
// Standard inference template: the write and the read are in separate always blocks, no read enable,
// no reset. One instance = 8192 x 16 = 8 x 18 Kb BSRAM (1K x 16) on the GW5A family.
// Read-during-write of the same address from the two clocks is undefined (never used: the CPU only
// reads the buffer meaningfully while no capture is running).
module eits_cam_ram #(
    parameter integer AW = 13,
    parameter integer DW = 16
) (
    input  wire          wclk,
    input  wire          we,
    input  wire [AW-1:0] wa,
    input  wire [DW-1:0] wd,
    input  wire          rclk,
    input  wire [AW-1:0] ra,
    output reg  [DW-1:0] rd
);
    (* syn_ramstyle = "block_ram" *) reg [DW-1:0] mem [0:(1<<AW)-1];

    always @(posedge wclk) begin
        if (we) mem[wa] <= wd;
    end

    always @(posedge rclk) begin
        rd <= mem[ra];
    end
endmodule
