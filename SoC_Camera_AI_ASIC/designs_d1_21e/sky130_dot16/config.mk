# sky130_dot16 (live d1_21e RTL snapshot)
export DESIGN_NAME = eits_p10_dot16
export PLATFORM    = sky130hd

_TIER_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
_ASIC_RTL := $(_TIER_DIR)/../../RTL/asic_d1_21e
_CLOSURE  := $(_TIER_DIR)/../../RTL/closure_d1_21e/tier2_dot16.f
export VERILOG_FILES = $(addprefix $(_ASIC_RTL)/,$(shell sed -e '/^\#/d' -e '/^$$/d' $(_CLOSURE)))
export SDC_FILE      = $(_TIER_DIR)/constraint.sdc


export VERILOG_DEFINES       = -DEITS_DOT16_BEHAV=1
export SYNTH_MEMORY_MAX_BITS = 1000000
export CORE_UTILIZATION      = 35
export CORE_ASPECT_RATIO     = 1
export CORE_MARGIN           = 10.0
export PLACE_DENSITY         = 0.45
export SYNTH_HIERARCHICAL    = 0

export ABC_AREA          = 0
export TNS_END_PERCENT   = 100
export EQUIVALENCE_CHECK = 0
export LEC_CHECK         = 0
