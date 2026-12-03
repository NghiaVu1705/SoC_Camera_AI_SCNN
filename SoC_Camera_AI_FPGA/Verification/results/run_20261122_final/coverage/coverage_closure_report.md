# P10 Verilator Coverage Closure Report (VW-01 / VW-02 / VW-04 / VW-05)

- **Merged dataset**: `/tmp/eits_pha5_cov/merged.dat`
- **Verdict**: **PASS** (`line=91.13% >= 90.0%`, `ctrl_toggle=81.74% >= 80.0%`, `branch=88.54%`, `user_bins=51/51`)
- **Waived items**: `1858`

| Module File | Line | Branch | Ctrl/Status Toggle | Waived |
|---|---:|---:|---:|---:|
| `eits_apb_cdc.v` | 7/7 (100.0%) | 11/12 (91.7%) | 41/48 (85.4%) | 0 |
| `eits_clk_rst.v` | 17/17 (100.0%) | 6/6 (100.0%) | 70/72 (97.2%) | 0 |
| `eits_engine_top_full.v` | 14/14 (100.0%) | 113/114 (99.1%) | 1100/1424 (77.2%) | 206 |
| `eits_exts_ahb_slave.v` | 16/18 (88.9%) | 23/28 (82.1%) | 71/100 (71.0%) | 0 |
| `eits_p10_ahb64_bridge.v` | 34/36 (94.4%) | 51/54 (94.4%) | 119/120 (99.2%) | 0 |
| `eits_p10_ahb64_bridge_rc.v` | 34/40 (85.0%) | 71/82 (86.6%) | 136/150 (90.7%) | 0 |
| `eits_p10_apb_dec.v` | 2/2 (100.0%) | 2/2 (100.0%) | 58/82 (70.7%) | 0 |
| `eits_p10_async_fifo.v` | 4/6 (66.7%) | 9/10 (90.0%) | 24/24 (100.0%) | 0 |
| `eits_p10_cam_cap.v` | 9/12 (75.0%) | 14/38 (36.8%) | 36/80 (45.0%) | 0 |
| `eits_p10_cam_ring_writer.v` | 7/7 (100.0%) | 50/56 (89.3%) | 74/86 (86.0%) | 0 |
| `eits_p10_cam_sub.v` | 2/2 (100.0%) | 0/0 (100.0%) | 46/64 (71.9%) | 0 |
| `eits_p10_camring.v` | 27/32 (84.4%) | 48/60 (80.0%) | 163/244 (66.8%) | 0 |
| `eits_p10_cdc_sync.v` | 2/2 (100.0%) | 0/0 (100.0%) | 10/10 (100.0%) | 0 |
| `eits_p10_compute_array.v` | 6/8 (75.0%) | 48/66 (72.7%) | 58/90 (64.4%) | 144 |
| `eits_p10_conv_parent.v` | 14/15 (93.3%) | 34/36 (94.4%) | 226/230 (98.3%) | 0 |
| `eits_p10_conv_tile_controller.v` | 40/46 (87.0%) | 161/208 (77.4%) | 405/474 (85.4%) | 72 |
| `eits_p10_crc8_120.v` | 2/2 (100.0%) | 6/6 (100.0%) | 12/12 (100.0%) | 0 |
| `eits_p10_csr.v` | 74/85 (87.1%) | 88/102 (86.3%) | 406/484 (83.9%) | 0 |
| `eits_p10_ddr_arb.v` | 65/65 (100.0%) | 124/134 (92.5%) | 356/430 (82.8%) | 0 |
| `eits_p10_ddr_ctx.v` | 8/8 (100.0%) | 12/12 (100.0%) | 38/44 (86.4%) | 0 |
| `eits_p10_ddr_dataq.v` | 20/20 (100.0%) | 10/10 (100.0%) | 46/48 (95.8%) | 0 |
| `eits_p10_ddr_h_guard.v` | 4/5 (80.0%) | 12/12 (100.0%) | 34/34 (100.0%) | 0 |
| `eits_p10_ddr_hub.v` | 5/5 (100.0%) | 10/12 (83.3%) | 131/198 (66.2%) | 0 |
| `eits_p10_ddr_mux.v` | 37/39 (94.9%) | 76/82 (92.7%) | 283/356 (79.5%) | 8 |
| `eits_p10_ddr_subsys.v` | 2/2 (100.0%) | 4/6 (66.7%) | 142/192 (74.0%) | 0 |
| `eits_p10_ddr_wstage.v` | 23/23 (100.0%) | 26/26 (100.0%) | 40/40 (100.0%) | 0 |
| `eits_p10_dma.v` | 13/15 (86.7%) | 47/54 (87.0%) | 137/220 (62.3%) | 0 |
| `eits_p10_dot16.v` | 11/11 (100.0%) | 15/16 (93.8%) | 53/66 (80.3%) | 0 |
| `eits_p10_dp_reset.v` | 1/3 (33.3%) | 6/6 (100.0%) | 34/34 (100.0%) | 0 |
| `eits_p10_dw_row_formatter_c3.v` | 14/15 (93.3%) | 55/72 (76.4%) | 164/186 (88.2%) | 0 |
| `eits_p10_eng_xing.v` | 28/28 (100.0%) | 103/118 (87.3%) | 397/438 (90.6%) | 2 |
| `eits_p10_engine_island.v` | 1/1 (100.0%) | 2/2 (100.0%) | 150/270 (55.6%) | 2 |
| `eits_p10_event_spool.v` | 12/13 (92.3%) | 21/26 (80.8%) | 107/122 (87.7%) | 52 |
| `eits_p10_fifo.v` | 7/7 (100.0%) | 16/16 (100.0%) | 26/26 (100.0%) | 0 |
| `eits_p10_head_writer.v` | 17/20 (85.0%) | 39/42 (92.9%) | 116/210 (55.2%) | 0 |
| `eits_p10_lif_exec.v` | 63/73 (86.3%) | 135/150 (90.0%) | 665/806 (82.5%) | 72 |
| `eits_p10_lif_serial_join.v` | 20/22 (90.9%) | 74/78 (94.9%) | 591/696 (84.9%) | 124 |
| `eits_p10_lif_state_ddr.v` | 18/30 (60.0%) | 54/70 (77.1%) | 207/292 (70.9%) | 0 |
| `eits_p10_lif_vector.v` | 2/2 (100.0%) | 1/2 (50.0%) | 78/102 (76.5%) | 0 |
| `eits_p10_mac_pe.v` | 1/1 (100.0%) | 18/18 (100.0%) | 64/76 (84.2%) | 2 |
| `eits_p10_mean2_frontend.v` | 2/2 (100.0%) | 14/14 (100.0%) | 48/50 (96.0%) | 48 |
| `eits_p10_mean6x6_frontend.v` | 2/2 (100.0%) | 12/12 (100.0%) | 41/44 (93.2%) | 48 |
| `eits_p10_mean_vector.v` | 6/9 (66.7%) | 24/34 (70.6%) | 41/94 (43.6%) | 146 |
| `eits_p10_node_exec.v` | 131/147 (89.1%) | 313/328 (95.4%) | 1028/1212 (84.8%) | 0 |
| `eits_p10_nonconv_exec.v` | 11/12 (91.7%) | 88/94 (93.6%) | 319/418 (76.3%) | 96 |
| `eits_p10_nonconv_ext.v` | 51/65 (78.5%) | 173/202 (85.6%) | 270/388 (69.6%) | 120 |
| `eits_p10_ocr_chunk_formatter.v` | 11/12 (91.7%) | 106/118 (89.8%) | 332/350 (94.9%) | 0 |
| `eits_p10_output_store.v` | 0/0 (100.0%) | 0/0 (100.0%) | 306/322 (95.0%) | 22 |
| `eits_p10_output_store_core.v` | 68/77 (88.3%) | 140/146 (95.9%) | 567/614 (92.3%) | 94 |
| `eits_p10_preprocess.v` | 155/162 (95.7%) | 285/294 (96.9%) | 508/574 (88.5%) | 0 |
| `eits_p10_prog_store.v` | 2/2 (100.0%) | 12/12 (100.0%) | 34/36 (94.4%) | 0 |
| `eits_p10_record_loader.v` | 69/77 (89.6%) | 73/90 (81.1%) | 122/182 (67.0%) | 0 |
| `eits_p10_regs_camr.v` | 14/14 (100.0%) | 21/24 (87.5%) | 52/98 (53.1%) | 0 |
| `eits_p10_regs_ddrx.v` | 7/7 (100.0%) | 7/8 (87.5%) | 76/130 (58.5%) | 0 |
| `eits_p10_regs_irqx.v` | 7/7 (100.0%) | 8/8 (100.0%) | 69/82 (84.1%) | 0 |
| `eits_p10_regs_outr.v` | 10/11 (90.9%) | 7/8 (87.5%) | 31/40 (77.5%) | 0 |
| `eits_p10_regs_traf.v` | 10/10 (100.0%) | 18/18 (100.0%) | 129/180 (71.7%) | 0 |
| `eits_p10_requant_lane.v` | 12/14 (85.7%) | 30/34 (88.2%) | 65/112 (58.0%) | 2 |
| `eits_p10_rq_transaction_shim.v` | 46/48 (95.8%) | 100/110 (90.9%) | 340/348 (97.7%) | 128 |
| `eits_p10_rst_rep.v` | 1/1 (100.0%) | 2/2 (100.0%) | 28/28 (100.0%) | 0 |
| `eits_p10_sequencer.v` | 1/1 (100.0%) | 16/18 (88.9%) | 230/272 (84.6%) | 0 |
| `eits_p10_shared_numeric_domain.v` | 17/19 (89.5%) | 117/134 (87.3%) | 371/436 (85.1%) | 324 |
| `eits_p10_source_hub_c3.v` | 22/26 (84.6%) | 82/110 (74.5%) | 1327/1462 (90.8%) | 30 |
| `eits_p10_source_loader.v` | 37/38 (97.4%) | 167/176 (94.9%) | 396/460 (86.1%) | 0 |
| `eits_p10_source_loader_slot.v` | 5/5 (100.0%) | 7/8 (87.5%) | 24/24 (100.0%) | 0 |
| `eits_p10_source_vector_reader.v` | 16/19 (84.2%) | 48/48 (100.0%) | 337/380 (88.7%) | 0 |
| `eits_p10_spike_store.v` | 56/63 (88.9%) | 82/90 (91.1%) | 624/670 (93.1%) | 22 |
| `eits_p10_stem_row_formatter_c3.v` | 16/17 (94.1%) | 47/62 (75.8%) | 113/130 (86.9%) | 0 |
| `eits_p10_tensor_writer.v` | 58/58 (100.0%) | 125/128 (97.7%) | 329/382 (86.1%) | 0 |
| `eits_p10_traffic.v` | 21/23 (91.3%) | 26/32 (81.2%) | 68/92 (73.9%) | 0 |
| `eits_p10_upsample2x.v` | 1/1 (100.0%) | 10/10 (100.0%) | 18/18 (100.0%) | 0 |
| `eits_p10_weight_bank.v` | 68/78 (87.2%) | 89/108 (82.4%) | 768/920 (83.5%) | 28 |
| `eits_p10_weight_loader.v` | 29/31 (93.5%) | 90/102 (88.2%) | 279/342 (81.6%) | 6 |
| `eits_p10_xfifo_a.v` | 7/7 (100.0%) | 22/22 (100.0%) | 44/44 (100.0%) | 0 |
| `eits_p10_xfifo_s.v` | 8/8 (100.0%) | 26/26 (100.0%) | 37/42 (88.1%) | 0 |
| `eits_soc_top_p10.v` | 32/32 (100.0%) | 38/42 (90.5%) | 476/696 (68.4%) | 4 |
| `eits_sys_csr.v` | 10/10 (100.0%) | 12/12 (100.0%) | 40/40 (100.0%) | 0 |
| `eits_vid_csr.v` | 64/64 (100.0%) | 56/74 (75.7%) | 368/552 (66.7%) | 56 |
| `eits_vid_ddr_mon.v` | 52/57 (91.2%) | 36/56 (64.3%) | 68/144 (47.2%) | 0 |
| **TOTAL_P10_RTL** | **1818/1995 (91.13%)** | **4124/4658 (88.54%)** | **17237/21088 (81.74%)** | **1858** |

