SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help
help:
	@printf '%s\n' \
	    'make bitstream-fury         Build KU5P firmware in Vivado' \
	    'make mcs-fury               Generate the KU5P flash image' \
	    'make -C upscaler            List Tang firmware commands' \
	    'make groadgpu-drivers       Build both kernel modules' \
	    'make groadgpu-output        Build the installable package' \
	    'make quake-fpga              Build TyrQuake for KU5P' \
	    'make quake-fpga-upscaler     Build TyrQuake with the Tang v6 upscaler' \
	    'make -f deploy/Makefile     List benchmark and diagnostic commands'


VIVADO ?= $(or $(shell command -v vivado),vivado)
PROJECT_DIR ?= build/vivado/ku5p_xdma_ddr4_linux
PROJECT_NAME ?= ku5p_xdma_ddr4_linux
BIT_FILE ?= $(PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/design_1_wrapper.bit
ROUTED_DCP ?= $(PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/design_1_wrapper_routed.dcp
MCS_FILE ?= $(PROJECT_DIR)/mcs/design_1_wrapper.mcs
# Resolve explicit JOBS overrides before applying the default for other targets.
FURY_JOBS := $(or $(JOBS),3)
JOBS ?= 1
FORCE_OOC ?= 0
FAST_FULL_MODE ?= normal
FAST_UPDATE_REF ?= 0
ALLOW_TIMING_FAIL ?= 0
FURY_GPU_PERIOD_NS ?= 2.500
FURY_TMU_PERIOD_NS ?= 2.083
FURY_TIMING_STRICT ?= 1
FURY_GPU_CLOCK_MHZ ?= 400.000
FURY_TMU_CLOCK_MHZ ?= 480.000
DEBUG_PROJECT_DIR ?= build/vivado/ku5p_xdma_ddr4_linux_debug
DEBUG_BIT_FILE := $(DEBUG_PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/design_1_wrapper.bit
DEBUG_MCS_FILE := $(DEBUG_PROJECT_DIR)/mcs/design_1_wrapper.mcs
FURY_PROJECT_DIR ?= build/vivado/ku5p_xdma_ddr4_linux_fury_verilog
FURY_BIT_FILE ?= $(FURY_PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/design_1_wrapper.bit
FURY_MCS_FILE ?= $(FURY_PROJECT_DIR)/mcs/design_1_wrapper.mcs
FURY_PLACED_DCP ?= $(FURY_PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/design_1_wrapper_placed.dcp
FURY_PREFLIGHT_REPORT_DIR ?= $(FURY_PROJECT_DIR)/$(PROJECT_NAME).runs/impl_1/fury_preflight
# Congestion thresholds are advisory; the setup gate always requires WNS >= 0.
FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL ?= 4
FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL ?= 5
TYRQUAKE_DIR ?= tyrquake
QUAKE_BASEDIR ?= $(abspath assets/quake)
TYRQUAKE_BUILD_DIR ?= build/groad
TYRQUAKE_BIN_DIR ?= bin/groad
TYRQUAKE_BIN ?= $(TYRQUAKE_DIR)/$(TYRQUAKE_BIN_DIR)/tyr-glquake
TYRQUAKE_SOFTWARE_BUILD_DIR ?= build/groad-software
TYRQUAKE_SOFTWARE_BIN_DIR ?= bin/groad-software
TYRQUAKE_SOFTWARE_BIN ?= $(TYRQUAKE_DIR)/$(TYRQUAKE_SOFTWARE_BIN_DIR)/tyr-glquake
TYRQUAKE_OPENGL_BUILD_DIR ?= build/opengl
TYRQUAKE_OPENGL_BIN_DIR ?= bin/opengl
TYRQUAKE_OPENGL_BIN ?= $(TYRQUAKE_DIR)/$(TYRQUAKE_OPENGL_BIN_DIR)/tyr-glquake
TYRQUAKE_CPU_BUILD_DIR ?= build/classic
TYRQUAKE_CPU_BIN_DIR ?= bin/classic
TYRQUAKE_CPU_BIN ?= $(TYRQUAKE_DIR)/$(TYRQUAKE_CPU_BIN_DIR)/tyr-quake
RTL_SOURCES := $(shell find rtl -type f \( -name '*.v' -o -name '*.sv' -o -name '*.vh' \) 2>/dev/null)
XDC_SOURCES := $(shell find constraints -type f -name '*.xdc' 2>/dev/null)
DESIGN_INPUTS := $(RTL_SOURCES) $(XDC_SOURCES) scripts/create_project.tcl scripts/build_bitstream.sh scripts/finalize_routed_bitstream.tcl scripts/validate_control_cdc.tcl scripts/validate_tmu_cdc.tcl scripts/check_cdc_checkpoint.tcl scripts/fury_preflight_core.tcl scripts/validate_fury_preflight.tcl scripts/check_fury_preflight.tcl
DESIGN_INPUTS += scripts/check_xci_value.py scripts/limit_build_resources.sh scripts/build_wallcap.py scripts/vivado_resource_limits.tcl
DESIGN_INPUTS += scripts/gpu_reset_config.tcl
DESIGN_INPUTS += scripts/ooc_source_cache.tcl
DESIGN_INPUTS += scripts/bd_module_reference.tcl

.PHONY: project project-fury check raster-synth-check timing-fury place-fury fury-preflight test-texture-caches test-dsp-pipeline test-fragment-pipeline test-varying-setup test-geometry-frontend test-cube-geometry test-axi-aw-hold test-host-write-router test-vram-present test-control-cdc test-primitives test-matrices test-textures test-fragment-state test-trace test-geometry-trace test-drm-submission bitstream bitstream-fury bitstream-from-routed bitstream-incremental bitstream-fast bitstream-fast-incremental check-bitstream-fresh check-bitstream-fury-fresh mcs mcs-fury flash flash-fury flash-dry-run host quake-fpga quake-software quake-opengl clean
.PHONY: quake-cpu

project:
	$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/create_project.tcl \
		-tclargs $(PROJECT_DIR)

project-fury:
	$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/create_project.tcl \
		-tclargs $(FURY_PROJECT_DIR) $(FURY_GPU_CLOCK_MHZ) $(FURY_TMU_CLOCK_MHZ) fury 0

# Use the running kernel by default. Provide an explicit release and
# build tree when packaging modules for a different machine.
GROAD_KERNEL_RELEASE ?= $(shell uname -r)
GROAD_KERNEL_BUILD_DIR ?= /lib/modules/$(GROAD_KERNEL_RELEASE)/build
GROAD_KERNEL_CC ?= $(CC)
GROAD_OUTPUT_DIR ?= $(CURDIR)/output
GROAD_DEPLOY_BUILD_DIR ?= $(CURDIR)/build/release-deploy/$(GROAD_KERNEL_RELEASE)

.PHONY: groadgpu-drivers groadgpu-output groadgpu-setup groadgpu-deploy groadgpu-deploy-build
build_release_modules = CC="$(GROAD_KERNEL_CC)" JOBS="$(JOBS)" bash scripts/build_release_modules.sh \
	"$(GROAD_KERNEL_RELEASE)" "$(GROAD_KERNEL_BUILD_DIR)" "$(1)"

groadgpu-drivers:
	@$(call build_release_modules,$(GROAD_OUTPUT_DIR))

# Build everything in a fresh payload. Only the packager writes to the final output.
groadgpu-output:
	@set -euo pipefail; \
	stage=$$(mktemp -d); trap 'rm -rf -- "$$stage"' EXIT; \
	$(call build_release_modules,$$stage); \
	JOBS="$(JOBS)" bash scripts/run_release_userspace.sh "$$stage/mygpu"; \
	bash deploy/package_output.sh --release "$(GROAD_KERNEL_RELEASE)" "$$stage/mygpu" "$(GROAD_OUTPUT_DIR)"

# Reuse compiler dependency files and objects across deploys from this checkout.
# Serialize updates to the private build tree until the package is published.
groadgpu-deploy-build: export GROAD_DEPLOY_BUILD_DIR := $(GROAD_DEPLOY_BUILD_DIR)
groadgpu-deploy-build:
	@set -euo pipefail; \
	cache=$$(realpath -m -- "$$GROAD_DEPLOY_BUILD_DIR"); \
	mkdir -p -- "$$cache"; exec 9<"$$cache"; flock -x 9; \
	mkdir -p -- "$$cache/payload/mygpu"; \
	GROAD_KMD_WORK_DIR="$$cache/kmd" $(call build_release_modules,$$cache/payload); \
	JOBS="$(JOBS)" bash scripts/run_release_userspace.sh "$$cache/payload/mygpu" "$$cache/userspace"; \
	bash deploy/package_output.sh --release \
	    "$(GROAD_KERNEL_RELEASE)" "$$cache/payload/mygpu" "$(GROAD_OUTPUT_DIR)"

groadgpu-setup: export GROAD_KERNEL_RELEASE := $(GROAD_KERNEL_RELEASE)
groadgpu-setup:
	@python3 -B scripts/groadgpu_setup.py $(if $(filter 1,$(CHECK)),--check)

# Check the destination before the potentially expensive build. Start the
# transfer only once the complete release has been published successfully.
.PHONY: groadgpu-reinstall-drivers groadgpu-flash-tang groadgpu-flash-ku5p groadgpu-flash-both
groadgpu-deploy groadgpu-reinstall-drivers: export GROAD_KERNEL_RELEASE := $(GROAD_KERNEL_RELEASE)
groadgpu-deploy groadgpu-reinstall-drivers: export GROAD_OUTPUT_DIR := $(GROAD_OUTPUT_DIR)
groadgpu-deploy groadgpu-reinstall-drivers:
	@python3 -B scripts/groadgpu_deploy.py --check-config
	@$(MAKE) --no-print-directory groadgpu-deploy-build
	@python3 -B scripts/groadgpu_deploy.py --output "$$GROAD_OUTPUT_DIR" --kernel "$$GROAD_KERNEL_RELEASE" $(if $(filter groadgpu-reinstall-drivers,$@),--force-reinstall)

groadgpu-flash-tang groadgpu-flash-ku5p groadgpu-flash-both: export GROAD_OUTPUT_DIR := $(GROAD_OUTPUT_DIR)
groadgpu-flash-tang groadgpu-flash-ku5p groadgpu-flash-both: export CHECK ?= 0
groadgpu-flash-tang groadgpu-flash-ku5p groadgpu-flash-both:
	@python3 -B scripts/groadgpu_flash.py $(patsubst groadgpu-flash-%,%,$@) --check "$$CHECK"

check:
	bash scripts/limit_build_resources.sh $(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/check_project.tcl \
		-tclargs $(PROJECT_DIR)

raster-synth-check:
	$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/check_raster_synthesis.tcl \
		-tclargs $(PROJECT_DIR)/raster-synth-check

timing-fury:
	$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/check_raster_synthesis.tcl \
		-tclargs $(PROJECT_DIR)/raster-synth-fury \
		$(FURY_GPU_PERIOD_NS) $(FURY_TMU_PERIOD_NS) $(FURY_TIMING_STRICT) fury

place-fury:
	@echo "Fury placement diagnostic: synthesize and place at 400/480 MHz without routing."
	CORRUPTION_DIAGNOSTICS=0 RASTER_ARCHITECTURE=fury GPU_CLOCK_MHZ=$(FURY_GPU_CLOCK_MHZ) TMU_CLOCK_MHZ=$(FURY_TMU_CLOCK_MHZ) \
		FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL) \
		FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL) \
		VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) \
		./scripts/build_bitstream.sh --place-only $(FURY_PROJECT_DIR)

fury-preflight:
	@test -f "$(FURY_PLACED_DCP)" || { echo "Placed Fury checkpoint not found: $(FURY_PLACED_DCP)" >&2; exit 1; }
	FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL) \
		FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL) \
		$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/check_fury_preflight.tcl \
		-tclargs "$(FURY_PLACED_DCP)" "$(FURY_PREFLIGHT_REPORT_DIR)"

.PHONY: test-fury-preflight
test-fury-preflight:
	tclsh scripts/test_fury_preflight.tcl

.PHONY: test-timing-recovery
test-timing-recovery:
	tclsh scripts/test_timing_recovery.tcl

.PHONY: test-verilog-build-guards
test-verilog-build-guards:
	python3 scripts/test_verilog_build_guards.py

.PHONY: test-ooc-source-cache
test-ooc-source-cache:
	tclsh scripts/test_ooc_source_cache.tcl
	tclsh scripts/test_build_ooc_integration.tcl

.PHONY: test-module-reference-refresh
test-module-reference-refresh:
	VIVADO=$(VIVADO) bash scripts/test_module_reference_refresh.sh

test-texture-caches:
	VIVADO=$(VIVADO) ./scripts/test_texture_caches.sh
	VIVADO=$(VIVADO) bash ./scripts/test_fury_texture_overlap.sh

.PHONY: test-texture-binding
test-texture-binding:
	VIVADO=$(VIVADO) bash scripts/test_texture_binding.sh

.PHONY: test-quake-pair
test-quake-pair:
	VIVADO=$(VIVADO) bash scripts/test_quake_pair.sh

.PHONY: test-quake-backend
.PHONY: test-pixel-write-probe test-passive-quake-probe
.PHONY: test-pixel-inputs
test-pixel-inputs:
	VIVADO=$(VIVADO) bash scripts/test_pixel_inputs.sh

test-pixel-write-probe:
	VIVADO=$(VIVADO) bash scripts/test_pixel_write_probe.sh

test-passive-quake-probe:
	VIVADO=$(VIVADO) QUAKE_PAIR_BACKEND=1 QUAKE_BACKEND_TRIANGLES=391 \
		QUAKE_BACKEND_ROWS=16 QUAKE_BACKEND_INTERLEAVE=1 \
		QUAKE_BACKEND_PROBE_COMPARE=1 bash scripts/test_quake_pair.sh

test-quake-backend: test-backend-page-advance
	VIVADO=$(VIVADO) QUAKE_PAIR_BACKEND=1 bash scripts/test_quake_pair.sh

.PHONY: test-backend-page-advance
test-backend-page-advance:
	VIVADO=$(VIVADO) bash scripts/test_backend_page_advance.sh

test-dsp-pipeline:
	VIVADO=$(VIVADO) ./scripts/test_dsp_pipeline.sh
	VIVADO=$(VIVADO) bash ./scripts/test_quad_pipeline.sh

.PHONY: test-quad-pipeline
test-quad-pipeline:
	VIVADO=$(VIVADO) bash ./scripts/test_quad_pipeline.sh

test-fragment-pipeline:
	VIVADO=$(VIVADO) ./scripts/test_fragment_pipeline.sh

test-varying-setup:
	VIVADO=$(VIVADO) ./scripts/test_varying_setup.sh

.PHONY: test-color-precision
test-color-precision:
	VIVADO=$(VIVADO) ./scripts/test_color_precision.sh

.PHONY: test-varying-precision
test-varying-precision:
	VIVADO=$(VIVADO) ./scripts/test_varying_precision.sh

.PHONY: test-matrix-accumulation
test-matrix-accumulation:
	VIVADO=$(VIVADO) ./scripts/test_matrix_accumulation.sh

test-geometry-frontend: test-matrix-accumulation
	VIVADO=$(VIVADO) ./scripts/test_geometry_frontend.sh

.PHONY: test-quake-uv test-tile-writeback test-tile-coverage test-tile-binning
.PHONY: test-fragment-probe
.PHONY: test-trace-prefix
test-trace-prefix:
	$(MAKE) -C host/linux groad_geometry_compare groad_frame_compare
	python3 scripts/test_trace_prefix.py

test-fragment-probe:
	bash scripts/test_control_read_engine.sh
	bash scripts/test_core_fragment_probe.sh
	$(MAKE) -C host/linux test-raster-caps groad_geometry_compare groad_frame_compare
	python3 scripts/test_trace_compare.py

test-tile-writeback:
	VIVADO=$(VIVADO) ./scripts/test_tile_writeback.sh

test-tile-coverage:
	VIVADO=$(VIVADO) ./scripts/test_tile_coverage.sh

test-tile-binning:
	VIVADO=$(VIVADO) ./scripts/test_tile_binning.sh

test-quake-uv:
	VIVADO=$(VIVADO) ./scripts/test_quake_uv.sh

test-cube-geometry:
	VIVADO=$(VIVADO) ./scripts/test_cube_geometry.sh

test-axi-aw-hold:
	VIVADO=$(VIVADO) ./scripts/test_axi_aw_hold.sh

test-host-write-router:
	VIVADO=$(VIVADO) ./scripts/test_axi_write_target_router.sh

test-vram-present:
	VIVADO=$(VIVADO) ./scripts/test_vram_present_blit.sh

test-control-cdc:
	VIVADO=$(VIVADO) ./scripts/test_control_cdc.sh

.PHONY: test-gpu-recovery
test-gpu-recovery:
	VIVADO=$(VIVADO) bash ./scripts/test_gpu_recovery.sh

.PHONY: test-reset-polarity
test-reset-polarity:
	VIVADO=$(VIVADO) bash ./scripts/test_reset_polarity.sh

.PHONY: test-recovery-bridge-bd
test-recovery-bridge-bd:
	VIVADO=$(VIVADO) bash ./scripts/test_recovery_bridge_bd.sh

.PHONY: test-groad-recovery
test-groad-recovery:
	bash ./scripts/test_groad_recovery.sh

.PHONY: test-xdma-dma-safety
test-xdma-dma-safety:
	python3 ./scripts/test_xdma_dma_safety.py
	python3 ./scripts/test_xdma_detach.py

.PHONY: test-gpu-pm
test-gpu-pm:
	python3 -B ./scripts/test_groad_pm.py
	python3 -B ./scripts/test_xdma_pm.py

test-primitives:
	$(MAKE) -C host/linux test-primitives

test-matrices:
	$(MAKE) -C host/linux test-matrices

test-textures:
	$(MAKE) -C host/linux test-textures

test-fragment-state:
	$(MAKE) -C host/linux test-fragment-state

test-trace:
	$(MAKE) -C host/linux test-trace

test-geometry-trace:
	VIVADO=$(VIVADO) ./scripts/test_geometry_trace_writer.sh
	VIVADO=$(VIVADO) ./scripts/test_direct_geometry_stream.sh
	$(MAKE) -C host/linux test-geometry-trace
	python3 scripts/test_trace_compare.py

test-drm-submission:
	$(MAKE) -C host/linux test-drm-submission

.PHONY: test-renderer-metadata
test-renderer-metadata:
	VIVADO=$(VIVADO) bash scripts/test_renderer_control.sh
	VIVADO=$(VIVADO) bash scripts/test_tile_metadata_banks.sh
	VIVADO=$(VIVADO) bash scripts/test_renderer_metadata.sh
	VIVADO=$(VIVADO) bash scripts/test_direct_geometry_stream.sh
	VIVADO=$(VIVADO) bash scripts/test_native_resolution.sh

.PHONY: test-native-resolution
test-native-resolution:
	$(MAKE) -C host/linux test-raster-caps test-drm-submission
	python3 -B scripts/test_native_render_commands.py
	python3 -B scripts/test_wayland_window_size.py
	python3 -B scripts/test_trace_compare.py
	VIVADO=$(VIVADO) bash scripts/test_native_resolution.sh
	VIVADO=$(VIVADO) bash scripts/test_vram_present_blit.sh

bitstream:
	VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) ./scripts/build_bitstream.sh $(PROJECT_DIR)

