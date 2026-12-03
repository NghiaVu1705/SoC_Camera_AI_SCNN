# P10 full-engine integration addendum — CR-P0-05 (frozen 2026-11-10)

Status: **FROZEN** by session `RTL-S1-INTEGRATION-CR-P0-05`.
This document is the missing P0 contract between the 84-node layer program and
the canonical command/proof/output/frame records.  It does not change any
frozen P0 value: descriptor 128 bit, parameter table 84 x 16 B, CSR offsets,
DMA descriptor, 8 pinned RTL files, 40 canonical RTL files and the memory map
are unchanged.  It adds only the record encoding below and the append-only
record-bundle location in the weight stage.

Evidence sources (read-only):

- `Documents/Specification/EITS_Specification_20261110.tex` §3.4
- `Documents/Plan/RTL/EITS_RTL_Plan_20261110.tex` §3.1-3.4
- `src/rtl_canonical/eits_conv_tile_controller.v` (command, bindings, source response)
- `src/rtl_canonical/eits_conv_parent_adapter.v` (proof, release)
- `src/rtl_canonical/eits_output_store_core.v` (335-bit ctl_descriptor)
- `src/rtl_canonical/eits_spike_store_core.v` (840-bit ctl_frame_config)
- `src/rtl_canonical/eits_weight_bank_core_guarded.v` (weight binding source)
- `src/rtl_canonical/eits_source_hub.v` / `eits_source_pool.v` (pool status source)
- `firmware/target/ae350_smoke/tools/gen_p10_program.py` (read-only; bundle schema)

Bit numbering in every table is `[hi:lo]`, LSB = bit 0.  A field written
`reserved` must be zero.  "Template" means the generator fills a deterministic
value so the record is self-consistent and bit-checkable; the runtime identity
overlay in §11 replaces it before dispatch.

---

## 1. Record classes and ownership

| Class | Records | Produced by | Consumed by |
|---|---|---|---|
| STATIC control | `cmd_config` / `setup_command` (3312 bit), `proof_record` (2549 bit), `release_record` (2587 bit), `ctl_descriptor` (335 bit), `ctl_frame_config` (840 bit) | `tools/gen_p10_records.py` into the record bundle at `RECORD_BASE` | `eits_p10_record_loader` -> sequencer / `eits_conv_parent_adapter` / `eits_conv_tile_controller` / `eits_output_store` / `eits_spike_store` |
| DYNAMIC status/binding | `source_pool_status` (136 bit), `weight_binding` (143 bit), `output_binding` (533 bit), `src_rsp_record` (1874 bit) | top wires directly from `eits_source_hub`, `eits_weight_bank`, `eits_output_store`, source formatters | `eits_conv_tile_controller`, `eits_conv_parent_adapter` |

Dynamic records are **never** generated into the bundle and are **never** driven
by the loader.  The loader only carries the five static sections plus one
`META` control section (§9).

The five bit layouts are instantiated as **six static records**:
`cmd_config` (tile-controller port) and `setup_command` (parent-adapter port)
are two separate 3312-bit records with identical bits; plus `proof_record`,
`release_record`, `ctl_descriptor` and `ctl_frame_config`.

There are exactly 84 node records, node ids 0..83 in the firmware order
`coarse(47), helmet(13), plate(12), ocr(12)`.  A node whose `op` is not a
conv-like command gets a legal **NULL_CONV template** in `cmd/proof/release`
and `META.cmd_applicable=0`; the sequencer must not dispatch it.  This keeps
the 84-record bundle uniform and lets every record pass the canonical
intrinsic checker without inventing execution semantics.

---

## 2. `cmd_config` / `setup_command` — 3312 bit

The same bit vector is `cmd_config` at `eits_conv_tile_controller` and
`setup_command` at `eits_conv_parent_adapter`.

