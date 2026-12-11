CC ?= cc
BUILD_DIR ?= /private/tmp/eits-phase1-host-$(USER)
CFLAGS ?= -std=c11 -Wall -Wextra -Wpedantic -Werror -O1 -g
HOST_FLAGS ?=

.PHONY: host-test
host-test: $(BUILD_DIR)/platform_hal_test
	$(BUILD_DIR)/platform_hal_test

$(BUILD_DIR)/platform_hal_test: platform_hal.c platform_mock.c platform_hal_test.c platform_hal.h platform_mock.h
	mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(HOST_FLAGS) platform_hal.c platform_mock.c platform_hal_test.c -o $@
