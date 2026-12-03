# tier4_engine - the whole engine (eits_engine_top_full).  Memory strategy:
# all BSRAM primitives are depth-reduced (-DASIC_DPB_DEPTH / -DASIC_SP_DEPTH) and
# mapped to flip-flops, i.e. the area/timing numbers are the LOGIC of the engine
# plus an FF model of its memories, not the real SRAM-based implementation.
export DESIGN_NAME = eits_engine_top_full
export PLATFORM    = asap7

# Default clock period in ps (ASAP7 liberty time_unit = 1 ps).  Override with
# `make DESIGN=tier4_engine PERIOD=<ps> flow`.
CLK_PERIOD_PS      ?= 4000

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
# Memory strategy for the whole engine (3.4 Mbit of BSRAM in the FPGA build):
#   1. the two BSRAM primitives are depth-reduced to 64x16 / 16x32 (1024 / 512
#      bit each) and mapped to flip-flops, so the primitive instances stay in
#      the netlist and their write ports / read muxes are counted;
#   2. every *inferred* RTL array larger than 8192 bits is shrunk to 1 row by
#      SYNTH_MOCK_LARGE_MEMORIES (ORFS/Yosys feature): the storage disappears
#      from the area, the surrounding logic does not.
# => the tier4 numbers are the LOGIC area/timing of the engine, not a memory
#    implementation.  See ASIC_SUMMARY_REPORT.md section 7.
export VERILOG_DEFINES            = -DASIC_DPB_DEPTH=64 -DASIC_SP_DEPTH=16
export SYNTH_MEMORY_MAX_BITS      = 8192
export SYNTH_MOCK_LARGE_MEMORIES  = 1
export SYNTH_HIERARCHICAL      = 1
export SYNTH_MINIMUM_KEEP_SIZE = 4000

# --- floorplan / place -----------------------------------------------------
export CORE_UTILIZATION  = 30
export CORE_ASPECT_RATIO = 1
export CORE_MARGIN       = 2.0
export PLACE_DENSITY     = 0.40

# --- synthesis / timing ----------------------------------------------------
export ABC_AREA           = 0
export TNS_END_PERCENT    = 100
export EQUIVALENCE_CHECK  = 0
export LEC_CHECK          = 0
