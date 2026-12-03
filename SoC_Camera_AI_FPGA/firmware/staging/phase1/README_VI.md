# Phase1 HAL — scaffold HOST, đề xuất ABI

Phạm vi này có HAL callback và mock RAM HOST; không có firmware target bootable.
Không tồn tại địa chỉ MMIO vật lý. Token mock 0–3 chỉ là chỉ số của mảng.
Macro physical MMIO bị chặn bằng lỗi compiler.

`platform_hal.h/.c` giữ một descriptor đang chạy. Identity gồm phiên bản ABI,
candidate 32 byte, epoch, sequence và frame. Caller duy nhất giữ ownership object,
buffer và callback; callback không reenter. Source và destination có lease khác
nhau, miền truyền không overlap và range nằm trọn trong object HOST thật.

Submit mask IRQ, clean source/destination, fence rồi mới start DMA. Completion
phải đến từ adapter tin cậy sau khi mọi write đã quiesce; identity/byte count
không tự chứng minh điều đó. Cache invalidate và fence phải hoàn tất trước publish.
Clock được kiểm lại sau cache/fence; hoàn tất trễ deadline không publish. Duplicate,
stale epoch, sai frame/candidate, partial transfer và lỗi callback không tạo kết quả.
Buffer giữ ownership qua FAULT; recover cần callback quiesce OK rồi mới đổi epoch.
Result DONE cần release đúng epoch/sequence/destination lease; sequence không được
quay lại sau recover.

Mock chỉ copy RAM đồng bộ và ghi thứ tự callback. Cache, IRQ, DMA và clock target
chưa qualified. Target cần cache-line alignment/padding và callback maintenance
không chạm lease lân cận; HAL không đo coherence thực.

Build HOST dùng Makefile cùng compiler/SDK do caller chỉ định. Bộ test dùng C11,
warnings-as-errors và ASan/UBSan tại report H1. Không chọn compiler cross, install
SDK, sửa driver/runtime cũ hoặc link firmware target.

Layout boot/linker/startup và các dependency BSP cần root chốt ở
`reports/project_execution_20261013/hardware/sol_replacement/platform_proposal.json`.
Proposal chưa freeze thành ABI sản phẩm. G1–G5 vẫn OPEN.