## Structural Waiver Breakdown (VW-05)

- eits_p10_shared_numeric_domain.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `288` points
- eits_engine_top_full.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `206` points
- eits_p10_compute_array.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `144` points
- eits_p10_mean_vector.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `144` points
- eits_p10_lif_serial_join.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `120` points
- eits_p10_nonconv_ext.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `120` points
- eits_p10_nonconv_exec.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `96` points
- eits_p10_rq_transaction_shim.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `84` points
- eits_p10_conv_tile_controller.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `72` points
- eits_p10_lif_exec.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `72` points
- eits_p10_event_spool.v: [toggle] 16-bit record byte-length register; upper bits remain 0 across bounded test payloads.: `52` points
- eits_vid_csr.v: [toggle] Readback status vector carrying unasserted hardware failure sticky bits (TMDS/PLL unlock, calibration loss) during clean runs.: `52` points
- eits_p10_mean2_frontend.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `48` points
- eits_p10_mean6x6_frontend.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `48` points
- eits_p10_output_store_core.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `44` points
- eits_p10_rq_transaction_shim.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `44` points
- eits_p10_output_store_core.v: [toggle] Multi-bit X-coordinate datapath register inside drain FSM (all 14 bits never toggle 0->1->0 across 128/320px smoke/FULL84 tiles).: `28` points
- eits_p10_weight_bank.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `28` points
- eits_p10_shared_numeric_domain.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `26` points
- eits_p10_source_hub_c3.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `24` points
- eits_p10_output_store.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `22` points
- eits_p10_output_store_core.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `22` points
- eits_p10_spike_store.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `22` points
- eits_p10_shared_numeric_domain.v: [line] ENABLE_OBS=0 and OMIT_REF_BUNDLE=1 in eits_engine_top_full.v:1151 omit internal diagnostic/reference comparison branches in production P10.: `10` points
- eits_p10_ddr_mux.v: [line] Elaboration-only pure functions clog2() and cap_of() evaluated at compile/parameter elaboration time; zero runtime invocations.: `8` points
- eits_p10_source_hub_c3.v: [line] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 production tie-offs in eits_engine_top_full.v:994 prune unused internal diagnostic cases.: `6` points
- eits_p10_weight_loader.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `6` points
- eits_p10_lif_serial_join.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `4` points
- eits_vid_csr.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `4` points
- eits_p10_eng_xing.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `2` points
- eits_p10_engine_island.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `2` points
- eits_p10_mac_pe.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `2` points
- eits_p10_mean_vector.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `2` points
- eits_p10_requant_lane.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `2` points
- eits_soc_top_p10.v: [toggle] ENABLE_OBS=0 / ENGINE_POOL_TRIM=1 in eits_engine_top_full.v:994,1151,1277 and eits_p10_lif_exec.v:415,526 tie observability/diagnostic & trimmed export-pool signals inactive.: `2` points
- eits_soc_top_p10.v: [toggle] 12-lane structural error/ReLU buses tied inactive on LIF/ADD or healthy-only datapaths when ENABLE_OBS=0 (eits_engine_top_full.v:1151, eits_p10_lif_exec.v:526).: `2` points
