`timescale 1ns/1ps
// eits_cam_dvp_model - behavioural OV5640-like DVP source for the camera front-end testbench.
//
// Frame layout (all counted in PCLK cycles, two bytes per pixel, first byte = high byte of RGB565):
//   VSYNC high for vs_cycles | vbp blank lines | vact lines with HREF high for 2*hact cycles then
//   low for hblank cycles | vfp blank lines | next frame (VSYNC rises again).
// After en rises the outputs stay low for start_delay PCLK cycles before the first frame begins.
// One line = 2*hact + hblank cycles. The pixel value is a deterministic hash of (x, y) only (pat()), so
// every frame is identical and the testbench can compute the expected decimated image / sum.
// The PCLK is generated here: half period half_ps (ps), runs only while en = 1 (the outputs are forced
// low while en = 0, like a sensor in power-down). Outputs are updated with non-blocking assignments on the rising
// PCLK edge (the receiver samples the values of the previous cycle: race-free, equivalent to a small output delay).
// The geometry inputs are sampled every cycle, so the testbench may change them while en = 0.
module eits_cam_dvp_model (
    input  wire        en,
    input  wire [15:0] hact,        // active pixels per line
    input  wire [15:0] vact,        // active lines per frame
    input  wire [15:0] hblank,      // PCLK cycles of HREF low after every line
    input  wire [31:0] vs_cycles,   // PCLK cycles of VSYNC high at the start of the frame
    input  wire [15:0] vbp,         // blank lines after VSYNC fell
    input  wire [15:0] vfp,         // blank lines after the last active line
    input  wire [31:0] half_ps,     // PCLK half period in ps
    input  wire [31:0] start_delay, // PCLK cycles of idle outputs after en rises

    output wire        pclk,
    output wire        vsync,
    output wire        href,
    output wire [7:0]  db,

    output reg  [31:0] vs_count,    // VSYNC rising edges generated so far
    output reg  [31:0] fpos_o       // cycle position inside the frame (next cycle to be generated)
);
    // deterministic pixel hash; identical in the testbench (called as u_dvp.pat(x, y))
    function [15:0] pat;
        input integer x;
        input integer y;
        reg [31:0] h;
        begin
            h = (x * 32'h9E3779B1) + (y * 32'h85EBCA6B) + 32'h12345678;
            h = h ^ (h >> 15);
            h = h * 32'h2C1B3C6D;
            h = h ^ (h >> 12);
            pat = h[15:0];
        end
    endfunction

    reg        pclk_r = 1'b0;
    reg        vs_r   = 1'b0;
    reg        hr_r   = 1'b0;
    reg  [7:0] db_r   = 8'h00;
    reg        prev_vs = 1'b0;

    // generator state: seg 0 = VSYNC high, 1 = back-porch lines, 2 = active lines, 3 = front-porch lines
    integer    seg  = 0;
    integer    cc   = 0;          // cycle counter inside the VSYNC segment / inside the current line
    integer    lr   = 0;          // line counter inside the segment
    integer    fpos = 0;
    reg [15:0] pcur = 16'h0000;
    integer    idle = 0;          // remaining start delay

    initial begin
        vs_count = 32'd0;
        fpos_o   = 32'd0;
    end

    assign pclk  = pclk_r;
    assign vsync = en ? vs_r : 1'b0;
    assign href  = en ? hr_r : 1'b0;
    assign db    = en ? db_r : 8'h00;

    // PCLK: runs while en = 1; finishes the current cycle after en falls (always stops low)
    always begin
        if (en || pclk_r) begin
            #(half_ps * 0.001) pclk_r = ~pclk_r;
        end else begin
            @(posedge en);
        end
    end

    // restart the frame generator whenever the sensor is (re)enabled
    always @(posedge en) begin
        seg     = 0;
        cc      = 0;
        lr      = 0;
        fpos    = 0;
        idle    = start_delay;
        vs_r    = 1'b0;
        hr_r    = 1'b0;
        db_r    = 8'h00;
        prev_vs = 1'b0;
    end

    // move to the next non-empty segment (zero-length segments are skipped)
    task next_seg;
        integer k;
        begin
            for (k = 0; k < 4; k = k + 1) begin
                seg = (seg + 1) % 4;
                cc  = 0;
                lr  = 0;
                case (seg)
                    0: if (vs_cycles > 0) k = 4;
                    1: if (vbp > 0)       k = 4;
                    2: if (vact > 0)      k = 4;
                    default: if (vfp > 0) k = 4;
                endcase
            end
        end
    endtask

    always @(posedge pclk_r) begin : gen
        integer lt;
        reg        nv, nh;
        reg  [7:0] nd;
        lt = 2 * hact + hblank;
        nv = 1'b0;
        nh = 1'b0;
        nd = 8'h00;
        if (idle > 0) begin
            idle = idle - 1;
            vs_r <= 1'b0;
            hr_r <= 1'b0;
            db_r <= 8'h00;
        end else begin
        case (seg)
            0: begin
                nv = 1'b1;
                cc = cc + 1;
                if (cc >= vs_cycles) next_seg;
            end
            1: begin
                cc = cc + 1;
                if (cc >= lt) begin
                    cc = 0;
                    lr = lr + 1;
                    if (lr >= vbp) next_seg;
                end
            end
            2: begin
                if (cc < 2 * hact) begin
                    nh = 1'b1;
                    if (cc % 2 == 0) begin
                        pcur = pat(cc / 2, lr);
                        nd   = pcur[15:8];
                    end else begin
                        nd   = pcur[7:0];
                    end
                end
                cc = cc + 1;
                if (cc >= lt) begin
                    cc = 0;
                    lr = lr + 1;
                    if (lr >= vact) next_seg;
                end
            end
            default: begin
                cc = cc + 1;
                if (cc >= lt) begin
                    cc = 0;
                    lr = lr + 1;
                    if (lr >= vfp) next_seg;
                end
            end
        endcase
        vs_r <= nv;
        hr_r <= nh;
        db_r <= nd;
        if (nv && !prev_vs) vs_count = vs_count + 32'd1;
        prev_vs = nv;
        // frame position for the testbench (cycle index of the NEXT cycle inside the frame)
        if (seg == 0 && cc == 0) fpos = 0; else fpos = fpos + 1;
        fpos_o = fpos;
        end
    end
endmodule
