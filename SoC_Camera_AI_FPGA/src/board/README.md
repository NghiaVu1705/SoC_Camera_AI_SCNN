# src/board — bitstream và firmware để nạp board

Các tệp cần thiết để nạp thử board Tang Mega 138K Pro Dock. **Chưa nạp gì trong phiên
này**; flash/board bring-up/soak vẫn cần chỉ thị riêng.

| Tệp | Kích thước | SHA-256 | Dùng cho |
|---|---:|---|---|
| `eits_soc.fs` | 40 MB | `6bf75951cb7f034aa25776604c9f1f65c7c9e7a434ea4ebc47dc89510d39121a` | SRAM Program hoặc flash `0x000000` |
| `eits_soc.bin` | 5,0 MB | `438b78f4a49cba90e086954878d306946956ca83f8d074b6df4a465bc2bbaf70` | flash `0x000000` (nếu dùng bản `.bin`) |
| `eits_smoke_v2.bin` | 29 KB | `c4b21dbf3a09abede48cabdf776026a982766588f63556859359a4e61b4843af` | firmware flash `0x600000` |

Tham chiếu quy trình: `docs/BRINGUP.md` §3, `docs/DEMO_V2.md` §4. Bản sao hai tài liệu
ở `src/board/docs/`.

## Cấu hình bitstream

- Top `eits_soc_top_v2`, V2B: `HAS_ENGINE=1`, DDR3 SHELL, camera PMOD, engine 50 MHz,
  `place_option 2`, `route_option 0`.
- 0 setup/hold; MPW +1,264 ns; 30.381 logic; 238 BSRAM; 120 DSP; PRIMARY/LW 8/8.
- Đây là **một lát engine V0.9**, không phải top engine đầy đủ. Firmware
  `eits_smoke_v2.bin` chạy self-test (engine/SYS/CAM/VID), **không chạy model AI**.
- Chi tiết build: `../BUILD_REPORT.md`; log `../logs/gw_sh_20261110T081600Z.log`.

## Thứ tự nạp (khi có chỉ thị)

1. Firmware vào flash `0x600000` (Gowin Programmer → Embedded Flash Mode →
   exFlash C Bin Erase, Program, Verify).
2. Bitstream vào SRAM (Programmer → SRAM Program) hoặc flash `0x000000` nếu muốn
   tự khởi động sau khi cấp nguồn.
3. Cấp nguồn lại; UART2 115200 8N1 (V2 đưa ra cả U16/V16 và P15/N16 qua USB-C).

Không ghi đè bitstream đang có trong flash mà chưa sao lưu. Không nạp trong phiên này.