bitstream-fury:
	@echo "Fury profile: strict single-cycle GPU/TMU timing at 400/480 MHz."
	CORRUPTION_DIAGNOSTICS=0 RASTER_ARCHITECTURE=fury GPU_CLOCK_MHZ=$(FURY_GPU_CLOCK_MHZ) TMU_CLOCK_MHZ=$(FURY_TMU_CLOCK_MHZ) \
		FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL) \
		FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL) \
		GROAD_BUILD_CPU_PERCENT=80 VIVADO=$(VIVADO) JOBS=$(FURY_JOBS) FORCE_OOC=$(FORCE_OOC) \
		FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) \
		./scripts/build_bitstream.sh $(FURY_PROJECT_DIR)

$(FURY_BIT_FILE):
	CORRUPTION_DIAGNOSTICS=0 RASTER_ARCHITECTURE=fury GPU_CLOCK_MHZ=$(FURY_GPU_CLOCK_MHZ) TMU_CLOCK_MHZ=$(FURY_TMU_CLOCK_MHZ) \
		FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_GLOBAL_CONGESTION_LEVEL) \
		FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL=$(FURY_PREFLIGHT_MAX_SHORT_CONGESTION_LEVEL) \
		GROAD_BUILD_CPU_PERCENT=80 VIVADO=$(VIVADO) JOBS=$(FURY_JOBS) FORCE_OOC=$(FORCE_OOC) \
		FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) \
		./scripts/build_bitstream.sh $(FURY_PROJECT_DIR)

