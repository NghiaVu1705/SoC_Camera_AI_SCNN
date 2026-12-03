# tier3_source - source transport: eits_source_hub + 64-channel DPB source pool
# (the block that owns the biggest BSRAM pool of the engine).  Memory strategy:
# the Gowin DPB depth is reduced with -DASIC_DPB_DEPTH so the pool maps to
# flip-flops; the real 1024x16 depth would need SRAM macros (see the report).
export DESIGN_NAME = eits_source_hub
export PLATFORM    = asap7

# Default clock period in ps (ASAP7 liberty time_unit = 1 ps).  Override with
# `make DESIGN=tier3_source PERIOD=<ps> flow`.
CLK_PERIOD_PS      ?= 3000

# --- RTL file list: Yosys closure if it exists, otherwise the whole RTL/asic ---
_TIER_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
_TIER     := $(notdir $(_TIER_DIR))
_ASIC_RTL := $(_TIER_DIR)/../../RTL/asic
_CLOSURE  := $(_TIER_DIR)/../../RTL/closure/$(_TIER).f
ifeq ($(wildcard $(_CLOSURE)),)
export VERILOG_FILES = $(sort $(wildcard $(_ASIC_RTL)/*.v))
else
export VERILOG_FILES = $(addprefix $(_ASIC_RTL)/,$(shell sed -e '/^\#/d' -e '/^$$/d' $(_CLOSURE)))
endif
export SDC_FILE = $(_TIER_DIR)/../../build/$(_TIER)/constraint_$(CLK_PERIOD_PS)ps.sdc

# --- memory strategy -------------------------------------------------------
# 64 asic_dpb instances; depth 32 keeps the FF-mapped pool affordable while the
# address field and the byte enables stay identical to the vendor primitive.
export VERILOG_DEFINES        = -DASIC_DPB_DEPTH=32
export SYNTH_MEMORY_MAX_BITS  = 1000000
export SYNTH_HIERARCHICAL     = 1
export SYNTH_MINIMUM_KEEP_SIZE = 1000

# --- floorplan / place -----------------------------------------------------
export CORE_UTILIZATION  = 35
export CORE_ASPECT_RATIO = 1
export CORE_MARGIN       = 2.0
export PLACE_DENSITY     = 0.40

# --- synthesis / timing ----------------------------------------------------
export ABC_AREA           = 0
export TNS_END_PERCENT    = 100
export EQUIVALENCE_CHECK  = 0
export LEC_CHECK          = 0
