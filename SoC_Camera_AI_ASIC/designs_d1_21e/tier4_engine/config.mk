# tier4_engine (live d1_21e RTL snapshot)
export DESIGN_NAME = eits_engine_top_full
export PLATFORM    = asap7

_TIER_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
_ASIC_RTL := $(_TIER_DIR)/../../RTL/asic_d1_21e
_CLOSURE  := $(_TIER_DIR)/../../RTL/closure_d1_21e/tier4_engine.f
export VERILOG_FILES = $(addprefix $(_ASIC_RTL)/,$(shell sed -e '/^\#/d' -e '/^$$/d' $(_CLOSURE)))
export SDC_FILE      = $(_TIER_DIR)/constraint.sdc


export VERILOG_DEFINES            = -DEITS_DOT16_BEHAV=1 -DASIC_DPB_DEPTH=64 -DASIC_SP_DEPTH=16 -DASIC_SDPB_DEPTH=16
export SYNTH_MEMORY_MAX_BITS      = 8192
export SYNTH_MOCK_LARGE_MEMORIES  = 1
export SYNTH_HIERARCHICAL         = 1
export SYNTH_MINIMUM_KEEP_SIZE    = 4000
export CORE_UTILIZATION           = 30
export CORE_ASPECT_RATIO          = 1
export CORE_MARGIN                = 2.0
export PLACE_DENSITY              = 0.40

export ABC_AREA          = 0
export TNS_END_PERCENT   = 100
export EQUIVALENCE_CHECK = 0
export LEC_CHECK         = 0
