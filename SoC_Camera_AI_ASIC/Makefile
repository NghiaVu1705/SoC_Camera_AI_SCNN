# ==============================================================================
# Makefile - EyeInTheSky ASIC port: RTL -> GDSII with OpenROAD/ORFS on ASAP7.
#
# One directory per "tier" (design under test) in designs/<tier>/:
#     designs/<tier>/config.mk        ORFS design config (DESIGN_NAME, util, ...)
#     designs/<tier>/constraint.sdc   SDC template, __CLK_PERIOD_PS__ placeholder
# Results (text reports only) go to Report-OpenROAD/<tier>/.
# Large artefacts (gds/odb/def/spef) stay in the ORFS tree; the report records
# their path and SHA-256.
#
# Entry points:
#     make DESIGN=<tier> flow          synth -> floorplan -> place -> cts -> route
#                                      -> gds, then report + frame (frame gated)
#     make DESIGN=<tier> synth|floorplan|place|cts|route|gds
#     make DESIGN=<tier> PERIOD=<ps> flow   same flow, clock period override
#     make DESIGN=<tier> report        collect ASIC_SUMMARY_REPORT.md + metrics.json
#     make DESIGN=<tier> clean         remove this design's ORFS results
#     make snapshot                    re-snapshot the FPGA RTL + patch -> RTL/asic
#     make DESIGN=<tier> rtl-check     Yosys hierarchy -check + Verilator lint
#     make help
#
# All ORFS invocations go through the space-free symlink /tmp/SoC_Camera_AI_ASIC
# because the project lives under an iCloud path with spaces.
# ==============================================================================

SHELL := /bin/bash

OPENROAD_HOME ?= $(HOME)/Documents/OpenROAD
ORFS_DIR      ?= $(OPENROAD_HOME)/ORFS_Source
FLOW_DIR      ?= $(ORFS_DIR)/flow

# Tier selection: one of designs/<tier>/
DESIGN        ?= tier1_csr
# Optional clock period override in ps (empty = the tier's CLK_PERIOD_PS)
PERIOD        ?=

SAFE_LINK     := /tmp/SoC_Camera_AI_ASIC
# Re-point the space-free symlink only when needed: recreating it on every make
# invocation races with a concurrent make in the same project.
_LINK_NOW     := $(shell readlink $(SAFE_LINK) 2>/dev/null)
ifneq ($(_LINK_NOW),$(CURDIR))
_SETUP_LINK   := $(shell ln -sfn "$(CURDIR)" $(SAFE_LINK))
endif

TIER_DIR      := $(SAFE_LINK)/designs/$(DESIGN)
CONFIG_MK     := $(TIER_DIR)/config.mk
SDC_TEMPLATE  := $(TIER_DIR)/constraint.sdc
REPORT_DIR    := $(CURDIR)/Report-OpenROAD/$(DESIGN)
SCRIPTS_DIR   := $(SAFE_LINK)/scripts
PYTHON        ?= python3
# klayout's python bindings live in the CommandLineTools interpreter here, not in
# the Homebrew one that the flow PATH puts first: pick the first one that works.
KLAYOUT_PYTHON ?= $(shell for p in /usr/bin/python3 python3; do                     $$p -c 'import klayout.db' >/dev/null 2>&1 && { echo $$p; break; }; done)

