# Makefile - EITS V0 smoke test for the Andes AE350 core (Tang Mega 138K Pro Dock)
#
#   make fw          cross-build ELF / BIN / MAP / size into $(BUILD) (the scratch dir; V=1 shows commands)
#   make host-test   golden-model vectors, register-map check, job-table cross-check,
#                    mock-engine run of the whole firmware flow (no board needed)
#   make fw-variants compile-check the optional knobs (V1 camera, V2 VID, UART overrides) with -Werror
#   make fw-images   build the three images (V0, V1 camera, V2 VID) into $(IMAGES) and compare all three hashes
#                    with the git-tracked hardware/fpga/soc/artifacts/SHA256SUMS.txt
#   make clean       remove $(BUILD), $(HOSTDIR) and the fw-variants directories only
#
# GNU make 3.81 compatible (macOS). Build outputs never go into the repo tree:
# override with  make BUILD=/some/dir HOSTDIR=/some/other/dir
#
# Flash layout (see README.md): bitstream .fs at flash 0x000000, firmware .bin at
# 0x600000 (CPU sees it at 0x80000000, XIP), then power-cycle.
#
# Optional knobs (all default off):
#   EITS_UART_UCLK_HZ=100000000            if the UART turns out to run from a 100 MHz clock
#   EITS_UART_FORCE_OSC=16 EITS_UART_FORCE_DIV=27   fixed (OSC, DIV) instead of the search
#   EITS_V1_CAMERA=1                       camera front-end test (CAM slot 0xE8020000), see README.md
#   EITS_CAM_DUMP=1                        (with EITS_V1_CAMERA) also send the 160x90 gray image as a PGM
#   EITS_CAM_CFG_TIMEOUT_MS=3000           how long the camera bring-up may take
#   EITS_V2_VID=1                          V2A / V2B demo image: V0 + camera + VID block (HDMI + DDR3), VID slot
#                                          0xE8030000, see README.md section 9 (implies EITS_V1_CAMERA=1)
#   EITS_VID_SHELL_TIMEOUT_MS=3000         how long the DDR3 shell may take to reach RUN
#   EITS_VID_LOOP_FRAMES=8                 frames counted by the PRBS loopback window

ROOT      := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
REPO      := $(abspath $(ROOT)/../../..)

# scratch root outside the repository: recreated on demand (mkdir -p), nothing in it is an input
SCRATCH   ?= /private/tmp/eits_cc/ae350_smoke_fw
BUILD     ?= $(SCRATCH)/build
HOSTDIR   ?= $(SCRATCH)/host
TARGET    ?= eits_ae350_smoke

PY        ?= python3 -B
V         ?= 0
ifeq ($(V),1)
Q         :=
else
Q         := @
endif
CSR_MD    ?= $(REPO)/hardware/fpga/soc/ENGINE_CSR_V0.md
CAM_MD    ?= $(REPO)/hardware/fpga/soc/CAM_CSR_V1.md
VID_MD    ?= $(REPO)/hardware/fpga/soc/VID_CSR_V2.md
SUMS      ?= $(REPO)/hardware/fpga/soc/artifacts/SHA256SUMS.txt
IMAGES    ?= $(SCRATCH)/images
ORACLE    ?= $(REPO)/scripts/requant_scalar_reference.py

# ---------------------------------------------------------------- target ----
CROSS     ?= riscv64-elf-
CC        := $(CROSS)gcc
OBJCOPY   := $(CROSS)objcopy
OBJDUMP   := $(CROSS)objdump
SIZE      := $(CROSS)size
NM        := $(CROSS)nm

MARCH     ?= rv32imac_zicsr
MABI      ?= ilp32

