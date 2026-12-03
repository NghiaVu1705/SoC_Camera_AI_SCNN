# Exact-part main clock PLL

Status: **generated exact-part wrapper/MOD and active in
`EyeInTheSky_FPGA.gprj`; integrated timing and board qualification remain
open**.

GowinIDE 1.9.12.03 generated `PLL_ADV` 1.0 for
`GW5AST-LV138FPG676AC1/I0` (`gw5ast138b-007`, device version B,
FCPBGA676A). The public wrapper module is `Gowin_PLL`.

Frozen clock profile:

- 50 MHz input and initialization clock;
- 1.2 GHz VCO (`MDIV=24`);
- `clkout0`: 24 MHz (`ODIV0=50`) for the camera/reference domain;
- `clkout1`: 40 MHz (`ODIV1=30`) for the SNN domain;
- `clkout2`: 400 MHz (`ODIV2=3`) for the DDR3 memory clock;
- `clkout3..6` and `clkfbout`: disabled;
- reset, lock and `enclk0..2` public ports enabled.

The generated frequency tuple is metadata evidence only. Activation requires
the project-owned clock/reset wrapper, lock-qualified reset release, reviewed
PLL-site/hierarchy constraints, CDC/reset verification, exact integrated
synthesis/P&R/setup/hold checks and board frequency measurement.

| Artifact | SHA-256 |
|---|---|
| `gowin_pll_400M.ipc` | `92b747cc180602c77f71cc475b6c0e8f317bca8a45237dbb2b2c9d5c22d66918` |
| `gowin_pll_400M.mod` | `04d923d8b0382d62ba159640c3ea4e5f2c26664e5849531de800c4bc977135d4` |
| outer generated wrapper `.v` | `ccb842971445572798ec68d1c0c405775c3cdb1ec85349874ba654222bd3b9a5` |
| primitive wrapper `_mod.v` | `4da7eeb4501fc17706f42febb51add80d3fa36b4ae44c9a2d1ebbc5975d6bf58` |
| public `_mod_tmp.v` | `12fa7ae53ad4345cc36028b5636de9b5194a11dd73f2101b08f9eee87bbf3548` |
| public outer `_tmp.v` | `0167bb62fe186a3c3c7047804ed393535f713b13d18d3002fe692cd84f5e9cfa` |

Protected vendor HDL remains hash-only evidence, not a functional DV oracle.