ifeq ($(wildcard $(CONFIG_MK)),)
$(error unknown DESIGN '$(DESIGN)': $(CONFIG_MK) not found. Tiers: $(notdir $(wildcard $(SAFE_LINK)/designs/*)))
endif

# Clock period: the tier default, overridable with PERIOD=<ps>
CLK_PERIOD_PS ?= $(shell sed -n 's/^CLK_PERIOD_PS[[:space:]]*[?:]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' \
                            $(TIER_DIR)/config.mk | tail -1)
ifneq ($(PERIOD),)
CLK_PERIOD_PS := $(PERIOD)
endif
ifeq ($(CLK_PERIOD_PS),)
$(error $(CONFIG_MK) does not define CLK_PERIOD_PS and PERIOD= was not given)
endif

TOP           := $(shell sed -n 's/^export DESIGN_NAME[[:space:]]*=[[:space:]]*\(.*\)/\1/p' $(CONFIG_MK) | tail -1)
BUILD_DIR     := $(SAFE_LINK)/build/$(DESIGN)
SDC_OUT       := $(BUILD_DIR)/constraint_$(CLK_PERIOD_PS)ps.sdc
FLOW_VARIANT  ?= $(if $(PERIOD),p$(CLK_PERIOD_PS)ps,base)

BREW_PREFIX   := $(shell [ -x /opt/homebrew/bin/brew ] && echo /opt/homebrew || echo /usr/local)
export PATH   := $(BREW_PREFIX)/opt/coreutils/libexec/gnubin:$(BREW_PREFIX)/opt/gnu-sed/libexec/gnubin:\
$(OPENROAD_HOME)/Sky130_Workspace/bin:$(ORFS_DIR)/tools/install/OpenROAD/bin:\
$(ORFS_DIR)/tools/install/yosys/bin:$(BREW_PREFIX)/bin:$(PATH)

ORFS_FLAGS    := DESIGN_CONFIG=$(CONFIG_MK) SDC_FILE=$(SDC_OUT) FLOW_VARIANT=$(FLOW_VARIANT) \
                 EQUIVALENCE_CHECK=0 LEC_CHECK=0
STAGE_CSV     := $(REPORT_DIR)/stage_metrics.csv
STAGE_LOG_DIR := $(REPORT_DIR)/logs

.PHONY: all flow synth floorplan place cts route gds drc finish report frame view-frame \
        gui clean help snapshot rtl-check rtl-closure mem-report

all: flow

# --- generated SDC (period substitution keeps the tier SDC single-sourced) ---
$(SDC_OUT): $(SDC_TEMPLATE)
	@mkdir -p $(BUILD_DIR)
	@sed -e 's/__CLK_PERIOD_PS__/$(CLK_PERIOD_PS)/' $< > $@
	@echo "[SDC] $(DESIGN): $(CLK_PERIOD_PS) ps -> $@"

# --- flow stages ------------------------------------------------------------
flow: synth floorplan place cts route gds
	@$(MAKE) --no-print-directory DESIGN=$(DESIGN) PERIOD=$(PERIOD) report
	@$(MAKE) --no-print-directory DESIGN=$(DESIGN) frame

synth: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" synth "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) synth

floorplan: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" floorplan "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) floorplan

place: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" place "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) place

cts: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" cts "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) cts

route: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" route "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) route

# final GDS build (also runs the finish/STA stage)
gds: $(SDC_OUT)
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" gds "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) gds

# KLayout sign-off-style DRC on the final GDS (asap7.lydrc deck from the platform)
drc: gds
	@$(SCRIPTS_DIR)/stage_run.sh "$(DESIGN)" drc "$(STAGE_LOG_DIR)" "$(STAGE_CSV)" -- \
	    $(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) drc

finish: gds

# --- reports ---------------------------------------------------------------
report: $(SDC_OUT)
	@mkdir -p "$(REPORT_DIR)"
	@$(PYTHON) "$(SCRIPTS_DIR)/collect_report.py" \
	    --flow "$(FLOW_DIR)" --report "$(REPORT_DIR)" --design "$(DESIGN)" \
	    --top $(TOP) --platform asap7 --variant $(FLOW_VARIANT) \
	    --period-ps $(CLK_PERIOD_PS) --stage-csv "$(STAGE_CSV)"

# --- padframe (only for small pad counts) ----------------------------------
FRAME_MAX_PORTS ?= 64
frame: report
	@echo "[FRAME] python: $(KLAYOUT_PYTHON)"
	@$(KLAYOUT_PYTHON) "$(SCRIPTS_DIR)/generate_io_frame.py" --report-dir "$(REPORT_DIR)" \
	    --design "$(DESIGN)" --top $(TOP) --max-pads $(FRAME_MAX_PORTS)
	@$(KLAYOUT_PYTHON) "$(SCRIPTS_DIR)/render_layout_preview.py" --report-dir "$(REPORT_DIR)" \
	    --design "$(DESIGN)" --top $(TOP) || true

view-frame:
	@open "$(REPORT_DIR)/raw_reports/final_chip_with_io_frame.svg"

gui:
	@if [ -f "$(FLOW_DIR)/results/asap7/$(TOP)/$(FLOW_VARIANT)/6_final.odb" ]; then \
	    openroad -gui -db $(FLOW_DIR)/results/asap7/$(TOP)/$(FLOW_VARIANT)/6_final.odb; \
	elif [ -f "$(FLOW_DIR)/results/asap7/$(TOP)/$(FLOW_VARIANT)/2_floorplan.odb" ]; then \
	    openroad -gui -db $(FLOW_DIR)/results/asap7/$(TOP)/$(FLOW_VARIANT)/2_floorplan.odb; \
	else \
	    echo "no ODB for $(DESIGN): run 'make DESIGN=$(DESIGN) flow' first"; fi

# --- RTL snapshot / checks -------------------------------------------------
snapshot:
	@$(SCRIPTS_DIR)/make_asic_rtl.sh

rtl-check: snapshot
	@$(SCRIPTS_DIR)/check_asic_rtl.sh --design $(DESIGN)

rtl-closure: snapshot
	@$(SCRIPTS_DIR)/check_asic_rtl.sh --design $(DESIGN) --closure-only

mem-report:
	@$(PYTHON) "$(SCRIPTS_DIR)/mem_inventory.py" --design $(DESIGN)

# --- cleanup ---------------------------------------------------------------
clean:
	@echo "[CLEAN] $(DESIGN) (DESIGN_NAME from $(CONFIG_MK), variant $(FLOW_VARIANT))"
	@$(MAKE) -C $(FLOW_DIR) $(ORFS_FLAGS) clean_all
	@rm -rf "$(REPORT_DIR)"

help:
	@echo "EyeInTheSky ASIC port (OpenROAD/ORFS + ASAP7) - tiers in designs/"
	@echo "  tiers: $(notdir $(wildcard $(SAFE_LINK)/designs/*))"
	@echo "  make DESIGN=<tier> flow       synth->floorplan->place->cts->route->gds + report"
	@echo "  make DESIGN=<tier> synth|floorplan|place|cts|route|gds   single stage"
	@echo "  make DESIGN=<tier> drc        KLayout DRC (asap7.lydrc) on the final GDS"
	@echo "  make DESIGN=<tier> PERIOD=<ps> flow                     clock period override"
	@echo "  make DESIGN=<tier> report     ASIC_SUMMARY_REPORT.md + metrics.json"
	@echo "  make DESIGN=<tier> clean      remove that design's ORFS results + report"
	@echo "  make snapshot                 re-snapshot FPGA RTL and rebuild RTL/asic"
	@echo "  make DESIGN=<tier> rtl-check  Yosys hierarchy -check + Verilator lint"
	@echo "  make DESIGN=<tier> mem-report memory inventory used by the tier"
	@echo "  make frame / view-frame / gui"
