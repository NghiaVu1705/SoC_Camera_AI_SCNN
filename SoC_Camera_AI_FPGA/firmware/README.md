# firmware — nguồn firmware cho AE350 (smoke test)

Bản sao `firmware/` của repo EyeInTheSky_Next, đặt cạnh bitstream để có thể biên dịch
lại firmware khi cần. Đây là **firmware smoke test**, không phải firmware AI.

## Ảnh hiện có

- `bin/eits_smoke_v2.bin` — firmware smoke V2, 29.316 B.
- `bin/eits_smoke_v2.map` — map file.
- `bin/eits_ae350_p10.bin` — P10 profile image (ILM + DDR workspace), 2.540 B;
  SHA-256 `cd232a167d9cf9b3ac3bce7728a9acec73145ca24c6bc0cbf55bcdb827338f1d`.
- `bin/eits_ae350_p10.map` — P10 map file.

## Build

```sh
cd firmware/target/ae350_smoke
make fw BUILD=/tmp/eits_fw_build        # ELF/BIN/MAP, không ghi vào cây dự án
make host-test                          # test trên host, không cần board
make fw EITS_V2_VID=1                   # ảnh V2 (camera + VID + DDR3)
make fw-p10                             # ảnh P10 profile (ILM + DDR workspace)
make host-p10 host-hostload host-io     # host tests P10/CR-P0-01/SD-Ethernet
make host-p10-frame                     # F5-03 mock: 1 frame 84 node
```

## CR-P0-01 — APB host-load

Firmware có driver `src/eits_hostload.c/.h` cho cửa sổ append-only
ENGINE `0x080..0x08C`:

- `HOST_IDX 0x080`: [6:0] index, [7] is_param, [8] auto_inc, [9] reset_index.
- `HOST_DATA 0x084`: 4 lần ghi 32-bit little-endian tạo một entry 128-bit.
- `HOST_STAT 0x088`: index/is_param/busy/error/written_count/error_index.
- `HOST_CTRL 0x08C`: flush/irq_en/soft_reset.

`make host-hostload` nạp đủ **84 descriptor + 84 parameter = 168 entry** từ
bundle compiler P0 và kiểm readback/error/flush/auto-increment.
`make host-p10-frame` chạy **một frame F5-03 trên mock**: host-load 168 entry,
mock sequencer 84 node, weight/params/LIF load, head record/output ring, PLIC
4/5, decode/tracker/rules/event/spool — `FW_F5_03_MOCK_PASS`, không phải RTL
top thật. RTL
`src/rtl_p10/INTERFACE.md` đã liệt kê CR-P0-01 và RTL CSR/TB đã DONE
(`HOST_STAT.WRITTEN_COUNT[17:10]`); driver khớp bit layout đó và không đổi
offset P0 đã freeze.

Yêu cầu: `riscv64-elf-gcc` 16.1 (multilib `rv32imac/ilp32`). `.bin` của ảnh V2 dài
29.316 B (bản đã copy ở `../board/eits_smoke_v2.bin`).

## Nội dung

- `target/ae350_smoke/`: BSP `start.S/link.ld/trap.c`, driver ENGINE/SYS/CAM/VID,
  golden C, job self-test, mock test.
- `include/eits/`, `src/`: interface runtime/ROI/driver/workspace (một phần mới ở mức
  hợp đồng/HOST mock).
- `staging/phase1/`: HAL/mock phase 1.

## Trạng thái

- Firmware đã được kiểm trên HOST mock và mô hình số học; **chưa chạy trên board**.
- `eits_smoke_v2.bin` chạy self-test engine/SYS/CAM/VID, **không** nạp layer program
  hay chạy model AI.
- P10 image (`eits_ae350_p10.bin`) chỉ là profile build/link; chưa chạy trên
  board/top P10. AI runtime host (bundle 84 node/2.040 row, decode/NMS/tracker/
  rules/spool) đã có test host; F5-03 vẫn chờ `TOP_READY`.
- Để chạy AI trên board cần top P10 đầy đủ và đường nạp host-load; xem
  `../model/README.md` §5 và `worklogs/FW_STATUS.md`.

Nạp board: xem `../board/README.md` và `../board/docs/BRINGUP.md`.
