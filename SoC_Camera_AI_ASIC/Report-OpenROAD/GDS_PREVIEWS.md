# GDSII previews (ASAP7)

Batch-rendered PNG views of every GDS this flow has produced so far. Opened with
KLayout's offscreen renderer (`klayout.db` / `LayoutView.save_image`), because the
`klayout` on this machine is a Python-API wrapper only - there is no KLayout GUI
binary, Magic needs XQuartz, and no other GDS viewer is installed.

## Files

| Tier | Top cell | Die (um) | Cells | GDS | SHA-256 (GDS) | Preview |
|---|---|---|---|---|---|---|
| tier1_csr | eits_p10_csr | 86.78 x 86.78 | 81 | 30.2 MB | `4c73a37bdf4391c8934c4ce44def0fc60136c54f5aa0ae94d6e6b8a104eac2af` | [tier1_csr_gds_preview.png](tier1_csr/gds_preview/tier1_csr_gds_preview.png) |
| tier2_dot16 | eits_dot16 | 54.33 x 54.33 | 65 | 9.1 MB | `f00aecefb59803661f9736af1ea6f831a6daf34e10d01d27a3d25a5372463824` | [tier2_dot16_gds_preview.png](tier2_dot16/gds_preview/tier2_dot16_gds_preview.png) |

GDS source of truth stays in the ORFS tree (large artefacts are not copied here):

```
/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.gds
/Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_dot16/base/6_final.gds
```

Both were written by the `gds` stage (`Report-OpenROAD/<tier>/logs/gds.log`, rc=0:
`6_1_merged.gds` -> `6_final.gds`, "All LEF cells have matching GDS/OAS cells",
"No orphan cells in the final layout").

## What the image shows

Left panel: full die, routing stack only (M1-M7) - standard cells are hidden so the
power grid and signal routing stay legible at die scale. Right panel: 1.6 um x 1.6 um
window at die centre with every layer (GATE/COMP/M0/V0/M1..M6), i.e. what the cell
internals actually look like. Both panels are drawn in die coordinates with scale bars.

## Regenerate

```bash
python3 scripts/preview_gds.py \
  --gds /Users/m1/Documents/OpenROAD/ORFS_Source/flow/results/asap7/eits_p10_csr/base/6_final.gds \
  --out  Report-OpenROAD/tier1_csr/gds_preview/tier1_csr_gds_preview.png \
  --title "tier1_csr - eits_p10_csr (ASAP7)" --detail-um 1.6 --size 1800
```

`--detail-um` sets the zoom window (um) and `--size` the per-panel render resolution.
The script only reads the GDS; layer colours/order are a local palette in
`scripts/preview_gds.py` (ASAP7 layer numbers per `platforms/asap7/KLayout/asap7.lyt`).

## Tiers without a GDS

No layout exists yet for the other three tiers - the flow stopped earlier:

| Tier | Last stage run | rc | Note |
|---|---|---|---|
| tier2_numeric | route | 2 | route target stopped on a missing `5_1_grt.sdc` (stale results), no `gds` stage attempted |
| tier3_source | floorplan | 0 | stopped after floorplan |
| tier4_engine | synth | 0 | synth only (43 min, 6.9 GB peak RSS) |

Per `Report-OpenROAD/<tier>/stage_metrics.csv` and `logs/`.