| Bits | Field | Width | Source | Template / default | Valid / error |
|---|---|---|---|---|---|
| 3311:3300 | `relu[11:0]` lane l = bit 3300+l | 12 | layer program `activation`; command template group 0 | `1` on active lane iff `activation==relu`, else 0 | must be 0 on inactive lane and when `format=1`; violation -> FAULT 0x09 |
| 3299:3228 | `shift[11:0]` lane l = 3228+6l | 72 | `params_g12` group 0, SH[12] | 0..55 | 0 on inactive lane / `format=1`; active quant lane >55 -> FAULT 0x09 |
| 3227:2940 | `multiplier[11:0]` lane l = 2940+24l | 288 | `params_g12` group 0, M[12] | U24 zero-extended | 0 on inactive lane / `format=1` |
| 2939:2556 | `bias[11:0]` lane l = 2556+32l | 384 | `params_g12` group 0, bias[12] S32 | 0 on inactive lane; S32 otherwise | inactive lane must be 0 |
| 2555:2221 | `descriptor[334:0]` | 335 | §3 | group 0 / tile 0 template | see §3 |
| 2220:2189 | `output_corr` | 32 | descriptor/param/command plan seed | template seed | must equal `refs[479:448]`, `output_binding[197:166]`, `proof[2511:2480]` |
| 2188:2157 | `output_claim` | 32 | owner state (runtime overlay) | template seed | must equal `output_binding[165:134]`, `proof[2479:2448]` |
| 2156:2093 | `output_lease` | 64 | owner state / output store claim | template seed | must equal `output_binding[69:6]`, `proof[2447:2384]` |
| 2092:2091 | `output_format` | 2 | descriptor/command plan | 0 = S8 quant, 1 = S32 raw | >1 -> FAULT 0x01 |
| 2090:2059 | `destination_tag` | 32 | descriptor / owner state | template seed | must equal `descriptor[302:271]`, `proof[2381:2350]`, `output_binding[197:166]` |
| 2058:2027 | `context_tag` | 32 | descriptor / owner state | template seed | must equal `descriptor[270:239]`, `proof[2349:2318]`, `output_binding[165:134]` |
| 2026:1995 | `dense_source_tag_base` | 32 | command plan / source window | `0x1400_0000 + 64K*node` | DENSE: `base + pixels*k - 1` must not overflow; non-DENSE must be 0 |
| 1994:1963 | `weight_tag_base` | 32 | command plan | `0x1300_0000 + 64K*node` | `base + pixels*k - 1` must not overflow |
| 1962:1931 | `rq_tag_base` | 32 | command plan | `0x1200_0000 + 64K*node` | `format=0`: `base + pixels - 1` must not overflow; `format=1` unused |
| 1930:1899 | `mac_tag_base` | 32 | command plan | `0x1100_0000 + 64K*node` | `base + pixels - 1` must not overflow |
| 1898 | `dense_packed_s1` | 1 | command plan `dense_packed_s1` | 0 (1 for node 10) | DENSE only; selects proof layout 0/1 |
| 1897 | `ocr_edge8` | 1 | command plan `ocr_edge8` | 0 | OCR only; selects tw=8 and layout 6 |
| 1896 | `stem_gray` | 1 | command plan `stem_gray` | 0 | STEM only; 1 = 1-channel gray, 0 = RGB |
| 1895 | `dw_sw2` | 1 | command plan `dw_sw2` | 0 | DW only |
| 1894 | `dw_sh2` | 1 | command plan `dw_sh2` | 0 | DW only |
| 1893:1862 | `source_tag_base` | 32 | command plan / source window | `0x1500_0000 + 64K*node` | non-DENSE: `base + pixels - 1` must not overflow; DENSE must be 0 |
| 1861:1860 | `conv_kind` | 2 | layer program `full_engine.kind` | 0 DENSE, 1 DW, 2 STEM, 3 OCR | other kinds -> NULL_CONV template |
| 1859:1828 | `source_corr` | 32 | source window/asset digest | CRC-32 of the node source descriptor | must equal `proof[1841:1810]` |
| 1827:1764 | `source_generation` | 64 | `eits_source_hub.pool_generation[pool]` | template seed | must equal `source_pool_status[71:8]` or `[135:72]` selected by `source_pool` |
| 1763 | `source_pool` | 1 | descriptor `src_arena` | node & 1 | selects pool status half |
| 1762:1747 | `last_k_mask` | 16 | command plan / geometry | see §2.1 | inactive tail bits zero |
| 1746:1740 | `k_blocks` | 7 | command plan K | see §2.1 | 1..40; 0 -> FAULT 0x02 |
| 1739:1724 | `cin` | 16 | param table word 0 | 1..128 | 0 or >128 -> FAULT 0x02 |
| 1723:1714 | `weight_row_base` | 10 | `group*K` | 0 (template group 0) | `row_base + K - 1 < weight_rows` |
| 1713:1704 | `weight_rows` | 10 | `G*K` | 1..512 | != param table `weight_rows` -> FAULT 0x02 |
| 1703:1672 | `weight_corr_b` | 32 | `params_g12` slice digest | CRC-32 of group 0 144 B | must equal `weight_binding[67:36]`, `proof[2073:2042]` |
| 1671:1640 | `weight_corr_a` | 32 | `rows192` slice digest | CRC-32 of `rows*192` B | must equal `weight_binding[35:4]`, `proof[2041:2010]` |
| 1639:1576 | `weight_lease` | 64 | `eits_weight_bank` owner generation | template seed | must equal `weight_binding[142:79]`, `proof[2009:1946]` |
| 1575:1512 | `source_lease` | 64 | source hub load generation | template seed | must equal `source_pool_status` generation and `proof[1945:1882]` |
| 1511:1480 | `release_tag` | 32 | parent release/owner state | template seed | must equal `proof[2317:2286]` |
| 1479:1448 | `numeric_tag` | 32 | shared numeric owner state | template seed | must equal `proof[2285:2254]` |
| 1447:1384 | `numeric_lease` | 64 | shared numeric owner state | template seed | must equal `proof[2253:2190]` |
| 1383:1128 | `package_digest_c` | 256 | SHA-256-derived package digest | template digest | copied to `proof[1455:1200]`; opaque to RTL |
| 1127:872 | `package_digest_b` | 256 | SHA-256-derived package digest | template digest | copied to `proof[1199:944]`; opaque to RTL |
| 871:616 | `package_digest_a` | 256 | SHA-256-derived package digest | template digest | copied to `proof[943:688]`; opaque to RTL |
| 615 | `reference_valid` | 1 | constant | 1 | must be 1 |
| 614:608 | `reference_available` | 7 | constant | `7'h77` | must be 0x57 or 0x77 |
| 607:96 | `reference_bundle` | 512 | §2.2 | canonical | §2.2 |
| 95:64 | `plan_base` | 32 | plan-record base | `0x2000_0000 + 4K*node` | must equal `plan_record[31:0]` |
| 63:0 | `job` | 64 | CSR job / owner state | template seed | must equal `proof[167:104]` and `reference_bundle[159:96]` |

### 2.1 Kind/profile rules (must match `command_intrinsic_bad`)

| Kind | `cin` | `k_blocks` | `last_k_mask` | Geometry | Numeric |
|---|---|---|---|---|---|
| DENSE (0) | 1..128, param `Cin` | `(cin+15)>>4` | `0xFFFF` if `cin%16==0`, else `(1<<(cin%16))-1` | free tile <=8x16, plane<=61440, y/x valid | SH<=55 on active quant lanes; M/SH/relu 0 on inactive or format 1 |
| DW (1) | `= descriptor.C` | 1 | `0x01FF` | free tile <=8x16, plane<=61440 | same |
| STEM (2) | 1 (`stem_gray=1`) else 3 | 1 (`stem_gray=1`) else 2 | `0x01FF` / `0x07FF` | `tile_h=8`, `tile_w=16`, `pixels=128` | same |
| OCR (3) | 128 | 40 | `0xFFFF` | `tile_h=1`, `tile_w=8` if `ocr_edge8` else 16 | same |

For DENSE the fields `[1897:1894]` and `source_tag_base` must be zero.
For DW `[1898:1896]` and `dense_source_tag_base` must be zero.
For STEM `[1898:1897]`, `[1895:1894]`, `dense_source_tag_base` must be zero.
For OCR `[1898]`, `[1896:1894]`, `dense_source_tag_base` must be zero.
The template represents **group 0, tile (x=0,y=0)**: the stored record is the template of group 0 and the first tile of
the raster grid; for OCR node 82 that is the 1x16 tile with `ocr_edge8` = 0, only the odd 1x8 tile (`tile_x` = 32) sets
`ocr_edge8` (layer-program `command_plan.ocr_edge8` only says that the node HAS an odd tile). The descriptor fields
`tile_x`/`tile_y` are output-plane pixel coordinates of the tile origin, not tile indices. `tools/gen_p10_records.py
--commands-hex <dir>` writes the record of every one of the 3,939 commands (reference patch rule: `patch_command`).  A node with `C>12`
needs `G` group commands; the sequencer derives group g by patching
`descriptor.channel_base = 12g`, `descriptor.lane_mask = prefix_mask(min(12,C-12g))`,
`weight_row_base = g*K`, and the bias/M/SH/relu fields from `params_g12` group g.
This patch rule is part of the freeze; no other command field changes per
group.  A node with more than one tile (tile_count>1) needs the tile patch
`descriptor.y/x/tile_h/tile_w/pixels` and the recomputed tag bases; the tile
grid is the firmware `tiles` column (8x16 raster, last tile clipped to H/W).