.PHONY: bitstream-debug check-bitstream-debug-fresh mcs-debug
bitstream-debug:
	@echo "Debug: GPU 100 MHz / TMU 120 MHz, Fury architecture with corruption probes."
	CORRUPTION_DIAGNOSTICS=1 RASTER_ARCHITECTURE=fury GPU_CLOCK_MHZ=100.000 TMU_CLOCK_MHZ=120.000 \
		VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) \
		./scripts/build_bitstream.sh $(DEBUG_PROJECT_DIR)

$(DEBUG_BIT_FILE):
	$(MAKE) bitstream-debug

check-bitstream-debug-fresh:
	@test -f "$(DEBUG_BIT_FILE)" || { echo "Missing debug bitstream: $(DEBUG_BIT_FILE); run make bitstream-debug explicitly" >&2; exit 1; }
	@test "$$(cat $(DEBUG_PROJECT_DIR)/.ku5p_clock_profile)" = \
		"gpu_mhz=100.000;tmu_mhz=120.000;architecture=fury;corruption_debug=1" || \
		{ echo "Wrong debug profile; run make bitstream-debug" >&2; exit 1; }
	@for f in $(DESIGN_INPUTS) scripts/project_topology.version; do \
		if [[ -f "$$f" && "$$f" -nt "$(DEBUG_BIT_FILE)" ]]; then \
			echo "Debug bitstream is older than $$f; run make bitstream-debug" >&2; exit 1; \
		fi; \
	done

