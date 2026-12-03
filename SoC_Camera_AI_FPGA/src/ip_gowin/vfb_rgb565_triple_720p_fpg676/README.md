# Exact-part RGB565 triple Video Frame Buffer

Status: **generated exact-part staging artifact; not active in the integrated
project**.

GowinIDE 1.9.12.03 generated Video Frame Buffer IP 2.4 for
`GW5AST-LV138FPG676AC1/I0` (`gw5ast138b-007`, device version B,
FCPBGA676A). The module is `EITS_VFB_RGB565_TRIPLE_720P`.

Frozen generator configuration:

- 16-bit video input/output (RGB565);
- DDR3 native interface, 29-bit address, 256-bit data and 32-bit mask;
- three frame buffers;
- read/write burst length 32 and FIFO depth 2048;
- burst-number output disabled;
- `Image_Size=0x00080000` native addresses.

DDR native addresses are DQ-width addressed: DQ32 gives four bytes per address,
despite the 256-bit UI data beat. Therefore `Image_Size=0x80000` gives a 2 MiB
byte stride. The three frames occupy byte ranges 0--2 MiB, 2--4 MiB and
4--6 MiB. A 1280x720 RGB565 payload is 1,843,200 bytes, leaving 253,952 bytes
padding per slot. The project contract reserves 0--16 MiB for VFB plus guard
space.

IP-local synthesis completed with 318 REG, 30 ALU, 1076 LUT and **16 BSRAM**.
Warnings EX3791, EX3670 and CV0016, including the unused `I_rd_data_end`
observation, remain open for integration review. This is not P&R or behavioral
equivalence proof.

| Artifact | SHA-256 |
|---|---|
| `eits_vfb_rgb565_triple_720p.ipc` | `b17abc607ba50787b85de506284aba199a18864973bc0998957e61dde1aab575` |
| `eits_vfb_rgb565_triple_720p.v` | `7d4c899ce36e7cd636d6d69f7553722988bd271125d857356409f0ae25a33d27` |
| `eits_vfb_rgb565_triple_720p.vo` | `a3a00c3ccbb41f560ca0d380c28abb807d525c3a327d375b760484814b9e4c8b` |
| `eits_vfb_rgb565_triple_720p_tmp.v` | `38d2361780ccd12f765f1e175ee3348c71e06699fee299162e819e911677ec72` |
| IP-local synthesis log | `af52d7e243e4316d14f7019fc7d23a933681103c2027cba6a88645eca63aab09` |
| IP-local resource XML | `da2c8522259c9a4f0ea013be7a86f0bdfdff35e384f1c846603968153ecf5684` |

Activation requires the RGB565 camera/display adapters, retained-response DDR
arbiter, address/mask/rotation DV, reset/backpressure tests and exact-part
integrated P&R. Protected vendor HDL remains hash-only evidence.