### 2.2 `reference_bundle` (512 bit) with `reference_available=0x77`

| Bits | Field | Source | Template |
|---|---|---|---|
| 95:0 | `ref_a` | source package digest | seed 96 bit |
| 159:96 | `job` | command job | same as `[63:0]` |
| 223:160 | `ref_b` | weight package digest | seed 64 bit |
| 287:224 | reserved | must be 0 | 0 |
| 351:288 | reserved | must be 0 (avail bit 4 = 1 with a zero payload is legal) | 0 |
| 447:352 | `ref_a_dup` | must equal `[95:0]` when available bit 5 = 1 | copy of `[95:0]` |
| 479:448 | `output_corr` | command `[2220:2189]` | same |
| 511:480 | reserved | must be 0 | 0 |

---

## 3. `descriptor[334:0]` (also `ctl_descriptor`)

This 335-bit vector is `cmd_config[2555:2221]` and the output store
`ctl_descriptor`.  It is not the 128-bit program descriptor.

| Bits | Field | Width | Source | Template |
|---|---|---|---|---|
| 334:303 | `drain_tag_base` | 32 | command plan / output ring | `0x1A00_0000 + 64K*node` |
| 302:271 | `destination_tag` | 32 | owner state | template seed |
| 270:239 | `context_tag` | 32 | owner state | template seed |
| 238:227 | `lane_mask` | 12 | `prefix_mask(min(12,C-channel_base))` | group 0 mask |
| 226:225 | `format` | 2 | command plan format | 0 quant / 1 raw |
| 224:216 | `pixels` | 9 | `tile_h*tile_w` | 1..128 |
| 215:200 | `plane_elements` | 16 | `H*W` | 1..61440 |
| 199:184 | `tile_w` | 16 | min(16,W), OCR 8/16, STEM 16 | 1..16 |
| 183:168 | `tile_h` | 16 | min(8,H), OCR 1, STEM 8 | 1..8 |
| 167:152 | `tile_x` | 16 | tile raster | 0 |
| 151:136 | `tile_y` | 16 | tile raster | 0 |
| 135:120 | `W` | 16 | layer program `out_shape_chw[2]` | 1..960 |
| 119:104 | `H` | 16 | layer program `out_shape_chw[1]` | 1..960 |
| 103:88 | `channel_base` | 16 | `12g` | 0 |
| 87:72 | `channels` | 16 | layer program `out_shape_chw[0]` | 1..128 |

Geometry invariants: `channel_base` is one of 0,12,...,120; `channel_base<C`;
`lane_mask == prefix_mask(min(12,C-channel_base))`; `H,W>0`; `plane=H*W`;
`y<H`, `x<W`, `y+tile_h<=H`, `x+tile_w<=W`; `tile_h<=8`, `tile_w<=16`;
`pixels=tile_h*tile_w`; `format<=1`.

`ctl_descriptor` equals this vector for a conv-like node.  For a non-conv node
the generator emits the same 335-bit layout from the node's real output shape
(tile 0, group 0); the `META.desc_applicable` bit is 1 and `cmd_applicable`
is 0.

---

## 4. `proof_record` — 2549 bit

| Bits | Field | Source | Rule |
|---|---|---|---|
| 2548:2546 | `proof_flags` | constant | `3'b111` |
| 2545:2544 | `proof_flags2` | constant | `2'b11` |
| 2543:2512 | reserved | 0 | 0 |
| 2511:2480 | `output_corr` | command `[2220:2189]` | equal |
| 2479:2448 | `output_claim` | command `[2188:2157]` | equal |
| 2447:2384 | `output_lease` | command `[2156:2093]` | equal |
| 2383:2382 | `output_format` | command `[2092:2091]` | equal |
| 2381:2350 | `destination_tag` | command `[2090:2059]` | equal |
| 2349:2318 | `context_tag` | command `[2058:2027]` | equal |
| 2317:2286 | `release_tag` | command `[1511:1480]` | equal |
| 2285:2254 | `numeric_tag` | command `[1479:1448]` | equal |
| 2253:2190 | `numeric_lease` | command `[1447:1384]` | equal |
| 2189:2182 | `marker_ff` | constant | `8'hFF` |
| 2181:2118 | reserved | 0 | 0 |
| 2117:2101 | `weight_words_dup` | `48*rows` | equal to `[2100:2084]` |
| 2100:2084 | `weight_words` | `48*rows` | 1..24576 |
| 2083:2074 | `weight_rows` | command `[1713:1704]` | equal |
| 2073:2042 | `weight_corr_b` | command `[1703:1672]` | equal |
| 2041:2010 | `weight_corr_a` | command `[1671:1640]` | equal |
| 2009:1946 | `weight_lease` | command `[1639:1576]` | equal |
| 1945:1882 | `source_lease` | command `[1575:1512]` | equal |
| 1881:1874 | `marker_ff` | constant | `8'hFF` |
| 1873:1842 | reserved | 0 | 0 |
| 1841:1810 | `source_corr` | command `[1859:1828]` | equal |
| 1809:1746 | `source_generation` | command `[1827:1764]` | equal |
| 1745 | `source_pool` | command `[1763]` | equal |
| 1744:1728 | `source_words_dup` | `[1727:1711]` | equal |
| 1727:1711 | `source_words` | `materialized*plane_words` | 1..131071 |
| 1710:1698 | `plane_words` | `patch_h*words_row` | matches arithmetic |
| 1697:1693 | `words_row` | `layout==1 ? (patch_w+15)>>4 : (patch_w+1)>>1` | matches |
| 1692:1687 | `patch_w` | `(tile_w-1)*sw+kw` | 1..63 |
| 1686:1681 | `patch_h` | `(tile_h-1)*sh+kh` | 1..63 |
| 1680:1678 | `layout` | 0/1 DENSE, 2 DW, 3 STEM RGB, 4 STEM gray, 5 OCR16, 6 OCR8 | matches kind |
| 1677:1662 | `origin_x` | `tile_x*sw - pad_left` | signed 16 |
| 1661:1646 | `origin_y` | `tile_y*sh - pad_top` | signed 16 |
| 1645:1630 | `channel_base` | `descriptor.channel_base` | equal to expected base |
| 1629:1622 | `materialized_live` | DENSE=cin; DW=min(12,C); STEM=1/3; OCR=128 | matches |
| 1621:1614 | `materialized` | DENSE=cin; DW=12; STEM=1/3; OCR=128 | matches |
| 1613:1611 | `pad_right` | layer program `padding_tblr[3]` | 0..7 |
| 1610:1608 | `pad_left` | param table `pad_left` | 0..7 |
| 1607:1605 | `pad_bottom` | layer program `padding_tblr[1]` | 0..7 |
| 1604:1602 | `pad_top` | param table `pad_top` | 0..7 |
| 1601:1600 | `stride_w` | param table `stride_w` | 1 or 2 |
| 1599:1598 | `stride_h` | param table `stride_h` | 1 or 2 |
| 1597:1595 | `kw` | param table `kw` | 1,3,5 |
| 1594:1592 | `kh` | param table `kh` | 1,3 |
| 1591:1576 | `in_W` | param table `in_W` | 1..960 |
| 1575:1560 | `in_H` | param table `in_H` | 1..960 |
| 1559:1544 | `cin` | command `[1739:1724]` | equal |
| 1543:1528 | reserved | 0 | 0 |
| 1527:1512 | `descriptor_b3_4` | `descriptor[39:24]` | equal |
| 1511:1480 | `descriptor_b5_8` | `descriptor[71:40]` | equal |
| 1479:1464 | `descriptor_b1_2` | `descriptor[23:8]` | equal |
| 1463:1456 | `descriptor_b0` | `descriptor[7:0]` | equal |
| 1455:1200 | `package_digest_c` | command `[1383:1128]` | equal |
| 1199:944 | `package_digest_b` | command `[1127:872]` | equal |
| 943:688 | `package_digest_a` | command `[871:616]` | equal |
| 687 | `reference_valid` | command `[615]` | equal |
| 686:680 | `reference_available` | command `[614:608]` | equal |
| 679:168 | `reference_bundle` | command `[607:96]` | equal |
| 167:104 | `job` | command `[63:0]` | equal |
| 103:72 | `plan_base` | command `[95:64]` | equal |
| 71:8 | reserved | 0 | 0 |
| 7:0 | `proof_version` | constant | 1 |