mcs-debug: check-bitstream-debug-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=0 ./scripts/build_mcs.sh $(DEBUG_PROJECT_DIR)

$(DEBUG_MCS_FILE): check-bitstream-debug-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=0 ./scripts/build_mcs.sh $(DEBUG_PROJECT_DIR)

bitstream-from-routed:
	@test -f "$(ROUTED_DCP)" || { echo "Routed checkpoint not found: $(ROUTED_DCP)" >&2; exit 1; }
	$(VIVADO) -mode batch -nojournal -nolog -notrace \
		-source scripts/finalize_routed_bitstream.tcl \
		-tclargs "$(ROUTED_DCP)" "$(BIT_FILE)"

bitstream-incremental:
	VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) ./scripts/build_bitstream.sh --incremental $(PROJECT_DIR)

bitstream-fast:
	VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) ./scripts/build_bitstream.sh --fast $(PROJECT_DIR)

bitstream-fast-incremental:
	VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) ./scripts/build_bitstream.sh --fast --incremental $(PROJECT_DIR)

$(BIT_FILE):
	VIVADO=$(VIVADO) JOBS=$(JOBS) FORCE_OOC=$(FORCE_OOC) FAST_FULL_MODE=$(FAST_FULL_MODE) FAST_UPDATE_REF=$(FAST_UPDATE_REF) ./scripts/build_bitstream.sh $(PROJECT_DIR)

