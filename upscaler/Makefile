.DEFAULT_GOAL := help

GOWIN_SH ?= gw_sh
PYTHON ?= python3
QUAKE_READ_STREAM_BUILD_DIR ?= build/quake-read-stream
MEMORY_READ_PROBE_BUILD_DIR ?= build/memory-read-probe
MEMORY_READ_STREAM_BUILD_DIR ?= build/memory-read-stream
PCIE_DDR_PAIR_BUILD_DIR ?= build/pcie-ddr-pair

quake-read-stream_DIR = $(QUAKE_READ_STREAM_BUILD_DIR)
memory-read-probe_DIR = $(MEMORY_READ_PROBE_BUILD_DIR)
memory-read-stream_DIR = $(MEMORY_READ_STREAM_BUILD_DIR)
pcie-ddr-pair_DIR = $(PCIE_DDR_PAIR_BUILD_DIR)
VARIANTS := quake-read-stream memory-read-probe memory-read-stream pcie-ddr-pair
PREPARE_TARGETS := $(addsuffix -prepare,$(VARIANTS))
BUILD_TARGETS := $(addsuffix -build,$(VARIANTS))
VARIANT_TEST_TARGETS := $(addsuffix -test,$(filter-out quake-read-stream,$(VARIANTS)))

.PHONY: help $(PREPARE_TARGETS) $(BUILD_TARGETS) $(VARIANT_TEST_TARGETS) \
    quake-read-stream-test quake-read-stream-control-test tang-source-test \
    memory-read-probe memory-read-stream-probe memory-read-probe-client-test \
    pcie-ddr-pair-decoder-test taau-reference
help:
	@printf '%s\n' \
	    'make quake-read-stream-{prepare,build,test}   Tang v6 read-stream firmware' \
	    'make memory-read-probe-{prepare,build,test}   Independent READ_RANGE firmware' \
	    'make memory-read-stream-{prepare,build,test}  Independent READ_STREAM firmware' \
	    'make pcie-ddr-pair-{prepare,build,test}       Independent PCIe and DDR pair BIST' \
	    'make quake-read-stream-control-test          v6 mailbox admission and retirement' \
	    'make tang-source-test                        Check portable project generation' \
	    'make memory-read-probe memory-read-stream-probe  Compile the host probe clients' \
	    'make taau-reference                          Build the CPU reference application'

$(PREPARE_TARGETS): %-prepare:
	$(PYTHON) -B scripts/prepare_fpga_sources.py --variant "$*" --output "$($*_DIR)"

$(BUILD_TARGETS): %-build: %-prepare
	@set -eu; \
	tool=$$(command -v -- "$(GOWIN_SH)") || { printf '%s\n' 'Set GOWIN_SH to the Gowin gw_sh executable.' >&2; exit 1; }; \
	tool=$$(realpath -- "$$tool"); \
	cd -- "$($*_DIR)"; \
	bash "$(abspath ../scripts/limit_build_resources.sh)" "$$tool" build.tcl

$(VARIANT_TEST_TARGETS): %-test:
	$(PYTHON) -B sim/quake_read_stream/run_variants.py --variant "$*"

quake-read-stream-control-test:
	$(PYTHON) -B sim/quake_read_stream/run_variants.py --variant quake-read-stream

quake-read-stream-test: quake-read-stream-control-test
	$(PYTHON) -B sim/quake_read_stream/run_tests.py

tang-source-test:
	$(PYTHON) -B -m unittest discover -s scripts -p test_prepare_fpga_sources.py

memory-read-probe: build/taau_memory_read_probe
memory-read-stream-probe: build/taau_memory_read_stream_probe
memory-read-probe-test: memory-read-probe-client-test
memory-read-probe-client-test:
	$(PYTHON) -B tools/test_memory_read_probe.py

pcie-ddr-pair-test: pcie-ddr-pair-decoder-test
pcie-ddr-pair-decoder-test:
	$(PYTHON) -B -m unittest discover -s scripts -p test_decode_pcie_ddr_pair.py

MEMORY_PROBE_BASE_FLAGS := -DTAAU_NATIVE_DMABUF=1 -DTAAU_NATIVE_MEMORY_PROBE=1
MEMORY_PROBE_CLIENT := taau_live taau_native_dma taau_native_live

define memory_probe_client
$(1)_objects := $$(addprefix build/$(1)-obj/,$$(addsuffix .o,$$(MEMORY_PROBE_CLIENT)))
build/$(1)-obj/%.o: client/%.c
	mkdir -p "$$(@D)"
	$$(CC) $$(CPPFLAGS) $$(CFLAGS) $$(MEMORY_PROBE_BASE_FLAGS) $(2) -std=c11 -O2 -Wall -Wextra -MMD -MP -c "$$<" -o "$$@"
build/$(1): tools/taau_memory_read_probe.cpp client/taau_native_memory_probe.h $$($(1)_objects)
	$$(CXX) $$(CPPFLAGS) $$(CXXFLAGS) $$(MEMORY_PROBE_BASE_FLAGS) $(2) -std=c++17 -O2 -Wall -Wextra "$$<" $$($(1)_objects) -o "$$@"
-include $$($(1)_objects:.o=.d)
endef

$(eval $(call memory_probe_client,taau_memory_read_probe,-DTAAU_NATIVE_READ_RANGE=1))
$(eval $(call memory_probe_client,taau_memory_read_stream_probe,-DTAAU_NATIVE_READ_STREAM=1))

taau-reference:
	$(MAKE) -C reference