Arithmetic checks (`proof_intrinsic_bad`): `patch_h=(tile_h-1)*sh+kh`,
`patch_w=(tile_w-1)*sw+kw`; `plane_words=patch_h*words_row`;
`source_words=materialized*plane_words`; `padded_h=in_H+pt+pb`,
`padded_w=in_W+pl+pr`; `out_h=((padded_h-kh)>>(sh==2))+1` must equal
`descriptor.H`; `out_w` likewise; `rows=G*K`; `weight_words=48*rows`;
`dense_planes=(materialized+7)>>3`; native limits:
`layout<=1 -> dense_planes*plane_words-1 < 4096`,
`layout==2 -> ((patch_h-1)>>1)*words_row+((patch_w-1)>>1) < 1024`,
`layout 3/4 -> 288 < 1024`, `layout 5/6 -> 16*words_row-1 < 1024`.

---

## 5. `release_record` — 2587 bit

| Bits | Field | Source | Rule |
|---|---|---|---|
| 2586:2581 | `release_attest` | constant | `6'b111111` (all six release attestations) |
| 2580:2549 | reserved | 0 | 0 |
| 2548:0 | `proof_mirror` | `proof_record[2548:0]` | bit-identical |

`release_mirror` in `eits_conv_parent_adapter` compares exactly `[2548:0]`
against the retained proof; `[2586:2581]` must be all ones.  No other release
field is defined by the canonical adapter.

---

## 6. `ctl_frame_config` — 840 bit

| Bits | Field | Source | Template |
|---|---|---|---|
| 839 | `valid` | constant | 1 |
| 838:832 | `reference_available` | constant | `7'h77` |
| 831:320 | `reference_bundle` | §6.1 | canonical |
| 319:288 | `drain_tag_base` | command plan | seed |
| 287:256 | `destination_tag` | owner state | seed |
| 255:224 | `context_tag` | owner state | seed |
| 223:192 | `cfg_tag` | owner state | seed |
| 191:160 | `claim` | owner state | seed |
| 159:96 | `job` | command job | seed |
| 95:32 | `physical_lease` | spike store owner | seed |
| 31:0 | `spike_tag_base` | source/event tag base | seed; `+5759` must not overflow |

### 6.1 Frame reference bundle with available `0x77`

| Bits | Field | Rule |
|---|---|---|
| 95:0 | `ref_a` | 96-bit seed |
| 159:96 | `job` | equal to `ctl_frame_config[159:96]` |
| 223:160 | `ref_b` | 0 |
| 287:224 | reserved | 0 (available bit 3 = 0) |
| 351:288 | `physical_lease` | equal to `ctl_frame_config[95:32]` |
| 447:352 | `ref_a_dup` | equal to `[95:0]` |
| 479:448 | `claim` | equal to `ctl_frame_config[191:160]` |
| 511:480 | reserved | 0 |

`claim_schema_bad` also checks `spike_tag_base+5759` and
`drain_tag_base+3839` do not carry out of 32 bits.

---

## 7. DYNAMIC `source_pool_status` — 136 bit

| Bits | Field | Source |
|---|---|---|
| 135:72 | `pool1_generation[63:0]` | `eits_source_hub.pool_generation[127:64]` |
| 71:8 | `pool0_generation[63:0]` | `eits_source_hub.pool_generation[63:0]` |
| 7 | `pool1_mode_known` | `pool_mode_known[1]` (trusted compute) |
| 6 | `pool0_mode_known` | `pool_mode_known[0]` |
| 5 | `pool1_loaded` | `pool_loaded[1]` |
| 4 | `pool0_loaded` | `pool_loaded[0]` |
| 3 | `pool1_mode_load` | `pool_mode_load[1]` (must be 0 before compute) |
| 2 | `pool0_mode_load` | `pool_mode_load[0]` |
| 1 | `pool1_lease_active` | `pool_lease_active[1]` |
| 0 | `pool0_lease_active` | `pool_lease_active[0]` |