DEFS :=
ifneq ($(EITS_UART_UCLK_HZ),)
DEFS += -DEITS_UART_UCLK_HZ=$(EITS_UART_UCLK_HZ)u
endif
ifneq ($(EITS_UART_FORCE_OSC),)
DEFS += -DEITS_UART_FORCE_OSC=$(EITS_UART_FORCE_OSC)u
endif
ifneq ($(EITS_UART_FORCE_DIV),)
DEFS += -DEITS_UART_FORCE_DIV=$(EITS_UART_FORCE_DIV)u
endif
ifneq ($(EITS_V1_CAMERA),)
DEFS += -DEITS_V1_CAMERA=$(EITS_V1_CAMERA)
endif
ifneq ($(EITS_CAM_DUMP),)
DEFS += -DEITS_CAM_DUMP=$(EITS_CAM_DUMP)
endif
ifneq ($(EITS_CAM_CFG_TIMEOUT_MS),)
DEFS += -DEITS_CAM_CFG_TIMEOUT_MS=$(EITS_CAM_CFG_TIMEOUT_MS)u
endif
# V2 (VID block) needs the camera code too: the V2 bitstreams carry the CAM slot
ifneq ($(filter-out 0,$(EITS_V2_VID)),)
DEFS += -DEITS_V2_VID=$(EITS_V2_VID)
ifeq ($(EITS_V1_CAMERA),)
DEFS += -DEITS_V1_CAMERA=1
endif
endif
ifneq ($(EITS_VID_SHELL_TIMEOUT_MS),)
DEFS += -DEITS_VID_SHELL_TIMEOUT_MS=$(EITS_VID_SHELL_TIMEOUT_MS)u
endif
ifneq ($(EITS_VID_LOOP_FRAMES),)
DEFS += -DEITS_VID_LOOP_FRAMES=$(EITS_VID_LOOP_FRAMES)u
endif

INC       := -I$(ROOT)/bsp -I$(ROOT)/src
CFLAGS    := -std=gnu11 -march=$(MARCH) -mabi=$(MABI) -mcmodel=medany -Os -g \
             -ffreestanding -fno-builtin -ffunction-sections -fdata-sections -fno-common \
             -fno-tree-loop-distribute-patterns -Wall -Wextra $(WERROR) $(INC) $(DEFS)
ASFLAGS   := $(CFLAGS)
LDFLAGS   := -T $(ROOT)/bsp/link.ld -nostdlib -Wl,--gc-sections -Wl,-Map=$(BUILD)/$(TARGET).map
LDLIBS    := -lgcc

SRCS_C    := bsp/trap.c src/main.c src/uart.c src/console.c src/eits_engine.c src/eits_cam.c src/vid.c \
             src/eits_golden.c src/eits_jobs.c src/mem.c
SRCS_S    := bsp/start.S
OBJS      := $(patsubst %.c,$(BUILD)/obj/%.o,$(SRCS_C)) $(patsubst %.S,$(BUILD)/obj/%.o,$(SRCS_S))

CFG_STAMP := $(BUILD)/.fw_config

.PHONY: all fw size clean fw-variants fw-images host-test host-regs host-golden host-mutation host-jobs \
        host-console host-uart host-cam host-mock host-vid FORCE
.NOTPARALLEL:

all: fw

fw: $(BUILD)/$(TARGET).elf $(BUILD)/$(TARGET).bin size

# A change of flags / knobs must rebuild everything (make cannot see it otherwise).
$(CFG_STAMP): FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n' 'CC=$(CC)' 'MARCH=$(MARCH)' 'MABI=$(MABI)' 'DEFS=$(DEFS)' 'WERROR=$(WERROR)' > $@.tmp
	@if test -r $@ && cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

$(BUILD)/obj/%.o: $(ROOT)/%.c $(CFG_STAMP)
	@mkdir -p $(dir $@)
	@echo "  CC    $*.c"
	$(Q)$(CC) $(CFLAGS) -MMD -MP -c $< -o $@

$(BUILD)/obj/%.o: $(ROOT)/%.S $(CFG_STAMP)
	@mkdir -p $(dir $@)
	@echo "  AS    $*.S"
	$(Q)$(CC) $(ASFLAGS) -MMD -MP -c $< -o $@

$(BUILD)/$(TARGET).elf: $(OBJS) $(ROOT)/bsp/link.ld
	@echo "  LINK  $(TARGET).elf (map: $(BUILD)/$(TARGET).map)"
	$(Q)$(CC) $(CFLAGS) $(OBJS) $(LDFLAGS) $(LDLIBS) -o $@

$(BUILD)/$(TARGET).bin: $(BUILD)/$(TARGET).elf
	@echo "  BIN   $(TARGET).bin"
	$(Q)$(OBJCOPY) -O binary $< $@

-include $(OBJS:.o=.d)

size: $(BUILD)/$(TARGET).elf $(BUILD)/$(TARGET).bin
	@$(SIZE) $(BUILD)/$(TARGET).elf
	@$(PY) $(ROOT)/tools/check_size.py --elf $(BUILD)/$(TARGET).elf --bin $(BUILD)/$(TARGET).bin \
	    --nm $(NM) --size $(SIZE)
	@echo "flash: bitstream .fs @ 0x000000, firmware .bin @ 0x600000, then power-cycle"
	@echo "image: $(BUILD)/$(TARGET).bin"

