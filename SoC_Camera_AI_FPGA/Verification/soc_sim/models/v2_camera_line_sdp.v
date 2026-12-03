`timescale 1ns/1ps
// v2_camera_line_sdp - mô hình hành vi của IP Gowin EITS_CAMERA_LINE_SDP (RAM hai cổng 4096 x 16, 4 x SDPB 4 bit, READ_MODE = 0 "bypass",
// RESET_MODE = SYNC) dùng làm bộ nhớ dòng của eits_camera_vfb_line_bridge. Danh sách cổng đúng như
// ip/gowin/camera_line_sdp_4096x16_fpg676/eits_camera_line_sdp_tmp.v.
//
// Hành vi (theo mô hình mô phỏng của chính hãng, <IDE>/simlib/gw5a/prim_sim.v, module SDPB, đã đọc ngày 07/11/2026):
//   * ghi: cạnh lên clka khi cea = 1: mem[ada] <= din;
//   * đọc: cạnh lên clkb khi ceb = 1: dout <= mem[adb] (giá trị CŨ nếu cùng nhịp có ghi vào cùng địa chỉ); reset (đồng bộ, clkb) xoá dout về 0
//     và thắng ceb; ceb = 0 giữ nguyên dout; oce chỉ có nghĩa ở chế độ pipeline nên bị bỏ qua. Độ trễ đọc đúng MỘT nhịp clkb.
//   * nội dung bộ nhớ khởi động bằng 0, reset không xoá nội dung.
// Mô hình này KHÔNG phải IP thật; hành vi bit-exact của SDPB chỉ được kiểm bằng mô hình hãng ở mức trên.
module EITS_CAMERA_LINE_SDP (
    output wire [15:0] dout,
    input  wire        clka,
    input  wire        cea,
    input  wire        clkb,
    input  wire        ceb,
    input  wire        oce,
    input  wire        reset,
    input  wire [11:0] ada,
    input  wire [15:0] din,
    input  wire [11:0] adb
);
    reg [15:0] mem [0:4095];
    reg [15:0] dout_r = 16'h0000;
    integer i;
    initial for (i = 0; i < 4096; i = i + 1) mem[i] = 16'h0000;

    always @(posedge clka) if (cea) mem[ada] <= din;
    always @(posedge clkb) begin
        if (reset)    dout_r <= 16'h0000;
        else if (ceb) dout_r <= mem[adb];
    end
    assign dout = dout_r;

    wire unused_ok = &{1'b0, oce};
endmodule