Valid condition used by the controller:
`status[pool] && !status[2+pool] && status[4+pool] && status[6+pool] &&
generation[pool] == cmd_config[1827:1764]`.
The top must not drive this from the generator/loader; it is a live hub state.

---

## 8. DYNAMIC `weight_binding` — 143 bit

| Bits | Field | Source |
|---|---|---|
| 142:79 | `weight_lease` | `eits_weight_bank.owner_tag/layer_tag` generation captured by the top (64 bit) |
| 78:69 | `weight_rows` | `allocated_rows` = `G*K` |
| 68 | `loaded` | `layer_valid` |
| 67:36 | `weight_corr_b` | CRC-32 of the loaded `params_g12` group slice (top-computed) |
| 35:4 | `weight_corr_a` | CRC-32 of the loaded `rows192` slice (top-computed) |
| 3 | `resident` | `bank_state` in LOADED/COMPUTE and `owned` |
| 2:0 | `binding_kind` | constant `3` (resident weight bank) |

Valid condition: `[2:0]==3 && [3] && [35:4]==cmd[1671:1640] &&
[67:36]==cmd[1703:1672] && [68] && [78:69]==cmd[1713:1704] &&
[142:79]==cmd[1639:1576]`.

## 9. DYNAMIC `output_binding` — 533 bit

| Bits | Field | Source |
|---|---|---|
| 532:198 | `descriptor` | `eits_output_store` typed descriptor; must equal the 335-bit `ctl_descriptor` / `cmd_config[2555:2221]` |
| 197:166 | `destination_tag` | output store owner |
| 165:134 | `context_tag` | output store owner |
| 133:70 | `job` | output store owner |
| 69:6 | `output_lease` | output store lease / region tag |
| 5:2 | `binding_op` | `2` while filling, `3` while draining |
| 1:0 | `binding_state` | constant `2` (claimed) |

Valid condition: `[1:0]==2 && [5:2]==2` (fill) and the five identity fields
equal the corresponding command fields (see `c_output_match`).

## 10. DYNAMIC `src_rsp_record` — 1874 bit

| Bits | Field | Source |
|---|---|---|
| 1873:1842 | `source_tag` | source formatter response tag (`base + issue`) |
| 1841 | `ocr_edge8` | OCR formatter flag; must equal `cmd_config[1897]` |
| 1840 | `stem_gray` | STEM formatter flag; must equal `cmd_config[1896]` |
| 1839 | `last` | last K block of the pixel |
| 1838 | `first` | first K block of the pixel |
| 1837:1832 | `k_block` | 0..K-1 |
| 1831:1827 | `x` | tile-local x |
| 1826:1823 | `y` | tile-local y |
| 1822:1811 | `lane_mask` | DW lane mask |
| 1810:1795 | `dense_tail` | DENSE last-K mask |
| 1794:1667 | `dw_lane11` | DW lane 11 (128 bit) |
| 1666:259 | `dw_lane[10:0]` | DW lanes 10..0; lane l at `259+128*l` |
| 258 | reserved | 0 |
| 258:131 | `dense_activation` | DENSE 128-bit activation (bit 131 = LSB) |
| 130:67 | `job` | source request job |
| 66:3 | `source_lease` | source pool generation |
| 2 | `source_pool` | pool index |
| 1:0 | `source_kind` | 0 DENSE, 1 DW, 2 STEM, 3 OCR |

For DW, lane l occupies `[259+128*l +: 128]`; lane 11 ends at bit 1794.
For non-DW only `[258:131]` is used.  The controller checks `source_tag`,
`job`, `source_lease`, `kind`, `pool`, and the per-kind metadata above; any
mismatch raises `obs_O` and is a FAULT 0x09 (numeric/RQ/source protocol).

---

## 11. Runtime identity overlay (freeze for S2/S3)

The generator emits self-consistent templates.  Before a real job dispatch the
sequencer/top must replace the following fields **identically** in the static
records and in the dynamic bindings:

| Tuple | Command bits | Proof bits | Release | Dynamic side |
|---|---|---|---|---|
| job | 63:0 | 167:104, reference 159:96 | mirror | output_binding 133:70; src_rsp 130:67; frame 159:96 |
| plan_base | 95:64 | 103:72 | mirror | — |
| numeric lease/tag | 1447:1384 / 1479:1448 | 2253:2190 / 2285:2254 | mirror | — |
| release tag | 1511:1480 | 2317:2286 | mirror | — |
| source lease/generation/corr | 1575:1512 / 1827:1764 / 1859:1828 | 1945:1882 / 1809:1746 / 1841:1810 | mirror | source_pool_status generation; src_rsp 66:3 |
| weight lease/corr | 1639:1576 / 1671:1640 / 1703:1672 | 2009:1946 / 2041:2010 / 2073:2042 | mirror | weight_binding 142:79 / 35:4 / 67:36 |
| context/destination | 2058:2027 / 2090:2059 | 2349:2318 / 2381:2350 | mirror | output_binding 165:134 / 197:166 |
| output lease/claim/corr | 2156:2093 / 2188:2157 / 2220:2189 | 2447:2384 / 2479:2448 / 2511:2480 | mirror | output_binding 69:6 / 165:134 / 197:166 |
| source_pool | 1763 | 1745 | mirror | status bit select |
| descriptor context/destination/drain | descriptor 270:239, 302:271, 334:303 | 2349:2318, 2381:2350, 2447:2384 | mirror | output_binding 532:198 |

The overlay must update the release mirror after the proof overlay (or
recompute release), because `release[2548:0]` is a literal mirror.  The
generator's `--check-identity-overlay` test exercises a full overlay of all
fields with a synthetic job tuple and re-runs all intrinsic checks.

---

## 12. Record bundle format

`RECORD_BASE = 0x1028_0000` (append-only inside the 1 MiB weight stage
`0x1020_0000`).  P0 weight offsets are unchanged:
weights `+0x00000` (391,680 B), `params_g12` `+0x5FA00` (59,184 B),
LIF cfg `+0x6E140` (368 B).  Record bundle size = 512 + 107,520 + 2,688 =
**110,720 B** (<=128 KiB), ending at `0x1029_B080`.

Header 512 B:

