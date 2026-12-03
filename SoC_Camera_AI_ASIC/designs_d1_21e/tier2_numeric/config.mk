# tier2_numeric (live d1_21e RTL snapshot)
export DESIGN_NAME = eits_p10_shared_numeric_domain
export PLATFORM    = asap7

_TIER_DIR := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
_ASIC_RTL := $(_TIER_DIR)/../../RTL/asic_d1_21e
_CLOSURE  := $(_TIER_DIR)/../../RTL/closure_d1_21e/tier2_numeric.f
export VERILOG_FILES = $(addprefix $(_ASIC_RTL)/,$(shell sed -e '/^\#/d' -e '/^$$/d' $(_CLOSURE)))
export SDC_FILE      = $(_TIER_DIR)/constraint.sdc


export VERILOG_DEFINES       = -DEITS_DOT16_BEHAV=1
export VERILOG_TOP_PARAMS    = ENABLE_OBS 0 OMIT_REF_BUNDLE 1 CHECK_OWNER_PIPE 0 FOLD_RQ 1 SLIM_ADD_4LANE 1 TRUSTED_BUS 1
export SYNTH_MEMORY_MAX_BITS = 1000000
# Pin-bound block (13,473 parallel datapath pins need >= 1,294 um perimeter on M4/M5):
# FOLD_RQ=1 shrank logic to 15,632 um^2, so size die explicitly to 360x360 um (1,440 um perimeter).
export DIE_AREA              = 0 0 360 360
export CORE_AREA             = 4 4 356 356
export PLACE_DENSITY         = 0.25
export SYNTH_HIERARCHICAL    = 0

export ABC_AREA          = 0
export TNS_END_PERCENT   = 100
export EQUIVALENCE_CHECK = 0
export LEC_CHECK         = 0