$(MCS_FILE): check-bitstream-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=$(ALLOW_TIMING_FAIL) ./scripts/build_mcs.sh $(PROJECT_DIR)

check-bitstream-fresh:
	@test -f "$(BIT_FILE)" || { echo "Missing bitstream: $(BIT_FILE); run make bitstream explicitly" >&2; exit 1; }
	@stale=0; \
	for f in $(DESIGN_INPUTS); do \
		if [[ -f "$$f" && "$$f" -nt "$(BIT_FILE)" ]]; then \
			echo "Bitstream is older than $$f" >&2; \
			stale=1; \
		fi; \
	done; \
	if [[ "$$stale" -ne 0 ]]; then \
		echo "Run: make bitstream" >&2; \
		echo "Then run: make mcs" >&2; \
		exit 1; \
	fi

check-bitstream-fury-fresh:
	@test -f "$(FURY_BIT_FILE)" || { echo "Missing Fury bitstream: $(FURY_BIT_FILE); run make bitstream-fury explicitly" >&2; exit 1; }
	@stale=0; \
	for f in $(DESIGN_INPUTS); do \
		if [[ -f "$$f" && "$$f" -nt "$(FURY_BIT_FILE)" ]]; then \
			echo "Fury bitstream is older than $$f" >&2; \
			stale=1; \
		fi; \
	done; \
	if [[ "$$stale" -ne 0 ]]; then \
		echo "Run: make bitstream-fury" >&2; \
		echo "Then run: make mcs-fury" >&2; \
		exit 1; \
	fi