| Offset | Field | Notes |
|---|---|---|
| 0x000 | magic `0x52303150` ("P10R") | 32 bit |
| 0x004 | version `1` (u16), header_bytes `512` (u16) | |
| 0x008 | total_bytes | 110,720 |
| 0x00C | node_count | 84 |
| 0x014 | graph_sha256[32] | SHA-256 of the four concatenated layer_program JSON files |
| 0x034 | params_g12_sha256[32] | SHA-256 of the 59,184 B params_g12 section |
| 0x054 + 40i | section i `{offset u32, bytes u32, sha256[32]}` | i=0..5: CMD, PROOF, RELEASE, DESC, FRAME, META |
| 0x144 | stride[6] u16 | 416, 320, 352, 64, 128, 32 bytes/record |
| 0x1F8 | header_crc32 | CRC-32 over header bytes 0x000..0x1F7 |
| rest | zero | |

Sections are 64-byte aligned; `bytes = 84*stride`.  Each record is padded to
its stride with zeros.  Per-node payload = 1,280 B (five static records) + 32 B
META.

META record (32 B):

| Bits | Field |
|---|---|
| 31:0 | magic `0x4154454D` ("META") |
| 39:32 | node |
| 47:40 | model (0 coarse, 1 helmet, 2 plate, 3 ocr) |
| 55:48 | layer_id |
| 63:56 | op (0..6) |
| 71:64 | profile (0..7) |
| 79:72 | flags: bit0 cmd_applicable, bit1 proof_applicable, bit2 frame_applicable, bit3 desc_applicable |
| 95:80 | reserved |
| 127:96 | node_seed (32-bit) |
| 159:128 | payload_crc32 over the 1,280 B of the five sections |
| 191:160 | section_count = 5 |
| 255:192 | reserved |

The stored record of every node is the template of group 0 / first tile (see §2.1); the per-tile and per-group patch is
applied at run time by `eits_p10_node_exec`. The proof field `[1645:1630]` (channel base) is non-zero only for DW.

CRC-32 is Ethernet reflected, poly `0xEDB88320`, init `0xFFFFFFFF`, final XOR.
SHA-256 is checked by the generator and the TB (Python/tool), not by RTL.
The RTL loader checks magic/version/node_count, section bounds and strides,
header CRC-32, record CRC-32, META magic/node, and DMA last/error.

---

## 13. Weight / params / LIF loader layout

| Region | Address | Size | Content |
|---|---|---|---|
| rows192 | `0x1020_0000` + 0 | 391,680 B | 2,040 rows x 192 B, model order coarse/helmet/plate/ocr |
| params_g12 | `0x1020_0000` + `0x5FA00` | 59,184 B | 4,932 u32; per conv layer/group 36 u32 = bias[12], M[12], SH[12] |
| LIF cfg | `0x1020_0000` + `0x6E140` | 368 B | 64 x 46 bit, channel i at bit 46i: [23:0] M, [29:24] shift, [45:30] threshold |
| record bundle | `0x1028_0000` | 110,720 B | this addendum |

`row_base = group*K`; `rows = G*K <= 512`.
LEGACY32: 48 x 32-bit words per 192-B row, one word per cycle; word order
`pe*4+bank` (bank0..3, byte low first).  BULK256: 6 x 256-bit beats per row,
one beat per cycle; beat `c` carries PE `2c` and `2c+1`.  The bank is the
single 48-SP canonical bank; no second bank and no prefetch are frozen here.
`params_g12` group g starts at the node's model offset + `144*g`; the command
template carries group 0.  LIF cfg is a 2944-bit `cfg_values` vector; it is
not part of the record bundle.

Sequencer handshake: `wload_req/wload_layer/wload_param_idx/wload_row_base/
wload_rows/wload_done/wload_error/weight_valid` (existing P8-02 contract).
`wload_error` is FAULT 0x09.

---

## 14. FAULT mapping and error policy

| Condition | FAULT_INFO cause |
|---|---|
| bad record magic/version/node/section bound/stride | 0x09 |
| header CRC-32 or record CRC-32 mismatch | 0x09 |
| DMA error / DMA last mismatch / timeout | 0x09 |
| command intrinsic or proof intrinsic failure | 0x09 (canonical `obs_W`) |
| binding mismatch (source/weight/output) | 0x09 (canonical `obs_W`/`obs_O`) |
| request while no credit / node >= 84 | 0x09 |

The loader is single-clock, synchronous active-low reset.  It never drives
dynamic records and never writes the weight stage.

---

## 15. Interpretation freezes for previously unspecified fields

1. `package_digest_a/b/c`, `weight_corr_a/b`, `source_corr`, `output_corr`,
   `output_claim` are identity digests.  The generator uses SHA-256-derived
   seeds (and CRC-32 for the two weight slices); RTL only compares equality.
2. The template is group 0 / tile 0.  Per-group and per-tile patching is the
   S2/S3 sequencer's job and must follow §2.1/§11 exactly.
3. Non-conv nodes carry a legal NULL_CONV template; `META.cmd_applicable=0`
   and `META.proof_applicable=0` mean "do not dispatch this record".
4. `ctl_descriptor` for non-conv nodes carries the real output geometry
   (tile 0, group 0); `ctl_descriptor` for conv nodes equals the command
   descriptor.
5. `release[2580:2549]` is reserved zero; only `[2586:2581]` and the mirror
   are live.
6. `proof[71:8]`, `proof[1543:1528]`, `proof[1873:1842]`, `proof[2181:2118]`,
   `proof[2543:2512]` are reserved zero.
7. `src_rsp_record[258]` is reserved zero; `[1794:1667]` is DW lane 11.

Each freeze above is exercised by `tb/tb_eits_p10_record_loader.v` and by
`tools/gen_p10_records.py --check` (intrinsic + binding + release mirror).

---

## 16. CR-P0-05 acceptance recall

- Addendum bit tables for the six static records (five bit layouts;
  `cmd_config` and `setup_command` share the 3312-bit layout) + four dynamic
  records.
- Generator: 84 nodes, 110,720 B <= 128 KiB, SHA-256 and CRC-32 PASS.
- `eits_p10_record_loader.v` + TB PASS, lint 0 warning, OOC report.
- `rtl.f`/`tb.f` updated, compile clean.
- Pins 8/8 and 40/40; no canonical/Verification/firmware/Documents/impl edit.
- `RTL_STATUS` records `CR-P0-05_READY` and the S2/S3 resume entry.

---

## 17. P8-04 preprocess freeze (session RTL-S2-PREPROCESS-P8-04, 2026-11-10)