clean:
	@test -n "$(BUILD)" -a "$(BUILD)" != "/" -a -n "$(HOSTDIR)" -a "$(HOSTDIR)" != "/"
	rm -rf -- $(BUILD) $(HOSTDIR) $(BUILD)_v1 $(BUILD)_v1dump $(BUILD)_v2 $(BUILD)_v2knobs $(BUILD)_uart100 $(BUILD)_uart16x27

# Build the optional configurations once (into sibling directories of $(BUILD)) so that the
# #ifdef'd code and the UART override knobs cannot rot unnoticed.
fw-variants:
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_v1 EITS_V1_CAMERA=1
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_v1dump EITS_V1_CAMERA=1 EITS_CAM_DUMP=1
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_v2 EITS_V2_VID=1
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_v2knobs EITS_V2_VID=1 EITS_VID_SHELL_TIMEOUT_MS=500 EITS_VID_LOOP_FRAMES=4
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_uart100 EITS_UART_UCLK_HZ=100000000
	$(MAKE) fw WERROR=-Werror BUILD=$(BUILD)_uart16x27 EITS_UART_FORCE_OSC=16 EITS_UART_FORCE_DIV=27

# The three images, each in its own build directory, then copied to $(IMAGES)/eits_smoke_*.bin. The V0 and V1
# images do not contain a byte of the V2 code (everything is behind -DEITS_V2_VID=1). The sha256 of all three must
# equal the git-tracked list (an image missing from the list is only reported), otherwise this target fails.
fw-images:
	$(MAKE) fw WERROR=-Werror BUILD=$(IMAGES)/build_v0
	$(MAKE) fw WERROR=-Werror BUILD=$(IMAGES)/build_v1_camera EITS_V1_CAMERA=1
	$(MAKE) fw WERROR=-Werror BUILD=$(IMAGES)/build_v2 EITS_V2_VID=1
	cp $(IMAGES)/build_v0/$(TARGET).bin $(IMAGES)/eits_smoke_v0.bin
	cp $(IMAGES)/build_v1_camera/$(TARGET).bin $(IMAGES)/eits_smoke_v1_camera.bin
	cp $(IMAGES)/build_v2/$(TARGET).bin $(IMAGES)/eits_smoke_v2.bin
	@cd $(IMAGES) && for f in eits_smoke_v0.bin eits_smoke_v1_camera.bin eits_smoke_v2.bin; do \
	    got=$$(shasum -a 256 $$f | awk '{print $$1}'); size=$$(wc -c < $$f | tr -d ' '); \
	    want=$$(awk -v f=$$f '$$2 == f { print $$1 }' $(SUMS)); \
	    if test -z "$$want"; then echo "IMAGE: $$f $$size B sha256=$$got (not in the tracked list)"; \
	    elif test "$$want" = "$$got"; then echo "IMAGE: $$f $$size B sha256=$$got = tracked SHA256SUMS.txt"; \
	    else echo "IMAGE: FAIL $$f $$size B sha256=$$got but the tracked list says $$want"; exit 1; fi; \
	done

# ------------------------------------------------------------------ host ----
HOSTCC    ?= cc
HOSTFLAGS := -std=c11 -O1 -g -Wall -Wextra -Wshadow -Wconversion -DHOST_TEST \
             -I$(ROOT)/src -I$(ROOT)/bsp
SAN       := -fsanitize=undefined,address -fno-sanitize-recover=undefined

GOLDEN_SRC := $(ROOT)/src/eits_golden.c
MOCK_SRCS  := $(ROOT)/tests/mock_hw.c $(ROOT)/src/main.c $(ROOT)/src/uart.c $(ROOT)/src/console.c \
              $(ROOT)/src/eits_engine.c $(ROOT)/src/eits_golden.c $(ROOT)/src/eits_jobs.c \
              $(ROOT)/src/eits_cam.c $(ROOT)/src/vid.c
MOCK_V2    := -DEITS_V1_CAMERA=1 -DEITS_V2_VID=1

host-test: host-regs host-golden host-mutation host-jobs host-console host-uart host-cam host-mock host-vid
	@echo "HOST-TEST: ALL PASS"