mcs: check-bitstream-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=$(ALLOW_TIMING_FAIL) ./scripts/build_mcs.sh $(PROJECT_DIR)

mcs-fury: check-bitstream-fury-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=$(ALLOW_TIMING_FAIL) ./scripts/build_mcs.sh $(FURY_PROJECT_DIR)

$(FURY_MCS_FILE): check-bitstream-fury-fresh
	VIVADO=$(VIVADO) ALLOW_TIMING_FAIL=$(ALLOW_TIMING_FAIL) ./scripts/build_mcs.sh $(FURY_PROJECT_DIR)

flash: $(MCS_FILE)
	VIVADO=$(VIVADO) ./scripts/program_flash.sh $(PROJECT_DIR)

flash-fury: $(FURY_MCS_FILE)
	VIVADO=$(VIVADO) ./scripts/program_flash.sh $(FURY_PROJECT_DIR)

flash-dry-run: $(MCS_FILE)
	DRY_RUN=1 VIVADO=$(VIVADO) ./scripts/program_flash.sh $(PROJECT_DIR)

host:
	$(MAKE) -C host/linux

quake-fpga:
	$(MAKE) -C host/linux \
		build/libgroadgl1.so
	$(MAKE) -C $(TYRQUAKE_DIR) \
		BUILD_DIR=$(TYRQUAKE_BUILD_DIR) \
		BIN_DIR=$(TYRQUAKE_BIN_DIR) \
		VID_TARGET=groad IN_TARGET=groad \
		SND_TARGET=null CD_TARGET=null \
		USE_X86_ASM=N QBASEDIR="$(QUAKE_BASEDIR)" \
		$(TYRQUAKE_BIN_DIR)/tyr-glquake
	@echo "GROAD TyrQuake: $(TYRQUAKE_BIN)"