This section freezes the preprocess interpretation that P0 §3.4 and the four
`src/model/contract/*/meta.json` files leave open.  It adds no register address
to the frozen P10 CSR map: the `PRE_*` block is an APB slave decoded by the P10
top at `CSR_BASE + 0x100..0x14F`.  It changes no P0 value, pinned file,
canonical file or record layout.

### 17.1 Source frame

- Camera raw ring frame: 1280 x 720 RGB565, row-major.
- Row stride 2560 B = 80 x 32 B beats.  Pixel `i` of a row is
  `beat[(16*i +: 16)]` of beat `row*80 + i/16`; bits `[15:11]` R5,
  `[10:5]` G6, `[4:0]` B5.
- `PRE_SRC` is the frame base (from `eits_p10_cam_ring_writer.frame_base`); it
  must be 32-byte aligned.  All four models crop inside this fixed frame.

### 17.2 `PRE_*` register block (APB offsets inside the block)

| Off | Name | Access | Bits |
|---|---|---|---|
| 0x00 | `PRE_CTRL` | RW | [0] START (self-clear), [3:1] MODEL (0 coarse, 1 helmet, 2 plate, 3 OCR), [4] DST_ARENA (0 A = `PRE_DST`, 1 B = `PRE_DST` + 1 MiB), [5] reserved (write ignored; no in-flight abort in this revision), [6] IRQ_EN, [31:7] reserved |
| 0x04 | `PRE_SRC` | RW | [31:0] frame base, 32-byte aligned |
| 0x08 | `PRE_DST` | RW | [31:0] tensor base, 32-byte aligned, before the arena offset |
| 0x0C | `PRE_SHAPE` | RW | [15:0] DST_W, [31:16] DST_H |
| 0x10 | `PRE_CROP` | RW | [15:0] CROP_X, [31:16] CROP_Y (source ROI origin, integer pixels) |
| 0x14 | `PRE_CROP+4` | RW | [15:0] CROP_W, [31:16] CROP_H (source ROI size). `PRE_CROP` is the 64-bit pair 0x10/0x14 |
| 0x18 | `PRE_SCALE` | RW | [15:0] SCALE_X_Q8, [31:16] SCALE_Y_Q8 (source pixels per destination pixel, Q0.8) |
| 0x20..0x3C | `PRE_HOMO[0..7]` | RW | signed Q16.16 coefficients `h0..h7`; `h8 = 1.0` implicitly.  Reset = identity (`h0=h4=65536`) |
| 0x40 | `PRE_STATUS` | RO | [0] BUSY, [1] DONE, [2] ERROR, [3] SRC_FAULT, [4] DST_FAULT, [5] CFG_ERROR, [11:8] MODEL, [15:12] PHASE |
| 0x44 | `PRE_DONE` | RO/W1C | [0] DONE, [1] ERROR, [2] BUSY; writing bit 0 clears DONE/ERROR |

The frozen per-model destination shapes and channel counts are:

| MODEL | DST_W | DST_H | C |
|---|---:|---:|---:|
| coarse 0 | 640 | 384 | 3 |
| helmet 1 | 96 | 96 | 3 |
| plate 2 | 192 | 128 | 3 |
| OCR 3 | 160 | 32 | 1 |

Any other `PRE_SHAPE` is `CFG_ERROR`.  `DST_W` must be a multiple of 32 bytes
(the four frozen widths are 640/96/192/160); otherwise `CFG_ERROR` (the writer
emits whole 32-byte beats).  `PRE_SRC`/`PRE_DST` must be 32-byte aligned;
`CROP_W/H > 0`, `CROP_X+CROP_W <= 1280`, `CROP_Y+CROP_H <= 720`,
`SCALE_X_Q8 > 0`, `SCALE_Y_Q8 > 0`; otherwise `CFG_ERROR` and no DDR write.

### 17.3 Fit, content rectangle and one rounding rule

```
content_w = (CROP_W*256 + SCALE_X_Q8/2) / SCALE_X_Q8    (integer, round half up)
content_h = (CROP_H*256 + SCALE_Y_Q8/2) / SCALE_Y_Q8
left      = (DST_W - content_w) >> 1
top       = (DST_H - content_h) >> 1
```

`content_w<=DST_W`, `content_h<=DST_H`, `content_w>0`, `content_h>0` are
required.  All four test models program `PRE_SCALE` with the fit value
`max(ceil(256*CROP_W/DST_W), ceil(256*CROP_H/DST_H))`, computed by firmware;
the RTL uses the programmed `PRE_SCALE` as authoritative.  Pixels outside
`[left,left+content_w) x [top,top+content_h)` are pad 128.  Inside the
content rectangle the sampling rules below apply; an inside content pixel can
still fall on source pad at an upscaled edge exactly as the oracle does.

### 17.4 RGB565 -> RGB888

```
R8 = (R5 << 3) | (R5 >> 2)
G8 = (G6 << 2) | (G6 >> 4)
B8 = (B5 << 3) | (B5 >> 2)
```

### 17.5 Coarse bilinear (MODEL 0)

For destination pixel `(x,y)` inside the content rectangle:

```
cx = (2*x + 1)*SCALE_X_Q8 - 256 - 2*left*SCALE_X_Q8   (signed 32 bit)
cy = (2*y + 1)*SCALE_Y_Q8 - 256 - 2*top *SCALE_Y_Q8
ix = cx >>> 9 ; fx = cx & 511
iy = cy >>> 9 ; fy = cy & 511
if ix >= CROP_W-1 and fx: ix = CROP_W-1; fx = 0
if iy >= CROP_H-1 and fy: iy = CROP_H-1; fy = 0
if ix<0 or iy<0 or ix>=CROP_W or iy>=CROP_H: value = 128
else:
  x1 = min(ix+1, CROP_W-1); y1 = min(iy+1, CROP_H-1)
  p00/p10/p01/p11 = source RGB888 at (CROP_X+ix, CROP_Y+iy), (CROP_X+x1, ...)
  w00 = (512-fx)*(512-fy); w10 = fx*(512-fy)
  w01 = (512-fx)*fy;       w11 = fx*fy
  acc  = p00*w00 + p10*w10 + p01*w01 + p11*w11
  q    = acc >> 18; rem = acc & ((1<<18)-1)
  value = (rem > 131072 || (rem == 131072 && (q & 1))) ? q+1 : q
out_s8[plane] = value ^ 8'h80
```

This is the `bilinear_half_pixel_q8` arithmetic in
`Verification/oracle/preprocess_ref.py`, wrapped by the content rectangle of
§17.3 (the oracle has no content rectangle; the wrapper is the freeze).

