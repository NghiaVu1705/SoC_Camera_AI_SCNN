# ==============================================================================
# config.mk (project root) - compatibility shim only.
#
# The real configuration is per tier in designs/<tier>/config.mk.  The project
# Makefile always calls ORFS with
#     DESIGN_CONFIG=<project>/designs/<tier>/config.mk
# so this file is only used when someone points DESIGN_CONFIG at the project
# root directly, e.g.
#     make -C $(ORFS)/flow DESIGN_CONFIG=$PWD/config.mk DESIGN=tier1_csr synth
# (the tier name selects which designs/<tier>/config.mk is included).
#
# It deliberately contains no design name, RTL path or clock period.
# ==============================================================================
_SELF_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))

ifeq ($(strip $(DESIGN)),)
$(error DESIGN is not set: pass DESIGN=<tier>. Tiers: $(notdir $(wildcard $(_SELF_DIR)/designs/*)))
endif

ifeq ($(wildcard $(_SELF_DIR)/designs/$(DESIGN)/config.mk),)
$(error unknown DESIGN '$(DESIGN)': $(_SELF_DIR)/designs/$(DESIGN)/config.mk not found)
endif

include $(_SELF_DIR)/designs/$(DESIGN)/config.mk
