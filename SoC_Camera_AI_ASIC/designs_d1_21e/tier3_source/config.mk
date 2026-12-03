# tier3_source (live d1_21e RTL snapshot)
export DESIGN_NAME = eits_p10_source_hub_c3
export PLATFORM    = asap7

_TIER_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
_ASIC_RTL := $(_TIER_DIR)/../../RTL/asic_d1_21e
_CLOSURE  := $(_TIER_DIR)/../../RTL/closure_d1_21e/tier3_source.f
export VERILOG_FILES = $(addprefix $(_ASIC_RTL)/,$(shell sed -e '/^\#/d' -e '/^$$/d' $(_CLOSURE)))
export SDC_FILE      = $(_TIER_DIR)/constraint.sdc


export VERILOG_DEFINES          = -DASIC_DPB_DEPTH=32
export VERILOG_TOP_PARAMS       = BROADCAST_DW_LANE 1 ENGINE_POOL_TRIM 1 TRUSTED_BUS 1 SLIM_LOAD_ROW 1
export SYNTH_MEMORY_MAX_BITS    = 1000000
export SYNTH_HIERARCHICAL       = 1
export SYNTH_MINIMUM_KEEP_SIZE  = 1000
export CORE_UTILIZATION         = 35
export CORE_ASPECT_RATIO        = 1
export CORE_MARGIN              = 2.0
export PLACE_DENSITY            = 0.40

export ABC_AREA          = 0
export TNS_END_PERCENT   = 100
export EQUIVALENCE_CHECK = 0
export LEC_CHECK         = 0