quake-software:
	$(MAKE) -C host/linux \
		build/libgroadgl1.so
	$(MAKE) -C $(TYRQUAKE_DIR) \
		BUILD_DIR=$(TYRQUAKE_SOFTWARE_BUILD_DIR) \
		BIN_DIR=$(TYRQUAKE_SOFTWARE_BIN_DIR) \
		VID_TARGET=groad IN_TARGET=groad GROAD_BACKEND=software \
		SND_TARGET=null CD_TARGET=null \
		USE_X86_ASM=N QBASEDIR="$(QUAKE_BASEDIR)" \
		$(TYRQUAKE_SOFTWARE_BIN_DIR)/tyr-glquake
	@echo "GROAD software TyrQuake: $(TYRQUAKE_SOFTWARE_BIN)"

.PHONY: quake-fpga-upscaler quake-fpga-upscaler-read-stream
quake-fpga-upscaler: quake-fpga-upscaler-read-stream

quake-fpga-upscaler-read-stream:
	$(MAKE) -C host/linux build/libgroadgl1.so taau-read-stream-client
	$(MAKE) -C $(TYRQUAKE_DIR) CC="$(CC) -std=gnu11" \
		BUILD_DIR=build/groad-tang-read-stream BIN_DIR=bin/groad-tang-read-stream \
		VID_TARGET=groad IN_TARGET=groad GROAD_BACKEND=fpga GROAD_TANG_LIVE=Y \
		GROAD_TANG_DMABUF=Y GROAD_TANG_READ_STREAM=Y \
		SND_TARGET=null CD_TARGET=null USE_X86_ASM=N QBASEDIR="$(QUAKE_BASEDIR)" \
		bin/groad-tang-read-stream/tyr-glquake
	@echo "Tang Quake requires v6 frame firmware with OPEN capability 11 and the STREAM_READ KMD."

quake-opengl:
	$(MAKE) -C $(TYRQUAKE_DIR) \
		BUILD_DIR=$(TYRQUAKE_OPENGL_BUILD_DIR) \
		BIN_DIR=$(TYRQUAKE_OPENGL_BIN_DIR) \
		USE_SDL=Y VID_TARGET=sdl IN_TARGET=sdl \
		SND_TARGET=sdl CD_TARGET=null \
		USE_X86_ASM=N QBASEDIR="$(QUAKE_BASEDIR)" \
		$(TYRQUAKE_OPENGL_BIN_DIR)/tyr-glquake
	@echo "Native OpenGL TyrQuake: $(TYRQUAKE_OPENGL_BIN)"

