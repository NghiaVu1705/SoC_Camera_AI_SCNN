"""Upgraded training, RepBN structural re-parameterization, KD, and QAT pipeline for EITS SCNN models.

All models fold algebraically back into the exact frozen FPGA DevGraphModel topologies
(perception_coarse_dev_a95, helmet_roi96_dev_v1, plate_roi128x192_dev_v1, ocr_line32x160_dev_v1)
with zero extra runtime operators and full INT8 bit-exact parity.
"""
