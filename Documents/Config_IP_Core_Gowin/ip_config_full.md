# Gowin IP — full .ipc parameters

Sinh tự động từ các tệp `.ipc` trong `hardware/fpga/ip/gowin/`; không sửa tay. Target `gw5ast138b-007` / `GW5AST-LV138FPG676AC1/I0`, device version B.

| IP | Module | Loại | Dùng V2B | Nguồn |
|---|---|---|---|---|
| `eits_ae350_pll_800_50_50` | `EITS_AE350_PLL_800_50_50` | `clock_plladv` | CÓ | `ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50.ipc` |
| `riscv_ae350_soc` | `RiscV_AE350_SOC_Top` | `riscv_ae350_soc` | CÓ | `ae350_soc_product_fpg676/riscv_ae350_soc.ipc` |
| `eits_camera_line_sdp` | `EITS_CAMERA_LINE_SDP` | `sdp` | CÓ | `camera_line_sdp_4096x16_fpg676/eits_camera_line_sdp.ipc` |
| `eits_ddr3_hynix_400m` | `EITS_DDR3_HYNIX_400M` | `ddr3` | CÓ | `ddr3_hynix_400m_fpg676/eits_ddr3_hynix_400m.ipc` |
| `eits_dvi_tx_720p60` | `EITS_DVI_TX_720P60` | `dvi_tx` | CÓ | `dvi_tx_720p60_fpg676/eits_dvi_tx_720p60.ipc` |
| `gowin_pll_400M` | `Gowin_PLL` | `clock_plladv` | CÓ | `main_pll_24_40_400_fpg676/gowin_pll_400M.ipc` |
| `eits_tmds_pll1` | `EITS_TMDS_PLL1` | `clock_plladv` | CÓ | `tmds_pll1_fpg676/eits_tmds_pll1.ipc` |
| `TMDS_PLL_60HZ` | `TMDS_PLL` | `clock_plladv` | KHÔNG | `tmds_pll_60hz_fpg676/TMDS_PLL_60HZ.ipc` |
| `TMDS_PREF_100` | `TMDS_PREF_100` | `clock_plladv` | KHÔNG | `tmds_pll_60hz_fpg676/TMDS_PREF_100.ipc` |
| `eits_vfb_rgb565_triple_720p` | `EITS_VFB_RGB565_TRIPLE_720P` | `video_frame_buffer` | CÓ | `vfb_rgb565_triple_720p_fpg676/eits_vfb_rgb565_triple_720p.ipc` |
| `eits_neural_pll` | `EITS_NEURAL_PLL` | `clock_plladv (derived)` | CÓ | `soc/rtl/(hand-derived)` |

## eits_ae350_pll_800_50_50 — `EITS_AE350_PLL_800_50_50`

- Loại: `clock_plladv`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `ae350_pll_800_50_50_fpg676/eits_ae350_pll_800_50_50.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_ae350_pll_800_50_50` |
| `ipc_version` | `4` |
| `module` | `EITS_AE350_PLL_800_50_50` |
| `target_device` | `gw5ast138b-007` |
| `type` | `clock_plladv` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `AdvancedMode` | `false` |
| `ClkfbDivideFactorDynamic` | `true` |
| `ClkfbDivideFactorDynamicValue` | `1` |
| `ClkfbDivideFactorStatic` | `false` |
| `ClkfbDivideFactorStaticValue` | `1` |
| `ClkfbInternal` | `true` |
| `ClkfboutExpectedFrequency` | `400` |
| `ClkfboutTolerance` | `0.0` |
| `ClkfboutVCODivideFactorDynamic` | `true` |
| `ClkfboutVCODivideFactorDynamicValue` | `8` |
| `ClkfboutVCODivideFactorStatic` | `false` |
| `ClkfboutVCODivideFactorStaticValue` | `16` |
| `ClkfboutVCOFractionalDivideFactorDynamicValue` | `0` |
| `ClkfboutVCOFractionalDivideFactorStaticValue` | `0` |
| `ClkinClockFrequency` | `50` |
| `ClkinDividerFactorDynamic` | `true` |
| `ClkinDividerFactorStatic` | `false` |
| `ClkinDividerFactorStaticValue` | `1` |
| `ClkinDividerReset` | `false` |
| `Clkou1BPhaseStatic` | `true` |
| `Clkou2BPhaseStatic` | `true` |
| `Clkou3BPhaseStatic` | `true` |
| `Clkout0Bypass` | `false` |
| `Clkout0DutyCycleDynamic` | `false` |
| `Clkout0DutyCycleDynamicValue` | `0` |
| `Clkout0DutyCycleStatic` | `true` |
| `Clkout0DutyTrimDynamic` | `false` |
| `Clkout0DutyTrimStatic` | `true` |
| `Clkout0DutyTrimStaticFalling` | `false` |
| `Clkout0DutyTrimStaticRising` | `true` |
| `Clkout0DutyTrimStaticStep` | `0` |
| `Clkout0ExpectedFrequency` | `50` |
| `Clkout0PhaseDynamic` | `false` |
| `Clkout0PhaseStatic` | `true` |
| `Clkout0PhaseStaticValue` | `0` |
| `Clkout0Tolerance` | `0.0` |
| `Clkout0VCODivideFactorDynamic` | `true` |
| `Clkout0VCODivideFactorDynamicValue` | `8` |
| `Clkout0VCODivideFactorStatic` | `false` |
| `Clkout0VCODivideFactorStaticValue` | `16` |
| `Clkout0VCOFractionalDivideFactorDynamicValue` | `0` |
| `Clkout0VCOFractionalDivideFactorStaticValue` | `0` |
| `Clkout1Bypass` | `false` |
| `Clkout1DutyCycleDynamic` | `false` |
| `Clkout1DutyCycleDynamicValue` | `0` |
| `Clkout1DutyCycleStatic` | `true` |
| `Clkout1DutyTrimDynamic` | `false` |
| `Clkout1DutyTrimStatic` | `true` |
| `Clkout1DutyTrimStaticFalling` | `false` |
| `Clkout1DutyTrimStaticRising` | `true` |
| `Clkout1DutyTrimStaticStep` | `0` |
| `Clkout1ExpectedFrequency` | `800` |
| `Clkout1PhaseDynamic` | `false` |
| `Clkout1PhaseStaticValue` | `0` |
| `Clkout1Tolerance` | `0.0` |
| `Clkout1VCODivideFactorDynamic` | `true` |
| `Clkout1VCODivideFactorDynamicValue` | `8` |
| `Clkout1VCODivideFactorStatic` | `false` |
| `Clkout1VCODivideFactorStaticValue` | `1` |
| `Clkout2Bypass` | `false` |
| `Clkout2DutyCycleDynamic` | `false` |
| `Clkout2DutyCycleDynamicValue` | `0` |
| `Clkout2DutyCycleStatic` | `true` |
| `Clkout2DutyTrimDynamic` | `false` |
| `Clkout2DutyTrimStatic` | `true` |
| `Clkout2DutyTrimStaticFalling` | `false` |
| `Clkout2DutyTrimStaticRising` | `true` |
| `Clkout2DutyTrimStaticStep` | `0` |
| `Clkout2ExpectedFrequency` | `50` |
| `Clkout2PhaseDynamic` | `false` |
| `Clkout2PhaseStaticValue` | `0` |
| `Clkout2Tolerance` | `0.0` |
| `Clkout2VCODivideFactorDynamic` | `true` |
| `Clkout2VCODivideFactorDynamicValue` | `8` |
| `Clkout2VCODivideFactorStatic` | `false` |
| `Clkout2VCODivideFactorStaticValue` | `16` |
| `Clkout3Bypass` | `false` |
| `Clkout3DutyCycleDynamic` | `false` |
| `Clkout3DutyCycleDynamicValue` | `0` |
| `Clkout3DutyCycleStatic` | `true` |
| `Clkout3DutyTrimDynamic` | `false` |
| `Clkout3DutyTrimStatic` | `true` |
| `Clkout3DutyTrimStaticFalling` | `false` |
| `Clkout3DutyTrimStaticRising` | `true` |
| `Clkout3DutyTrimStaticStep` | `0` |
| `Clkout3ExpectedFrequency` | `400` |
| `Clkout3PhaseDynamic` | `false` |
| `Clkout3PhaseStaticValue` | `0` |
| `Clkout3Tolerance` | `0.0` |
| `Clkout3VCODivideFactorDynamic` | `true` |
| `Clkout3VCODivideFactorDynamicValue` | `8` |
| `Clkout3VCODivideFactorStatic` | `false` |
| `Clkout3VCODivideFactorStaticValue` | `8` |
| `Clkout4Bypass` | `false` |
| `Clkout4DutyCycleDynamic` | `false` |
| `Clkout4DutyCycleDynamicValue` | `0` |
| `Clkout4DutyCycleStatic` | `true` |
| `Clkout4ExpectedFrequency` | `400` |
| `Clkout4PhaseDynamic` | `false` |
| `Clkout4PhaseStatic` | `true` |
| `Clkout4PhaseStaticValue` | `0` |
| `Clkout4Tolerance` | `0.0` |
| `Clkout4VCODivideFactorDynamic` | `true` |
| `Clkout4VCODivideFactorDynamicValue` | `8` |
| `Clkout4VCODivideFactorStatic` | `false` |
| `Clkout4VCODivideFactorStaticValue` | `8` |
| `Clkout5Bypass` | `false` |
| `Clkout5DutyCycleDynamic` | `false` |
| `Clkout5DutyCycleDynamicValue` | `0` |
| `Clkout5DutyCycleStatic` | `true` |
| `Clkout5ExpectedFrequency` | `400` |
| `Clkout5PhaseDynamic` | `false` |
| `Clkout5PhaseStatic` | `true` |
| `Clkout5PhaseStaticValue` | `0` |
| `Clkout5Tolerance` | `0.0` |
| `Clkout5VCODivideFactorDynamic` | `true` |
| `Clkout5VCODivideFactorDynamicValue` | `8` |
| `Clkout5VCODivideFactorStatic` | `false` |
| `Clkout5VCODivideFactorStaticValue` | `8` |
| `Clkout6Bypass` | `false` |
| `Clkout6DutyCycleDynamic` | `false` |
| `Clkout6DutyCycleDynamicValue` | `0` |
| `Clkout6DutyCycleStatic` | `true` |
| `Clkout6ExpectedFrequency` | `400` |
| `Clkout6PhaseDynamic` | `false` |
| `Clkout6PhaseStatic` | `true` |
| `Clkout6PhaseStaticValue` | `0` |
| `Clkout6Tolerance` | `0.0` |
| `Clkout6VCODivideFactorDynamic` | `true` |
| `Clkout6VCODivideFactorDynamicValue` | `8` |
| `Clkout6VCODivideFactorStatic` | `false` |
| `Clkout6VCODivideFactorStaticValue` | `8` |
| `ClkoutDividerReset` | `false` |
| `ClockEnablePorts` | `true` |
| `EnableCascade` | `false` |
| `EnableClkfbout` | `false` |
| `EnableClkout0Divider` | `false` |
| `EnableClkout1` | `true` |
| `EnableClkout1Divider` | `false` |
| `EnableClkout2` | `true` |
| `EnableClkout2Divider` | `false` |
| `EnableClkout3` | `false` |
| `EnableClkout3Divider` | `false` |
| `EnableClkout4` | `false` |
| `EnableClkout4Divider` | `false` |
| `EnableClkout5` | `false` |
| `EnableClkout5Divider` | `false` |
| `EnableClkout6` | `false` |
| `EnableClkout6Divider` | `false` |
| `EnableLock` | `true` |
| `EnableSsc` | `false` |
| `GeneralMode` | `true` |
| `ICPSELDynamic` | `true` |
| `ICPSELStatic` | `false` |
| `ICPSELStaticValue` | `ICP1` |
| `Initialization_Clock_Frequency` | `50` |
| `LANG` | `0` |
| `LPFCAPStaticValue` | `C0` |
| `LPFRESStaticValue` | `X` |
| `LPFSELDynamic` | `true` |
| `LPFSELStatic` | `false` |
| `PLLPowerDown` | `false` |
| `PLLReset` | `true` |
| `clkfbExternal` | `false` |
| `clkfbExternalValue` | `` |