host-regs:
	@mkdir -p $(HOSTDIR)
	$(PY) $(ROOT)/tools/check_regs.py --header $(ROOT)/src/eits_regs.h --md $(CSR_MD) --cam-md $(CAM_MD) \
	    --workdir $(HOSTDIR) --cc $(HOSTCC) --inc $(ROOT)/src --inc $(ROOT)/bsp

host-golden:
	@mkdir -p $(HOSTDIR)
	$(PY) $(ROOT)/tools/gen_vectors.py --out $(HOSTDIR)/vectors.txt --oracle $(ORACLE)
	$(HOSTCC) $(HOSTFLAGS) $(SAN) $(ROOT)/tests/host_golden_check.c $(GOLDEN_SRC) -o $(HOSTDIR)/host_golden_check
	$(HOSTDIR)/host_golden_check $(HOSTDIR)/vectors.txt

host-mutation: host-golden
	@mkdir -p $(HOSTDIR)
	$(PY) $(ROOT)/tools/mutation_check.py --root $(ROOT) --workdir $(HOSTDIR) --cc $(HOSTCC) \
	    --vectors $(HOSTDIR)/vectors.txt

host-jobs:
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) $(SAN) $(ROOT)/tests/host_jobs_dump.c $(ROOT)/src/eits_jobs.c $(GOLDEN_SRC) \
	    -o $(HOSTDIR)/host_jobs_dump
	$(HOSTDIR)/host_jobs_dump > $(HOSTDIR)/jobs_dump.txt
	$(PY) $(ROOT)/tools/check_jobs.py --dump $(HOSTDIR)/jobs_dump.txt --oracle $(ORACLE)

host-console:
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) $(SAN) $(ROOT)/tests/host_console_check.c $(ROOT)/src/console.c \
	    -o $(HOSTDIR)/host_console_check
	$(HOSTDIR)/host_console_check

host-uart:
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) $(SAN) $(ROOT)/tests/host_uart_check.c $(ROOT)/src/uart.c \
	    -o $(HOSTDIR)/host_uart_check
	$(HOSTDIR)/host_uart_check

host-cam:
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) -DEITS_V1_CAMERA=1 $(SAN) $(ROOT)/tests/host_cam_check.c $(ROOT)/src/eits_cam.c \
	    -o $(HOSTDIR)/host_cam_check
	$(PY) $(ROOT)/tools/check_cam.py --exe $(HOSTDIR)/host_cam_check --oracle $(ORACLE)

# V0 firmware flow, V1 flow (-DEITS_V1_CAMERA=1) and V1 with the PGM dump (+ -DEITS_CAM_DUMP=1), each against the model
host-mock: host-jobs
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) $(SAN) $(MOCK_SRCS) -o $(HOSTDIR)/mock_run
	$(HOSTCC) $(HOSTFLAGS) -DEITS_V1_CAMERA=1 $(SAN) $(MOCK_SRCS) -o $(HOSTDIR)/mock_run_v1
	$(HOSTCC) $(HOSTFLAGS) -DEITS_V1_CAMERA=1 -DEITS_CAM_DUMP=1 $(SAN) $(MOCK_SRCS) -o $(HOSTDIR)/mock_run_v1d
	$(PY) $(ROOT)/tools/run_mock_tests.py --exe $(HOSTDIR)/mock_run --exe-v1 $(HOSTDIR)/mock_run_v1 \
	    --exe-v1-dump $(HOSTDIR)/mock_run_v1d --jobs-dump $(HOSTDIR)/jobs_dump.txt --oracle $(ORACLE)

# V2 firmware (VID block) against the VID slot model of tests/mock_hw.c: the pure helpers of src/vid.c, the register
# map of src/eits_regs.h against VID_CSR_V2.md, and the whole firmware flow in many scenarios (V2B and V2A images,
# late or dead DDR3 shell, corrupted loopback, sticky errors, camera down, bitstreams without the VID block, the
# 'v' demo key, re-run). The 53 V0 / V1 cases of host-mock are untouched.
host-vid:
	@mkdir -p $(HOSTDIR)
	$(HOSTCC) $(HOSTFLAGS) $(MOCK_V2) $(SAN) $(MOCK_SRCS) -o $(HOSTDIR)/mock_run_v2
	$(HOSTCC) $(HOSTFLAGS) $(MOCK_V2) $(SAN) $(ROOT)/tests/host_vid_check.c $(ROOT)/src/vid.c -o $(HOSTDIR)/host_vid_check
	$(HOSTDIR)/host_vid_check --exe $(HOSTDIR)/mock_run_v2 --md $(VID_MD)