### 17.6 Nearest (MODEL 1 helmet, MODEL 2 pass 1, MODEL 3 OCR)

Inside the content rectangle, with `dx=x-left`, `dy=y-top`:

```
sx = ((2*dx+1)*CROP_W) / (2*content_w)     (integer floor, <= CROP_W-1)
sy = ((2*dy+1)*CROP_H) / (2*content_h)
value_rgb = source RGB888 at (CROP_X+sx, CROP_Y+sy)
```

Outside the content rectangle the value is RGB 128/128/128.  OCR converts the
sampled RGB to gray in the same cycle:

```
gray = (77*R8 + 150*G8 + 29*B8 + 128) >> 8
```

then `out_s8 = gray ^ 8'h80`.  Because sampling is nearest, "gray then nearest"
and "nearest then gray" are identical; RTL does nearest then gray.

### 17.7 Plate homography (MODEL 2 pass 2)

Pass 1 builds the 192 x 128 padded intermediate of §17.6 (three RGB channels,
pad 128) in the plate scratch area.  Pass 2 maps every output pixel `(x,y)`:

```
den = h6*x + h7*y + 65536
xn  = h0*x + h1*y + h2
yn  = h3*x + h4*y + h5
if den == 0: pad
hx = div_rne(xn, den); hy = div_rne(yn, den)
if hx<0 or hy<0 or hx>=192 or hy>=128: pad
else: value_rgb = intermediate[hy][hx]
```

`div_rne(a,b)` divides magnitudes and rounds a tie away from zero:
`sign=(a<0)!=(b<0); A=abs(a); B=abs(b); q,r=divmod(A,B); if 2*r>=B q+=1;
return sign ? -q : q`.  This is exactly `homography_q16_16` in the oracle.
RTL note: the divider carries a 48-bit magnitude datapath.  With 32-bit Q16.16
coefficients and `x<=191`, `y<=127`, the numerator and denominator fit in 41
signed bits, so the frozen plate use never reaches the 48-bit limit; a future
wider coordinate/coefficient contract would need a wider divider.

Scratch freeze: plate pass 1 writes one whole 32-byte beat per intermediate
pixel at `PRE_DST + DST_ARENA*1 MiB + 0x0002_0000 + (iy*192 + ix)*32`, with
byte 0 = R S8, byte 1 = G S8, byte 2 = B S8, bytes 3..31 zero.  Scratch size =
24,576 x 32 = 786,432 B, ending below the 1 MiB arena boundary.  Pass 2 reads
the same beats back on the client-2 read port.  The final tensor is at
`PRE_DST + DST_ARENA*1 MiB`.

### 17.8 Tensor layout and writer

- Destination: contiguous S8 CHW, `addr = PRE_DST + arena*0x0010_0000 +
  c*(DST_W*DST_H) + y*DST_W + x` for MODEL 0/1/2, and `c=0` for MODEL 3.
- S8 = U8 ^ 8'h80 (subtract 128 modulo 256), so pad U8 128 -> S8 0.
- The writer emits full 32-byte beats in increasing address order within a
  row, one ODMA (client 3) single-beat write per beat, 32-bit full byte mask.
  `DST_W` is a multiple of 32 so every row is a whole number of beats.
- The preprocess uses client 2 as a read master (row fetches = 8-beat bursts,
  plate pass-2 scratch sample = 1 beat) and client 3 as a 1-beat write master.
  The P10 top connects these ports directly to `eits_p10_ddr_arb` clients 2/3;
  no new arbiter client is added.
- `PRE_DONE` is asserted only after the write FIFO is empty and the last write
  response has returned.  `PRE_STATUS.BUSY` drops in the same cycle.

### 17.9 P8-04 acceptance evidence

`tools/gen_preprocess_vectors.py` generates the source frame and the five
expected tensors (coarse, helmet, plate identity, plate perspective, OCR) from
the oracle arithmetic; `tb/tb_eits_p10_preprocess.v` must match every 32-byte
beat.  `tb/tb_eits_p10_cam_cdc.v` covers camera writer -> 512x256 async FIFO ->
ODMA client 3 with two frames, FIFO full/empty, backpressure, ring overflow and
frame_base/seq/EOF; `tb/tb_eits_p10_cam_preprocess.v` runs the full camera ->
FIFO -> DMA -> DDR -> preprocess -> tensor path bit-exact for the coarse model.
Evidence (S2): preprocess TB 28,692 checks, cam CDC 560, integration 80,647,
all errors=0; Verilator/Yosys clean; preprocess OOC 75.151 MHz (waiver
W-P10-PREPROCESS, 50 MHz top-clock plan) and bridge OOC 129.538/228.741 MHz.

## 18. S3 integration status (2026-11-11)

This section records the S3 implementation status; it does not change the
frozen record contract of §1–§17.

- `eits_p10_conv_parent.v` is the P10 compact parent.  It forwards the command like the canonical parent and emits the
  full DENSE PLAN stream (pixels*K records, `s1` from command bit 1898; see INTERFACE.md 5.1); non-DENSE kinds emit none.
  It intentionally omits the full proof intrinsic checker; the generator `--check --check-identity-overlay` and the
  record-loader TB remain the proof checker of record, and `tb/tb_eits_p10_conv_parent.v` is the plan-equivalence TB
  against `eits_conv_parent_adapter` (CR-P0-05 (b)).
- `eits_engine_top_full.v` instantiates the canonical source hub, weight
  bank, shared numeric domain, output store and tile controller, the compact
  parent, the record loader, the P10 NULL_CONV kernels and the output drain.
  The dynamic records are wired from the live stores/hub:
  `source_pool_status` from `pool_generation/loaded/mode/lease`,
  `weight_binding` from the weight bank owner/layer/rows/layer_valid plus the
  command corr fields, `output_binding` from the command descriptor/lease/job/
  tags, and `src_rsp_record` from the hub response fields.
- P12-01 (Campaign P10, 2026-11-11): the handshake skeleton is fixed and verified (`tools/run_engine_smoke.sh`); the
  earlier stall in `WAIT_NUM_PERMIT` was caused by two reversed assigns in the top (F1/F2), not by the Icarus model. No
  numeric result is claimed (weights and sources are zero templates).
- No `P8-10_READY`/`TOP_READY` is claimed.  See `worklogs/RTL_STATUS.md` for evidence and the resume list.