## riscv_ae350_soc — `RiscV_AE350_SOC_Top`

- Loại: `riscv_ae350_soc`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `ae350_soc_product_fpg676/riscv_ae350_soc.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `riscv_ae350_soc` |
| `ipc_version` | `4` |
| `module` | `RiscV_AE350_SOC_Top` |
| `target_device` | `gw5ast138b-007` |
| `type` | `riscv_ae350_soc` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `CustomizedDataMemory` | `true` |
| `CustomizedInstructionMemory` | `false` |
| `DDR3DataMemory` | `false` |
| `DtcmDataMemory` | `false` |
| `EMBEDDED_MEMORY_SUBSYSTEM` | `true` |
| `ENABLE_CUSTOMIZED_DATA` | `true` |
| `ENABLE_CUSTOMIZED_INSTRUCTION` | `false` |
| `ENABLE_DDR3` | `false` |
| `ENABLE_DMAC` | `true` |
| `ENABLE_DTCM` | `false` |
| `ENABLE_EXTENDED_AHB_MASTER` | `false` |
| `ENABLE_EXTENDED_AHB_SLAVE` | `true` |
| `ENABLE_EXTENDED_APB_SLAVE` | `false` |
| `ENABLE_GPIO` | `true` |
| `ENABLE_GPIO_IO_PORTS` | `true` |
| `ENABLE_I2C` | `true` |
| `ENABLE_I2C_IO_PORTS` | `false` |
| `ENABLE_ITCM` | `false` |
| `ENABLE_PIT` | `false` |
| `ENABLE_PLIC` | `true` |
| `ENABLE_RTC` | `true` |
| `ENABLE_SMU` | `false` |
| `ENABLE_SPI` | `false` |
| `ENABLE_SPI2_IO_PORTS` | `false` |
| `ENABLE_SPI_FLASH` | `true` |
| `ENABLE_UART1` | `false` |
| `ENABLE_UART2` | `true` |
| `ENABLE_WDT` | `true` |
| `EXTENDED_MEMORY_SUBSYSTEM` | `false` |
| `Embedded_DATA_MEMORY` | `false` |
| `Extended_DATA_MEMORY` | `true` |
| `FlashRegisterRWMode` | `false` |
| `ITCM_Initialization_AbsolutePath` | `/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/ipcore/RiscV_AE350_SOC/data/itcm_initial` |
| `ItcmInstructionMemory` | `false` |
| `LANG` | `0` |
| `PWM_CHANNEL_0` | `false` |
| `PWM_CHANNEL_1` | `false` |
| `PWM_CHANNEL_2` | `false` |
| `PWM_CHANNEL_3` | `false` |
| `SpiFlashInstructionMemory` | `true` |
| `Synthesis_tool` | `GowinSynthesis` |
| `createin_path` | `/Users/m1/Documents/1/ICDC/EyeInTheSky/Hardware/FPGA/ip/gowin/ae350_soc_product_fpg676` |
| `customizedDDR3Setttings` | `false` |
| `dataMem` | `true` |
| `defaultDDR3Setttings` | `true` |
| `insMem` | `true` |
| `sharedDdr3RWMode` | `false` |

## eits_camera_line_sdp — `EITS_CAMERA_LINE_SDP`

- Loại: `sdp`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `camera_line_sdp_4096x16_fpg676/eits_camera_line_sdp.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_camera_line_sdp` |
| `ipc_version` | `4` |
| `module` | `EITS_CAMERA_LINE_SDP` |
| `target_device` | `gw5ast138b-007` |
| `type` | `sdp` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `BYTE_SIZE` | `0` |
| `DEPTH_A` | `4096` |
| `DEPTH_B` | `4096` |
| `LANG` | `0` |
| `READ` | `0` |
| `RESET_MODE` | `true` |
| `WIDTH_A` | `16` |
| `WIDTH_B` | `16` |

## eits_ddr3_hynix_400m — `EITS_DDR3_HYNIX_400M`

- Loại: `ddr3`; phiên bản: `3.0`; dùng trong V2B: **CÓ**
- Nguồn: `ddr3_hynix_400m_fpg676/eits_ddr3_hynix_400m.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_ddr3_hynix_400m` |
| `ipc_version` | `4` |
| `module` | `EITS_DDR3_HYNIX_400M` |
| `target_device` | `gw5ast138b-007` |
| `type` | `ddr3` |
| `version` | `3.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `ADDITIVE_LATENCY` | `0` |
| `ADDR_CMD_MODE` | `0` |
| `ARBITRATION_MODE` | `Mode4` |
| `AXI4_INTERFACE` | `false` |
| `AXI_BSRAM` | `true` |
| `AXI_REG` | `false` |
| `AXI_SSRAM` | `false` |
| `BURST_MODE` | `1` |
| `BURST_TYPE` | `0` |
| `CAS_LATENCY` | `1` |
| `CLK_RATIO` | `1:4` |
| `COL_ADDR` | `0` |
| `CW_LATENCY` | `0` |
| `DEBUG_PARAMETER_ENABLE` | `false` |
| `DEBUG_PORT_ENABLE` | `false` |
| `DQ_WIDTH` | `3` |
| `DRAM_WIDTH` | `1` |
| `ECC` | `false` |
| `ID_WIDTH` | `4` |
| `LANG` | `0` |
| `MC_BSRAM` | `true` |
| `MC_REG` | `false` |
| `MC_SSRAM` | `false` |
| `MEMORY_CLK` | `400` |
| `MEMORY_TYPE` | `0` |
| `OUTPUT_DRV` | `0` |
| `PARAMETER1` | `5` |
| `PARAMETER2` | `6` |
| `PARAMETER3` | `40` |
| `PARAMETER4` | `40` |
| `RANK_ADDR` | `1` |
| `ROW_ADDR` | `3` |
| `RTT_NOM` | `4` |
| `RTT_WR` | `0` |
| `SIM` | `false` |
| `Synthesis_tool` | `GowinSynthesis` |
| `USER_FLASH` | `false` |
| `USER_INTERFACE` | `Controller` |
| `WRITE_RECOVERY` | `1` |
| `tCKE` | `10000` |
| `tDLLK` | `512` |
| `tFAW` | `40000` |
| `tRAS` | `37500` |
| `tRC` | `55000` |
| `tRCD` | `15000` |
| `tREFI` | `7800000` |
| `tRFC` | `260000` |
| `tRP` | `15000` |
| `tRRD` | `10000` |
| `tRTP` | `7500` |
| `tWTR` | `7500` |

