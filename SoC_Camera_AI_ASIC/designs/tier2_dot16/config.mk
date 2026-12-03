# tier2_dot16 - compute primitive: eits_dot16, the 16-lane SIMD dot product
# (16 inferred 8x8->16 multipliers + adder tree).  Small enough to route in the
# time budget, and it is the arithmetic core that dominates the numeric domain.
export DESIGN_NAME = eits_dot16
export PLATFORM    = asap7

# Default clock period in ps (ASAP7 liberty time_unit = 1 ps).  Override with
# `make DESIGN=tier2_dot16 PERIOD=<ps> flow`.
CLK_PERIOD_PS      ?= 2500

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
# Pipeline registers only, no RAM array: everything maps to flip-flops.
export SYNTH_MEMORY_MAX_BITS = 1000000

# --- floorplan / place -----------------------------------------------------
export CORE_UTILIZATION  = 40
export CORE_ASPECT_RATIO = 1
export CORE_MARGIN       = 2.0
export PLACE_DENSITY     = 0.45

# --- synthesis / timing ----------------------------------------------------
export SYNTH_HIERARCHICAL = 0
export ABC_AREA           = 0
export TNS_END_PERCENT    = 100
export EQUIVALENCE_CHECK  = 0
export LEC_CHECK          = 0