# TyrQuake uses pre-C23 true/false enumerators; keep its default optimization flags.
quake-cpu:
	CFLAGS="$(CFLAGS) -std=gnu11" $(MAKE) -C $(TYRQUAKE_DIR) \
		BUILD_DIR=$(TYRQUAKE_CPU_BUILD_DIR) \
		BIN_DIR=$(TYRQUAKE_CPU_BIN_DIR) \
		USE_SDL=Y VID_TARGET=sdl IN_TARGET=sdl \
		SND_TARGET=sdl CD_TARGET=null \
		USE_X86_ASM=N QBASEDIR="$(QUAKE_BASEDIR)" \
		$(TYRQUAKE_CPU_BIN_DIR)/tyr-quake
	@echo "Classic CPU TyrQuake: $(TYRQUAKE_CPU_BIN)"

clean:
	$(MAKE) -C host/linux clean
	$(MAKE) -C $(TYRQUAKE_DIR) \
		BUILD_DIR=$(TYRQUAKE_BUILD_DIR) \
		BIN_DIR=$(TYRQUAKE_BIN_DIR) clean
	rm -rf build *.jou *.log *.str

# Vivado 2026.1 does not select its Ubuntu/24 compatibility libraries on
# Ubuntu 26. Keep them scoped to FPGA commands, outside host/Quake builds.
VIVADO_COMPAT_LIB_DIR := $(abspath $(dir $(VIVADO))/../lib/lnx64.o/Ubuntu/24)
ifneq ($(wildcard $(VIVADO_COMPAT_LIB_DIR)/libncurses.so.5),)
project project-fury check raster-synth-check timing-fury place-fury fury-preflight \
bitstream bitstream-fury bitstream-debug bitstream-from-routed \
bitstream-incremental bitstream-fast bitstream-fast-incremental \
mcs mcs-fury mcs-debug flash flash-fury flash-dry-run \
$(BIT_FILE) $(FURY_BIT_FILE) $(DEBUG_BIT_FILE) \
$(MCS_FILE) $(FURY_MCS_FILE) $(DEBUG_MCS_FILE): export LD_LIBRARY_PATH := $(VIVADO_COMPAT_LIB_DIR)$(if $(LD_LIBRARY_PATH),:$(LD_LIBRARY_PATH))
endif

.PHONY: test-vertex-varying-precision
test-vertex-varying-precision:
	VIVADO=$(VIVADO) bash scripts/test_vertex_varying_precision.sh

.PHONY: test-vertex-quotient-precision
test-vertex-quotient-precision:
	VIVADO=$(VIVADO) bash scripts/test_vertex_quotient_precision.sh

# GL1 compatibility regressions. No Vivado, flashing or desktop session needed.
GL1_ARGS ?=
.PHONY: gl1-tests test-gl1 test-gl1-software test-gl1-mesa test-gl1-fpga test-gl1-compare test-gl1-runner

gl1-tests:
	$(MAKE) -C host/linux -j2 gl1-tests

.PHONY: test-gl1-lighting-rtl
test-gl1-lighting-rtl:
	$(MAKE) -C host/linux -j2 test-gl1-light-ioctl build/gl1/lighting_rtl_frames build/gl1/groad_gl1_tests_mesa
	VIVADO=$(VIVADO) python3 -B scripts/test_gl1_lighting_rtl.py

test-gl1: test-gl1-software

test-gl1-software:
	$(MAKE) -C host/linux -j2 gl1-tests-groad
	python3 -B scripts/gl1_conformance.py --backend software $(GL1_ARGS)

test-gl1-mesa:
	$(MAKE) -C host/linux -j2 gl1-tests-mesa
	python3 -B scripts/gl1_conformance.py --backend mesa $(GL1_ARGS)

test-gl1-fpga:
	$(MAKE) -C host/linux -j2 gl1-tests-groad
	python3 -B scripts/gl1_conformance.py --backend fpga $(GL1_ARGS)

test-gl1-compare: gl1-tests
	python3 -B scripts/gl1_conformance.py --backend compare $(GL1_ARGS)

.PHONY: test-piglit-gl10
test-piglit-gl10:
	$(MAKE) -C host/linux -j2 piglit-gl10-fpga
	python3 -B scripts/run_piglit_gl10.py --bin-dir host/linux/build/gl1 $(GL1_ARGS)

test-gl1-runner:
	python3 -B scripts/test_gl1_conformance.py