## eits_dvi_tx_720p60 — `EITS_DVI_TX_720P60`

- Loại: `dvi_tx`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `dvi_tx_720p60_fpg676/eits_dvi_tx_720p60.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_dvi_tx_720p60` |
| `ipc_version` | `4` |
| `module` | `EITS_DVI_TX_720P60` |
| `target_device` | `gw5ast138b-007` |
| `type` | `dvi_tx` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `ELVDS` | `false` |
| `LANG` | `0` |
| `Synthesis_tool` | `GowinSynthesis` |
| `TLVDS` | `true` |

## gowin_pll_400M — `Gowin_PLL`

- Loại: `clock_plladv`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `main_pll_24_40_400_fpg676/gowin_pll_400M.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `gowin_pll_400M` |
| `ipc_version` | `4` |
| `module` | `Gowin_PLL` |
| `target_device` | `gw5ast138b-007` |
| `type` | `clock_plladv` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `AdvancedMode` | `false` |
| `ClkfbDivideFactorDynamic` | `true` |
| `ClkfbDivideFactorDynamicValue` | `1` |
| `ClkfbDivideFactorStatic` | `false` |
| `ClkfbDivideFactorStaticValue` | `1` |
| `ClkfbInternal` | `true` |
| `ClkfboutExpectedFrequency` | `400` |
| `ClkfboutTolerance` | `0.0` |
| `ClkfboutVCODivideFactorDynamic` | `true` |
| `ClkfboutVCODivideFactorDynamicValue` | `8` |
| `ClkfboutVCODivideFactorStatic` | `false` |
| `ClkfboutVCODivideFactorStaticValue` | `24` |
| `ClkfboutVCOFractionalDivideFactorDynamicValue` | `0` |
| `ClkfboutVCOFractionalDivideFactorStaticValue` | `0` |
| `ClkinClockFrequency` | `50` |
| `ClkinDividerFactorDynamic` | `true` |
| `ClkinDividerFactorStatic` | `false` |
| `ClkinDividerFactorStaticValue` | `1` |
| `ClkinDividerReset` | `false` |
| `Clkou1BPhaseStatic` | `true` |
| `Clkou2BPhaseStatic` | `true` |
| `Clkou3BPhaseStatic` | `true` |
| `Clkout0Bypass` | `false` |
| `Clkout0DutyCycleDynamic` | `false` |
| `Clkout0DutyCycleDynamicValue` | `0` |
| `Clkout0DutyCycleStatic` | `true` |
| `Clkout0DutyTrimDynamic` | `false` |
| `Clkout0DutyTrimStatic` | `true` |
| `Clkout0DutyTrimStaticFalling` | `false` |
| `Clkout0DutyTrimStaticRising` | `true` |
| `Clkout0DutyTrimStaticStep` | `0` |
| `Clkout0ExpectedFrequency` | `24` |
| `Clkout0PhaseDynamic` | `false` |
| `Clkout0PhaseStatic` | `true` |
| `Clkout0PhaseStaticValue` | `0` |
| `Clkout0Tolerance` | `0.0` |
| `Clkout0VCODivideFactorDynamic` | `true` |
| `Clkout0VCODivideFactorDynamicValue` | `8` |
| `Clkout0VCODivideFactorStatic` | `false` |
| `Clkout0VCODivideFactorStaticValue` | `50` |
| `Clkout0VCOFractionalDivideFactorDynamicValue` | `0` |
| `Clkout0VCOFractionalDivideFactorStaticValue` | `0` |
| `Clkout1Bypass` | `false` |
| `Clkout1DutyCycleDynamic` | `false` |
| `Clkout1DutyCycleDynamicValue` | `0` |
| `Clkout1DutyCycleStatic` | `true` |
| `Clkout1DutyTrimDynamic` | `false` |
| `Clkout1DutyTrimStatic` | `true` |
| `Clkout1DutyTrimStaticFalling` | `false` |
| `Clkout1DutyTrimStaticRising` | `true` |
| `Clkout1DutyTrimStaticStep` | `0` |
| `Clkout1ExpectedFrequency` | `40` |
| `Clkout1PhaseDynamic` | `false` |
| `Clkout1PhaseStaticValue` | `0` |
| `Clkout1Tolerance` | `0.0` |
| `Clkout1VCODivideFactorDynamic` | `true` |
| `Clkout1VCODivideFactorDynamicValue` | `8` |
| `Clkout1VCODivideFactorStatic` | `false` |
| `Clkout1VCODivideFactorStaticValue` | `30` |
| `Clkout2Bypass` | `false` |
| `Clkout2DutyCycleDynamic` | `false` |
| `Clkout2DutyCycleDynamicValue` | `0` |
| `Clkout2DutyCycleStatic` | `true` |
| `Clkout2DutyTrimDynamic` | `false` |
| `Clkout2DutyTrimStatic` | `true` |
| `Clkout2DutyTrimStaticFalling` | `false` |
| `Clkout2DutyTrimStaticRising` | `true` |
| `Clkout2DutyTrimStaticStep` | `0` |
| `Clkout2ExpectedFrequency` | `400` |
| `Clkout2PhaseDynamic` | `false` |
| `Clkout2PhaseStaticValue` | `0` |
| `Clkout2Tolerance` | `0.0` |
| `Clkout2VCODivideFactorDynamic` | `true` |
| `Clkout2VCODivideFactorDynamicValue` | `8` |
| `Clkout2VCODivideFactorStatic` | `false` |
| `Clkout2VCODivideFactorStaticValue` | `3` |
| `Clkout3Bypass` | `false` |
| `Clkout3DutyCycleDynamic` | `false` |
| `Clkout3DutyCycleDynamicValue` | `0` |
| `Clkout3DutyCycleStatic` | `true` |
| `Clkout3DutyTrimDynamic` | `false` |
| `Clkout3DutyTrimStatic` | `true` |
| `Clkout3DutyTrimStaticFalling` | `false` |
| `Clkout3DutyTrimStaticRising` | `true` |
| `Clkout3DutyTrimStaticStep` | `0` |
| `Clkout3ExpectedFrequency` | `400` |
| `Clkout3PhaseDynamic` | `false` |
| `Clkout3PhaseStaticValue` | `0` |
| `Clkout3Tolerance` | `0.0` |
| `Clkout3VCODivideFactorDynamic` | `true` |
| `Clkout3VCODivideFactorDynamicValue` | `8` |
| `Clkout3VCODivideFactorStatic` | `false` |
| `Clkout3VCODivideFactorStaticValue` | `8` |
| `Clkout4Bypass` | `false` |
| `Clkout4DutyCycleDynamic` | `false` |
| `Clkout4DutyCycleDynamicValue` | `0` |
| `Clkout4DutyCycleStatic` | `true` |
| `Clkout4ExpectedFrequency` | `400` |
| `Clkout4PhaseDynamic` | `false` |
| `Clkout4PhaseStatic` | `true` |
| `Clkout4PhaseStaticValue` | `0` |
| `Clkout4Tolerance` | `0.0` |
| `Clkout4VCODivideFactorDynamic` | `true` |
| `Clkout4VCODivideFactorDynamicValue` | `8` |
| `Clkout4VCODivideFactorStatic` | `false` |
| `Clkout4VCODivideFactorStaticValue` | `8` |
| `Clkout5Bypass` | `false` |
| `Clkout5DutyCycleDynamic` | `false` |
| `Clkout5DutyCycleDynamicValue` | `0` |
| `Clkout5DutyCycleStatic` | `true` |
| `Clkout5ExpectedFrequency` | `400` |
| `Clkout5PhaseDynamic` | `false` |
| `Clkout5PhaseStatic` | `true` |
| `Clkout5PhaseStaticValue` | `0` |
| `Clkout5Tolerance` | `0.0` |
| `Clkout5VCODivideFactorDynamic` | `true` |
| `Clkout5VCODivideFactorDynamicValue` | `8` |
| `Clkout5VCODivideFactorStatic` | `false` |
| `Clkout5VCODivideFactorStaticValue` | `8` |
| `Clkout6Bypass` | `false` |
| `Clkout6DutyCycleDynamic` | `false` |
| `Clkout6DutyCycleDynamicValue` | `0` |
| `Clkout6DutyCycleStatic` | `true` |
| `Clkout6ExpectedFrequency` | `400` |
| `Clkout6PhaseDynamic` | `false` |
| `Clkout6PhaseStatic` | `true` |
| `Clkout6PhaseStaticValue` | `0` |
| `Clkout6Tolerance` | `0.0` |
| `Clkout6VCODivideFactorDynamic` | `true` |
| `Clkout6VCODivideFactorDynamicValue` | `8` |
| `Clkout6VCODivideFactorStatic` | `false` |
| `Clkout6VCODivideFactorStaticValue` | `8` |
| `ClkoutDividerReset` | `false` |
| `ClockEnablePorts` | `true` |
| `EnableCascade` | `false` |
| `EnableClkfbout` | `false` |
| `EnableClkout0Divider` | `false` |
| `EnableClkout1` | `true` |
| `EnableClkout1Divider` | `false` |
| `EnableClkout2` | `true` |
| `EnableClkout2Divider` | `false` |
| `EnableClkout3` | `false` |
| `EnableClkout3Divider` | `false` |
| `EnableClkout4` | `false` |
| `EnableClkout4Divider` | `false` |
| `EnableClkout5` | `false` |
| `EnableClkout5Divider` | `false` |
| `EnableClkout6` | `false` |
| `EnableClkout6Divider` | `false` |
| `EnableLock` | `true` |
| `EnableSsc` | `false` |
| `GeneralMode` | `true` |
| `ICPSELDynamic` | `true` |
| `ICPSELStatic` | `false` |
| `ICPSELStaticValue` | `ICP1` |
| `Initialization_Clock_Frequency` | `50` |
| `LANG` | `0` |
| `LPFCAPStaticValue` | `C0` |
| `LPFRESStaticValue` | `X` |
| `LPFSELDynamic` | `true` |
| `LPFSELStatic` | `false` |
| `PLLPowerDown` | `false` |
| `PLLReset` | `true` |
| `clkfbExternal` | `false` |
| `clkfbExternalValue` | `` |

## eits_tmds_pll1 — `EITS_TMDS_PLL1`

- Loại: `clock_plladv`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `tmds_pll1_fpg676/eits_tmds_pll1.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_tmds_pll1` |
| `ipc_version` | `4` |
| `module` | `EITS_TMDS_PLL1` |
| `target_device` | `gw5ast138b-007` |
| `type` | `clock_plladv` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `AdvancedMode` | `true` |
| `ClkfbDivideFactorDynamic` | `false` |
| `ClkfbDivideFactorDynamicValue` | `1` |
| `ClkfbDivideFactorStatic` | `true` |
| `ClkfbDivideFactorStaticValue` | `2` |
| `ClkfbInternal` | `true` |
| `ClkfboutExpectedFrequency` | `400` |
| `ClkfboutTolerance` | `0.0` |
| `ClkfboutVCODivideFactorDynamic` | `false` |
| `ClkfboutVCODivideFactorDynamicValue` | `8` |
| `ClkfboutVCODivideFactorStatic` | `true` |
| `ClkfboutVCODivideFactorStaticValue` | `11` |
| `ClkfboutVCOFractionalDivideFactorDynamicValue` | `0` |
| `ClkfboutVCOFractionalDivideFactorStaticValue` | `1` |
| `ClkinClockFrequency` | `50` |
| `ClkinDividerFactorDynamic` | `false` |
| `ClkinDividerFactorStatic` | `true` |
| `ClkinDividerFactorStaticValue` | `1` |
| `ClkinDividerReset` | `false` |
| `Clkou1BPhaseStatic` | `true` |
| `Clkou2BPhaseStatic` | `true` |
| `Clkou3BPhaseStatic` | `true` |
| `Clkout0Bypass` | `false` |
| `Clkout0DutyCycleDynamic` | `false` |
| `Clkout0DutyCycleDynamicValue` | `0` |
| `Clkout0DutyCycleStatic` | `true` |
| `Clkout0DutyTrimDynamic` | `false` |
| `Clkout0DutyTrimStatic` | `true` |
| `Clkout0DutyTrimStaticFalling` | `false` |
| `Clkout0DutyTrimStaticRising` | `true` |
| `Clkout0DutyTrimStaticStep` | `0` |
| `Clkout0ExpectedFrequency` | `400` |
| `Clkout0PhaseDynamic` | `false` |
| `Clkout0PhaseStatic` | `true` |
| `Clkout0PhaseStaticValue` | `0` |
| `Clkout0Tolerance` | `0.0` |
| `Clkout0VCODivideFactorDynamic` | `false` |
| `Clkout0VCODivideFactorDynamicValue` | `8` |
| `Clkout0VCODivideFactorStatic` | `true` |
| `Clkout0VCODivideFactorStaticValue` | `3` |
| `Clkout0VCOFractionalDivideFactorDynamicValue` | `0` |
| `Clkout0VCOFractionalDivideFactorStaticValue` | `0` |
| `Clkout1Bypass` | `false` |
| `Clkout1DutyCycleDynamic` | `false` |
| `Clkout1DutyCycleDynamicValue` | `0` |
| `Clkout1DutyCycleStatic` | `true` |
| `Clkout1DutyTrimDynamic` | `false` |
| `Clkout1DutyTrimStatic` | `true` |
| `Clkout1DutyTrimStaticFalling` | `false` |
| `Clkout1DutyTrimStaticRising` | `true` |
| `Clkout1DutyTrimStaticStep` | `0` |
| `Clkout1ExpectedFrequency` | `400` |
| `Clkout1PhaseDynamic` | `false` |
| `Clkout1PhaseStaticValue` | `0` |
| `Clkout1Tolerance` | `0.0` |
| `Clkout1VCODivideFactorDynamic` | `false` |
| `Clkout1VCODivideFactorDynamicValue` | `8` |
| `Clkout1VCODivideFactorStatic` | `true` |
| `Clkout1VCODivideFactorStaticValue` | `15` |
| `Clkout2Bypass` | `false` |
| `Clkout2DutyCycleDynamic` | `false` |
| `Clkout2DutyCycleDynamicValue` | `0` |
| `Clkout2DutyCycleStatic` | `true` |
| `Clkout2DutyTrimDynamic` | `false` |
| `Clkout2DutyTrimStatic` | `true` |
| `Clkout2DutyTrimStaticFalling` | `false` |
| `Clkout2DutyTrimStaticRising` | `true` |
| `Clkout2DutyTrimStaticStep` | `0` |
| `Clkout2ExpectedFrequency` | `400` |
| `Clkout2PhaseDynamic` | `false` |
| `Clkout2PhaseStaticValue` | `0` |
| `Clkout2Tolerance` | `0.0` |
| `Clkout2VCODivideFactorDynamic` | `true` |
| `Clkout2VCODivideFactorDynamicValue` | `8` |
| `Clkout2VCODivideFactorStatic` | `false` |
| `Clkout2VCODivideFactorStaticValue` | `8` |
| `Clkout3Bypass` | `false` |
| `Clkout3DutyCycleDynamic` | `false` |
| `Clkout3DutyCycleDynamicValue` | `0` |
| `Clkout3DutyCycleStatic` | `true` |
| `Clkout3DutyTrimDynamic` | `false` |
| `Clkout3DutyTrimStatic` | `true` |
| `Clkout3DutyTrimStaticFalling` | `false` |
| `Clkout3DutyTrimStaticRising` | `true` |
| `Clkout3DutyTrimStaticStep` | `0` |
| `Clkout3ExpectedFrequency` | `400` |
| `Clkout3PhaseDynamic` | `false` |
| `Clkout3PhaseStaticValue` | `0` |
| `Clkout3Tolerance` | `0.0` |
| `Clkout3VCODivideFactorDynamic` | `true` |
| `Clkout3VCODivideFactorDynamicValue` | `8` |
| `Clkout3VCODivideFactorStatic` | `false` |
| `Clkout3VCODivideFactorStaticValue` | `8` |
| `Clkout4Bypass` | `false` |
| `Clkout4DutyCycleDynamic` | `false` |
| `Clkout4DutyCycleDynamicValue` | `0` |
| `Clkout4DutyCycleStatic` | `true` |
| `Clkout4ExpectedFrequency` | `400` |
| `Clkout4PhaseDynamic` | `false` |
| `Clkout4PhaseStatic` | `true` |
| `Clkout4PhaseStaticValue` | `0` |
| `Clkout4Tolerance` | `0.0` |
| `Clkout4VCODivideFactorDynamic` | `true` |
| `Clkout4VCODivideFactorDynamicValue` | `8` |
| `Clkout4VCODivideFactorStatic` | `false` |
| `Clkout4VCODivideFactorStaticValue` | `8` |
| `Clkout5Bypass` | `false` |
| `Clkout5DutyCycleDynamic` | `false` |
| `Clkout5DutyCycleDynamicValue` | `0` |
| `Clkout5DutyCycleStatic` | `true` |
| `Clkout5ExpectedFrequency` | `400` |
| `Clkout5PhaseDynamic` | `false` |
| `Clkout5PhaseStatic` | `true` |
| `Clkout5PhaseStaticValue` | `0` |
| `Clkout5Tolerance` | `0.0` |
| `Clkout5VCODivideFactorDynamic` | `true` |
| `Clkout5VCODivideFactorDynamicValue` | `8` |
| `Clkout5VCODivideFactorStatic` | `false` |
| `Clkout5VCODivideFactorStaticValue` | `8` |
| `Clkout6Bypass` | `false` |
| `Clkout6DutyCycleDynamic` | `false` |
| `Clkout6DutyCycleDynamicValue` | `0` |
| `Clkout6DutyCycleStatic` | `true` |
| `Clkout6ExpectedFrequency` | `400` |
| `Clkout6PhaseDynamic` | `false` |
| `Clkout6PhaseStatic` | `true` |
| `Clkout6PhaseStaticValue` | `0` |
| `Clkout6Tolerance` | `0.0` |
| `Clkout6VCODivideFactorDynamic` | `true` |
| `Clkout6VCODivideFactorDynamicValue` | `8` |
| `Clkout6VCODivideFactorStatic` | `false` |
| `Clkout6VCODivideFactorStaticValue` | `8` |
| `ClkoutDividerReset` | `false` |
| `ClockEnablePorts` | `false` |
| `EnableCascade` | `false` |
| `EnableClkfbout` | `false` |
| `EnableClkout0Divider` | `false` |
| `EnableClkout1` | `true` |
| `EnableClkout1Divider` | `false` |
| `EnableClkout2` | `false` |
| `EnableClkout2Divider` | `false` |
| `EnableClkout3` | `false` |
| `EnableClkout3Divider` | `false` |
| `EnableClkout4` | `false` |
| `EnableClkout4Divider` | `false` |
| `EnableClkout5` | `false` |
| `EnableClkout5Divider` | `false` |
| `EnableClkout6` | `false` |
| `EnableClkout6Divider` | `false` |
| `EnableLock` | `true` |
| `EnableSsc` | `false` |
| `GeneralMode` | `false` |
| `ICPSELDynamic` | `true` |
| `ICPSELStatic` | `false` |
| `ICPSELStaticValue` | `ICP1` |
| `Initialization_Clock_Frequency` | `50` |
| `LANG` | `0` |
| `LPFCAPStaticValue` | `C0` |
| `LPFRESStaticValue` | `X` |
| `LPFSELDynamic` | `true` |
| `LPFSELStatic` | `false` |
| `PLLPowerDown` | `false` |
| `PLLReset` | `true` |
| `clkfbExternal` | `false` |
| `clkfbExternalValue` | `CLKOUT0` |

## TMDS_PLL_60HZ — `TMDS_PLL`

- Loại: `clock_plladv`; phiên bản: `1.0`; dùng trong V2B: **KHÔNG**
- Nguồn: `tmds_pll_60hz_fpg676/TMDS_PLL_60HZ.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `TMDS_PLL_60HZ` |
| `ipc_version` | `4` |
| `module` | `TMDS_PLL` |
| `target_device` | `gw5ast138b-007` |
| `type` | `clock_plladv` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `AdvancedMode` | `true` |
| `ClkfbDivideFactorDynamic` | `false` |
| `ClkfbDivideFactorDynamicValue` | `1` |
| `ClkfbDivideFactorStatic` | `true` |
| `ClkfbDivideFactorStaticValue` | `1` |
| `ClkfbInternal` | `true` |
| `ClkfboutExpectedFrequency` | `400` |
| `ClkfboutTolerance` | `0.0` |
| `ClkfboutVCODivideFactorDynamic` | `false` |
| `ClkfboutVCODivideFactorDynamicValue` | `8` |
| `ClkfboutVCODivideFactorStatic` | `true` |
| `ClkfboutVCODivideFactorStaticValue` | `37` |
| `ClkfboutVCOFractionalDivideFactorDynamicValue` | `0` |
| `ClkfboutVCOFractionalDivideFactorStaticValue` | `1` |
| `ClkinClockFrequency` | `100` |
| `ClkinDividerFactorDynamic` | `false` |
| `ClkinDividerFactorStatic` | `true` |
| `ClkinDividerFactorStaticValue` | `5` |
| `ClkinDividerReset` | `false` |
| `Clkou1BPhaseStatic` | `true` |
| `Clkou2BPhaseStatic` | `true` |
| `Clkou3BPhaseStatic` | `true` |
| `Clkout0Bypass` | `false` |
| `Clkout0DutyCycleDynamic` | `false` |
| `Clkout0DutyCycleDynamicValue` | `0` |
| `Clkout0DutyCycleStatic` | `true` |
| `Clkout0DutyTrimDynamic` | `false` |
| `Clkout0DutyTrimStatic` | `true` |
| `Clkout0DutyTrimStaticFalling` | `false` |
| `Clkout0DutyTrimStaticRising` | `true` |
| `Clkout0DutyTrimStaticStep` | `0` |
| `Clkout0ExpectedFrequency` | `371.25` |
| `Clkout0PhaseDynamic` | `false` |
| `Clkout0PhaseStatic` | `true` |
| `Clkout0PhaseStaticValue` | `0` |
| `Clkout0Tolerance` | `0.0` |
| `Clkout0VCODivideFactorDynamic` | `false` |
| `Clkout0VCODivideFactorDynamicValue` | `8` |
| `Clkout0VCODivideFactorStatic` | `true` |
| `Clkout0VCODivideFactorStaticValue` | `2` |
| `Clkout0VCOFractionalDivideFactorDynamicValue` | `0` |
| `Clkout0VCOFractionalDivideFactorStaticValue` | `0` |
| `Clkout1Bypass` | `false` |
| `Clkout1DutyCycleDynamic` | `false` |
| `Clkout1DutyCycleDynamicValue` | `0` |
| `Clkout1DutyCycleStatic` | `true` |
| `Clkout1DutyTrimDynamic` | `false` |
| `Clkout1DutyTrimStatic` | `true` |
| `Clkout1DutyTrimStaticFalling` | `false` |
| `Clkout1DutyTrimStaticRising` | `true` |
| `Clkout1DutyTrimStaticStep` | `0` |
| `Clkout1ExpectedFrequency` | `74.25` |
| `Clkout1PhaseDynamic` | `false` |
| `Clkout1PhaseStaticValue` | `0` |
| `Clkout1Tolerance` | `0.0` |
| `Clkout1VCODivideFactorDynamic` | `false` |
| `Clkout1VCODivideFactorDynamicValue` | `8` |
| `Clkout1VCODivideFactorStatic` | `true` |
| `Clkout1VCODivideFactorStaticValue` | `10` |
| `Clkout2Bypass` | `false` |
| `Clkout2DutyCycleDynamic` | `false` |
| `Clkout2DutyCycleDynamicValue` | `0` |
| `Clkout2DutyCycleStatic` | `true` |
| `Clkout2DutyTrimDynamic` | `false` |
| `Clkout2DutyTrimStatic` | `true` |
| `Clkout2DutyTrimStaticFalling` | `false` |
| `Clkout2DutyTrimStaticRising` | `true` |
| `Clkout2DutyTrimStaticStep` | `0` |
| `Clkout2ExpectedFrequency` | `400` |
| `Clkout2PhaseDynamic` | `false` |
| `Clkout2PhaseStaticValue` | `0` |
| `Clkout2Tolerance` | `0.0` |
| `Clkout2VCODivideFactorDynamic` | `true` |
| `Clkout2VCODivideFactorDynamicValue` | `8` |
| `Clkout2VCODivideFactorStatic` | `false` |
| `Clkout2VCODivideFactorStaticValue` | `8` |
| `Clkout3Bypass` | `false` |
| `Clkout3DutyCycleDynamic` | `false` |
| `Clkout3DutyCycleDynamicValue` | `0` |
| `Clkout3DutyCycleStatic` | `true` |
| `Clkout3DutyTrimDynamic` | `false` |
| `Clkout3DutyTrimStatic` | `true` |
| `Clkout3DutyTrimStaticFalling` | `false` |
| `Clkout3DutyTrimStaticRising` | `true` |
| `Clkout3DutyTrimStaticStep` | `0` |
| `Clkout3ExpectedFrequency` | `400` |
| `Clkout3PhaseDynamic` | `false` |
| `Clkout3PhaseStaticValue` | `0` |
| `Clkout3Tolerance` | `0.0` |
| `Clkout3VCODivideFactorDynamic` | `true` |
| `Clkout3VCODivideFactorDynamicValue` | `8` |
| `Clkout3VCODivideFactorStatic` | `false` |
| `Clkout3VCODivideFactorStaticValue` | `8` |
| `Clkout4Bypass` | `false` |
| `Clkout4DutyCycleDynamic` | `false` |
| `Clkout4DutyCycleDynamicValue` | `0` |
| `Clkout4DutyCycleStatic` | `true` |
| `Clkout4ExpectedFrequency` | `400` |
| `Clkout4PhaseDynamic` | `false` |
| `Clkout4PhaseStatic` | `true` |
| `Clkout4PhaseStaticValue` | `0` |
| `Clkout4Tolerance` | `0.0` |
| `Clkout4VCODivideFactorDynamic` | `true` |
| `Clkout4VCODivideFactorDynamicValue` | `8` |
| `Clkout4VCODivideFactorStatic` | `false` |
| `Clkout4VCODivideFactorStaticValue` | `8` |
| `Clkout5Bypass` | `false` |
| `Clkout5DutyCycleDynamic` | `false` |
| `Clkout5DutyCycleDynamicValue` | `0` |
| `Clkout5DutyCycleStatic` | `true` |
| `Clkout5ExpectedFrequency` | `400` |
| `Clkout5PhaseDynamic` | `false` |
| `Clkout5PhaseStatic` | `true` |
| `Clkout5PhaseStaticValue` | `0` |
| `Clkout5Tolerance` | `0.0` |
| `Clkout5VCODivideFactorDynamic` | `true` |
| `Clkout5VCODivideFactorDynamicValue` | `8` |
| `Clkout5VCODivideFactorStatic` | `false` |
| `Clkout5VCODivideFactorStaticValue` | `8` |
| `Clkout6Bypass` | `false` |
| `Clkout6DutyCycleDynamic` | `false` |
| `Clkout6DutyCycleDynamicValue` | `0` |
| `Clkout6DutyCycleStatic` | `true` |
| `Clkout6ExpectedFrequency` | `400` |
| `Clkout6PhaseDynamic` | `false` |
| `Clkout6PhaseStatic` | `true` |
| `Clkout6PhaseStaticValue` | `0` |
| `Clkout6Tolerance` | `0.0` |
| `Clkout6VCODivideFactorDynamic` | `true` |
| `Clkout6VCODivideFactorDynamicValue` | `8` |
| `Clkout6VCODivideFactorStatic` | `false` |
| `Clkout6VCODivideFactorStaticValue` | `8` |
| `ClkoutDividerReset` | `false` |
| `ClockEnablePorts` | `false` |
| `EnableCascade` | `false` |
| `EnableClkfbout` | `false` |
| `EnableClkout0Divider` | `false` |
| `EnableClkout1` | `true` |
| `EnableClkout1Divider` | `false` |
| `EnableClkout2` | `false` |
| `EnableClkout2Divider` | `false` |
| `EnableClkout3` | `false` |
| `EnableClkout3Divider` | `false` |
| `EnableClkout4` | `false` |
| `EnableClkout4Divider` | `false` |
| `EnableClkout5` | `false` |
| `EnableClkout5Divider` | `false` |
| `EnableClkout6` | `false` |
| `EnableClkout6Divider` | `false` |
| `EnableLock` | `true` |
| `EnableSsc` | `false` |
| `GeneralMode` | `false` |
| `ICPSELDynamic` | `true` |
| `ICPSELStatic` | `false` |
| `ICPSELStaticValue` | `ICP1` |
| `Initialization_Clock_Frequency` | `50` |
| `LANG` | `0` |
| `LPFCAPStaticValue` | `C0` |
| `LPFRESStaticValue` | `X` |
| `LPFSELDynamic` | `true` |
| `LPFSELStatic` | `false` |
| `PLLPowerDown` | `false` |
| `PLLReset` | `true` |
| `clkfbExternal` | `false` |
| `clkfbExternalValue` | `CLKOUT0` |

