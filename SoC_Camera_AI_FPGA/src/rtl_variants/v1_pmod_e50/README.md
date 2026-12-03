# `eits_soc_v1_camera_pmod_e50`: top `eits_soc_top_v1.v` như đã chạy (không có trong lịch sử git; 08/11/2026)

`eits_soc_top_v1.v` ở đây là **bản sao từng byte** (13 474 B, SHA-256 `aedbc4987e1cb2d3ea65526bf044d58e59ae8f283c4028229163058acb472a54`; `SHA256SUMS.txt`) của `src/eits_soc_top_v1.v` của lần chạy Gowin `soc_v1pmod_e50_20261107T082958Z`, lần chạy đã sinh bitstream đã lưu
`hardware/fpga/soc/artifacts/eits_soc_v1_camera_pmod_e50.fs` / `.bin` (V1-lite cho camera PMOD, engine 50 MHz). Đây là bản **đã qua phần vá của luồng** (`ENGINE_MHZ = 50`, `BUILD_ID = 20261107`, `CAM_PIN_REG = 1` do `EITS_TOP_PARAMS=CAM_PIN_REG=1`).
Trước khi thư mục này được thêm (commit `5ae8e708`), không commit nào của repo chứa mã này:

* `a5849aa4` (và `201dbb77`, `GIT_HEAD` của lần chạy) có top V1 **chưa có** tham số `CAM_PIN_REG` và khối `g_pinreg` (tầng thanh ghi ngay sau các chân DVP vì PCLK của PMOD ở chân thường B20). Luồng với top đó dừng ở bước vá `CAM_PIN_REG` (không tìm thấy khai báo).
* `9844da76` (và `a5ddeec2` cho tệp này) có `CAM_PIN_REG`, nhưng nối thêm cổng VID cho bản `eits_exts_ahb_slave.v` mới (`.vid_wr(), .vid_rd(), .vid_addr(), .vid_wdata(), .vid_rdata(32'd0), .vid_ready(1'b1), .vid_err(1'b0)`). Ảnh V1 PMOD được dựng với `eits_exts_ahb_slave.v` của `a5849aa4` (không có cổng VID) nên cần top **không** có dòng đó.

So với `hardware/fpga/soc/rtl/eits_soc_top_v1.v` ở `a5ddeec2`, tệp này khác ở bốn chỗ: (1) dòng 20, `CAM_PIN_REG = 1` thay cho 0 (phần vá của luồng); (2) dòng 35, chú thích của `mcu_gpio` là bản cũ (`on header J23`); (3) không có dòng tie-off VID (và dấu phẩy cuối dòng `.cam_rdata(...)` ngay trên đó đã bỏ);
(4) hai dòng chú thích của khối `CAM_PIN_REG` (dòng 213-214 của bản `a5ddeec2`) là bản cũ. Chỉ (3) là khác mã; (1) là khác tham số do luồng vá.
Các chú thích ở dòng 35 và 212-213 của tệp này sai hoặc quá lời và đã được sửa ở bản `a5ddeec2`: J23 là đầu nối SDRAM; 143,8 MHz đo ở bản engine 80 MHz không lưu (ảnh này: 114,9 MHz); "netlist unchanged" chưa kiểm. Không dùng chúng làm nguồn.

> **Trạng thái bằng chứng (08/11/2026).** Ảnh chưa từng chạy trên board (`BRINGUP.md`). Đã chạy khô: cây `a5849aa4` + tệp này đè lên `rtl/eits_soc_top_v1.v` + luồng, lệnh ở `hardware/fpga/soc/artifacts/IMAGES.md` mục 2.1, sinh ra bộ `src/` 37 tệp trùng từng byte với `src/` của lần chạy gốc
> (không có tệp nào khác biệt; CST của `a5849aa4` dùng nguyên, bản `a5ddeec2` khác vì `9844da76` thêm `DRIVE=4` cho `cmos_xclk`). Cũng đúng khi chạy `run_soc.sh` của chính `a5849aa4` cắt trước `gw_sh`, không có `EITS_TOP_PARAMS`. Chưa dựng lại bằng Gowin.

P&R của ảnh đã lưu: `place_option 3`, `route_option 2`, `replicate_resources` tắt, `route_maxfan 23`, `global_freq 50.000`; setup / hold 0 / 0; `neural_clk` Fmax 54,6 MHz (ràng buộc 50), `cmos_pclk` Fmax 114,9 MHz (ràng buộc 84,034);
MPW xấu nhất +2,273 ns. Tệp này không được dùng trong build V0/V1/V2 mới (`run_soc.sh` không đọc thư mục con của `rtl_variants/`; top này cần `eits_exts_ahb_slave.v` của `a5849aa4`, không dùng với bản `a5ddeec2`).