## TMDS_PREF_100 — `TMDS_PREF_100`

- Loại: `clock_plladv`; phiên bản: `1.0`; dùng trong V2B: **KHÔNG**
- Nguồn: `tmds_pll_60hz_fpg676/TMDS_PREF_100.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `TMDS_PREF_100` |
| `ipc_version` | `4` |
| `module` | `TMDS_PREF_100` |
| `target_device` | `gw5ast138b-007` |
| `type` | `clock_plladv` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `AdvancedMode` | `true` |
| `ClkfbDivideFactorDynamic` | `false` |
| `ClkfbDivideFactorDynamicValue` | `1` |
| `ClkfbDivideFactorStatic` | `true` |
| `ClkfbDivideFactorStaticValue` | `1` |
| `ClkfbInternal` | `true` |
| `ClkfboutExpectedFrequency` | `400` |
| `ClkfboutTolerance` | `0.0` |
| `ClkfboutVCODivideFactorDynamic` | `false` |
| `ClkfboutVCODivideFactorDynamicValue` | `8` |
| `ClkfboutVCODivideFactorStatic` | `true` |
| `ClkfboutVCODivideFactorStaticValue` | `16` |
| `ClkfboutVCOFractionalDivideFactorDynamicValue` | `0` |
| `ClkfboutVCOFractionalDivideFactorStaticValue` | `0` |
| `ClkinClockFrequency` | `50` |
| `ClkinDividerFactorDynamic` | `false` |
| `ClkinDividerFactorStatic` | `true` |
| `ClkinDividerFactorStaticValue` | `1` |
| `ClkinDividerReset` | `false` |
| `Clkou1BPhaseStatic` | `true` |
| `Clkou2BPhaseStatic` | `true` |
| `Clkou3BPhaseStatic` | `true` |
| `Clkout0Bypass` | `false` |
| `Clkout0DutyCycleDynamic` | `false` |
| `Clkout0DutyCycleDynamicValue` | `0` |
| `Clkout0DutyCycleStatic` | `true` |
| `Clkout0DutyTrimDynamic` | `false` |
| `Clkout0DutyTrimStatic` | `true` |
| `Clkout0DutyTrimStaticFalling` | `false` |
| `Clkout0DutyTrimStaticRising` | `true` |
| `Clkout0DutyTrimStaticStep` | `0` |
| `Clkout0ExpectedFrequency` | `100` |
| `Clkout0PhaseDynamic` | `false` |
| `Clkout0PhaseStatic` | `true` |
| `Clkout0PhaseStaticValue` | `0` |
| `Clkout0Tolerance` | `0.0` |
| `Clkout0VCODivideFactorDynamic` | `false` |
| `Clkout0VCODivideFactorDynamicValue` | `8` |
| `Clkout0VCODivideFactorStatic` | `true` |
| `Clkout0VCODivideFactorStaticValue` | `8` |
| `Clkout0VCOFractionalDivideFactorDynamicValue` | `0` |
| `Clkout0VCOFractionalDivideFactorStaticValue` | `0` |
| `Clkout1Bypass` | `false` |
| `Clkout1DutyCycleDynamic` | `false` |
| `Clkout1DutyCycleDynamicValue` | `0` |
| `Clkout1DutyCycleStatic` | `true` |
| `Clkout1DutyTrimDynamic` | `false` |
| `Clkout1DutyTrimStatic` | `true` |
| `Clkout1DutyTrimStaticFalling` | `false` |
| `Clkout1DutyTrimStaticRising` | `true` |
| `Clkout1DutyTrimStaticStep` | `0` |
| `Clkout1ExpectedFrequency` | `400` |
| `Clkout1PhaseDynamic` | `false` |
| `Clkout1PhaseStaticValue` | `0` |
| `Clkout1Tolerance` | `0.0` |
| `Clkout1VCODivideFactorDynamic` | `true` |
| `Clkout1VCODivideFactorDynamicValue` | `8` |
| `Clkout1VCODivideFactorStatic` | `false` |
| `Clkout1VCODivideFactorStaticValue` | `8` |
| `Clkout2Bypass` | `false` |
| `Clkout2DutyCycleDynamic` | `false` |
| `Clkout2DutyCycleDynamicValue` | `0` |
| `Clkout2DutyCycleStatic` | `true` |
| `Clkout2DutyTrimDynamic` | `false` |
| `Clkout2DutyTrimStatic` | `true` |
| `Clkout2DutyTrimStaticFalling` | `false` |
| `Clkout2DutyTrimStaticRising` | `true` |
| `Clkout2DutyTrimStaticStep` | `0` |
| `Clkout2ExpectedFrequency` | `400` |
| `Clkout2PhaseDynamic` | `false` |
| `Clkout2PhaseStaticValue` | `0` |
| `Clkout2Tolerance` | `0.0` |
| `Clkout2VCODivideFactorDynamic` | `true` |
| `Clkout2VCODivideFactorDynamicValue` | `8` |
| `Clkout2VCODivideFactorStatic` | `false` |
| `Clkout2VCODivideFactorStaticValue` | `8` |
| `Clkout3Bypass` | `false` |
| `Clkout3DutyCycleDynamic` | `false` |
| `Clkout3DutyCycleDynamicValue` | `0` |
| `Clkout3DutyCycleStatic` | `true` |
| `Clkout3DutyTrimDynamic` | `false` |
| `Clkout3DutyTrimStatic` | `true` |
| `Clkout3DutyTrimStaticFalling` | `false` |
| `Clkout3DutyTrimStaticRising` | `true` |
| `Clkout3DutyTrimStaticStep` | `0` |
| `Clkout3ExpectedFrequency` | `400` |
| `Clkout3PhaseDynamic` | `false` |
| `Clkout3PhaseStaticValue` | `0` |
| `Clkout3Tolerance` | `0.0` |
| `Clkout3VCODivideFactorDynamic` | `true` |
| `Clkout3VCODivideFactorDynamicValue` | `8` |
| `Clkout3VCODivideFactorStatic` | `false` |
| `Clkout3VCODivideFactorStaticValue` | `8` |
| `Clkout4Bypass` | `false` |
| `Clkout4DutyCycleDynamic` | `false` |
| `Clkout4DutyCycleDynamicValue` | `0` |
| `Clkout4DutyCycleStatic` | `true` |
| `Clkout4ExpectedFrequency` | `400` |
| `Clkout4PhaseDynamic` | `false` |
| `Clkout4PhaseStatic` | `true` |
| `Clkout4PhaseStaticValue` | `0` |
| `Clkout4Tolerance` | `0.0` |
| `Clkout4VCODivideFactorDynamic` | `true` |
| `Clkout4VCODivideFactorDynamicValue` | `8` |
| `Clkout4VCODivideFactorStatic` | `false` |
| `Clkout4VCODivideFactorStaticValue` | `8` |
| `Clkout5Bypass` | `false` |
| `Clkout5DutyCycleDynamic` | `false` |
| `Clkout5DutyCycleDynamicValue` | `0` |
| `Clkout5DutyCycleStatic` | `true` |
| `Clkout5ExpectedFrequency` | `400` |
| `Clkout5PhaseDynamic` | `false` |
| `Clkout5PhaseStatic` | `true` |
| `Clkout5PhaseStaticValue` | `0` |
| `Clkout5Tolerance` | `0.0` |
| `Clkout5VCODivideFactorDynamic` | `true` |
| `Clkout5VCODivideFactorDynamicValue` | `8` |
| `Clkout5VCODivideFactorStatic` | `false` |
| `Clkout5VCODivideFactorStaticValue` | `8` |
| `Clkout6Bypass` | `false` |
| `Clkout6DutyCycleDynamic` | `false` |
| `Clkout6DutyCycleDynamicValue` | `0` |
| `Clkout6DutyCycleStatic` | `true` |
| `Clkout6ExpectedFrequency` | `400` |
| `Clkout6PhaseDynamic` | `false` |
| `Clkout6PhaseStatic` | `true` |
| `Clkout6PhaseStaticValue` | `0` |
| `Clkout6Tolerance` | `0.0` |
| `Clkout6VCODivideFactorDynamic` | `true` |
| `Clkout6VCODivideFactorDynamicValue` | `8` |
| `Clkout6VCODivideFactorStatic` | `false` |
| `Clkout6VCODivideFactorStaticValue` | `8` |
| `ClkoutDividerReset` | `false` |
| `ClockEnablePorts` | `false` |
| `EnableCascade` | `false` |
| `EnableClkfbout` | `false` |
| `EnableClkout0Divider` | `false` |
| `EnableClkout1` | `false` |
| `EnableClkout1Divider` | `false` |
| `EnableClkout2` | `false` |
| `EnableClkout2Divider` | `false` |
| `EnableClkout3` | `false` |
| `EnableClkout3Divider` | `false` |
| `EnableClkout4` | `false` |
| `EnableClkout4Divider` | `false` |
| `EnableClkout5` | `false` |
| `EnableClkout5Divider` | `false` |
| `EnableClkout6` | `false` |
| `EnableClkout6Divider` | `false` |
| `EnableLock` | `true` |
| `EnableSsc` | `false` |
| `GeneralMode` | `false` |
| `ICPSELDynamic` | `true` |
| `ICPSELStatic` | `false` |
| `ICPSELStaticValue` | `ICP1` |
| `Initialization_Clock_Frequency` | `50` |
| `LANG` | `0` |
| `LPFCAPStaticValue` | `C0` |
| `LPFRESStaticValue` | `X` |
| `LPFSELDynamic` | `true` |
| `LPFSELStatic` | `false` |
| `PLLPowerDown` | `false` |
| `PLLReset` | `false` |
| `clkfbExternal` | `false` |
| `clkfbExternalValue` | `CLKOUT0` |

## eits_vfb_rgb565_triple_720p — `EITS_VFB_RGB565_TRIPLE_720P`

- Loại: `video_frame_buffer`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `vfb_rgb565_triple_720p_fpg676/eits_vfb_rgb565_triple_720p.ipc`

### General

| Khóa | Giá trị |
|---|---|
| `file` | `eits_vfb_rgb565_triple_720p` |
| `ipc_version` | `4` |
| `module` | `EITS_VFB_RGB565_TRIPLE_720P` |
| `target_device` | `gw5ast138b-007` |
| `type` | `video_frame_buffer` |
| `version` | `1.0` |

### Config

| Khóa | Giá trị |
|---|---|
| `Addr_Width` | `29` |
| `Burst_Number_Enable` | `false` |
| `Data_Width` | `256` |
| `Image_Size` | `00080000` |
| `LANG` | `0` |
| `Memory_Type` | `DDR3` |
| `Read_Burst_Length` | `32` |
| `Read_FIFO_Depth` | `2048` |
| `Read_Video_Width` | `16` |
| `Synthesis_tool` | `GowinSynthesis` |
| `User_Three_Frame_Buffer` | `true` |
| `Write_Burst_Length` | `32` |
| `Write_FIFO_Depth` | `2048` |
| `Write_Video_Width` | `16` |

## eits_neural_pll — `EITS_NEURAL_PLL`

- Loại: `clock_plladv (derived)`; phiên bản: `1.0`; dùng trong V2B: **CÓ**
- Nguồn: `soc/rtl/(hand-derived)`

### General

| Khóa | Giá trị |
|---|---|
| `module` | `EITS_NEURAL_PLL` |
| `type` | `clock_plladv (derived)` |

### Config

| Khóa | Giá trị |
|---|---|
| `FCLKIN` | `50` |
| `IDIV` | `1` |
| `FBDIV` | `1` |
| `MDIV` | `16` |
| `VCO_MHz` | `800` |
| `ODIV0` | `8 -> 100 MHz` |
| `ODIV1` | `16 -> 50 MHz` |
| `ODIV2` | `32 -> 25 MHz` |
| `ODIV3` | `10 -> 80 MHz` |
| `ODIV4` | `12 -> 66.667 MHz` |
| `source` | `hardware/fpga/soc/rtl/eits_neural_pll*.v` |
| `note` | `hand-derived from Gowin PLL IP; no .ipc in repo` |

