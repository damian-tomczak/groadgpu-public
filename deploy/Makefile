SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

repo_dir := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/..)
TRACE_TOOLS_DIR ?= $(if $(wildcard ./bin/groad_trace_replay),./bin,$(repo_dir)/host/linux)
TRACE_BISECT ?= $(or $(wildcard $(TRACE_TOOLS_DIR)/groad_trace_bisect),$(TRACE_TOOLS_DIR)/groad_trace_bisect.sh)
TRACE_BISECT_TOOLS = --replay "$(TRACE_TOOLS_DIR)/groad_trace_replay" \
	--frame-compare "$(TRACE_TOOLS_DIR)/groad_frame_compare" \
	--geometry-compare "$(TRACE_TOOLS_DIR)/groad_geometry_compare"

QUAKE_FPGA_BIN ?= $(or $(wildcard ./bin/tyr-glquake),$(repo_dir)/tyrquake/bin/groad/tyr-glquake)
QUAKE_SOFTWARE_BIN ?= $(or $(wildcard ./bin/tyr-glquake-software),$(repo_dir)/tyrquake/bin/groad-software/tyr-glquake)
QUAKE_BASEDIR ?= $(repo_dir)/assets/quake
DRM_RENDER_NODE ?=
GROADGPU_APPS_DIR ?= $(repo_dir)/output/apps
station_app = $(shell if test -x "$(GROADGPU_APPS_DIR)/$(1)"; then printf '%s' "$(GROADGPU_APPS_DIR)/$(1)"; \
	elif test -x "./bin/$(1)"; then printf '%s' "./bin/$(1)"; else printf '%s' "$(repo_dir)/host/linux/$(1)"; fi)
QUAKE_BENCH_BIN ?= $(shell if test -x "$(GROADGPU_APPS_DIR)/tyr-glquake"; then printf '%s' "$(GROADGPU_APPS_DIR)/tyr-glquake"; \
	else printf '%s' "$(QUAKE_FPGA_BIN)"; fi)

LOG_DIR ?= logs
DUMP_DIR ?= dumps
TRACE_DIR ?= traces
QUAKE_DUMP_FRAMES ?= 8
QUAKE_DUMP_SKIP_FRAMES ?= 120
QUAKE_FPS_SKIP_FRAMES ?= 120
QUAKE_TRACE_FRAME ?= 120
QUAKE_RESOLUTION ?= 640x360
QUAKE_WIDTH ?= $(word 1,$(subst x, ,$(QUAKE_RESOLUTION)))
QUAKE_HEIGHT ?= $(word 2,$(subst x, ,$(QUAKE_RESOLUTION)))
QUAKE_WINDOW_WIDTH ?= 1600
QUAKE_WINDOW_HEIGHT ?= 900
QUAKE_REQUIRE_NATIVE ?= 1
QUAKE_MAP ?= start
QUAKE_VIEWSIZE ?= 100
TRACE_FILE ?= $(TRACE_DIR)/quake-frame-$(QUAKE_TRACE_FRAME).gtrace
TRACE_BISECT_PIXEL_LIMIT ?= 0
TRACE_BISECT_CHANNEL_TOLERANCE ?= 0
TRACE_SETUP_DUMP ?= 0
FRAGMENT_PROBE ?= 470,250
FRAGMENT_PROBE_DRAW_LIMIT ?= 1
FRAGMENT_SCAN_COUNT ?= 8
FRAGMENT_SCAN_THRESHOLD ?= 16
TRACE_FIRST_DRAW_PROBES ?= 4
TRACE_PIXEL ?= 336,100
FPS_FRAMES ?= 120
default_texture := assets/quake/qw/skins/player_base.png
TEXTURE_FILE ?= $(shell if test -r "$(GROADGPU_APPS_DIR)/$(default_texture)"; then printf '%s' "$(GROADGPU_APPS_DIR)/$(default_texture)"; \
	else printf '%s' "$(repo_dir)/$(default_texture)"; fi)
TEXTURE_MIP_LEVEL ?= 0
TEXTURE_MIP_LEVELS ?= 0 1 2
MODEL_FILE ?= $(repo_dir)/assets/models/stanford_bunny_res3.ply
MODEL_MAX_TRIANGLES ?= 0
MODEL_TIMEOUT_MS ?= 60000
PCI_BDF ?=
DEVICE ?=
USER_BAR ?=
DDR_ADDR ?=
SIZE ?= 4096
DMA_TEST ?= 0
DIAG_TIMEOUT ?= 30
XDMA_TEST_BIN ?= $(call station_app,xdma_linux_test)
DRM_INFO_BIN ?= $(call station_app,groad_drm_info)

GROAD_UMD_ENV := -u GROAD_DESCRIPTOR_TRACE GROAD_DRM_RENDER_NODE="$(DRM_RENDER_NODE)"
GROAD_RELEASE_ENV := env \
	-u GROAD_DUMP_AND_EXIT \
	-u GROAD_DUMP_DIR \
	-u GROAD_DUMP_LIMIT \
	-u GROAD_DUMP_PREFIX \
	-u GROAD_DUMP_SKIP \
	-u GROAD_BENCHMARK_FRAMES \
	-u GROAD_BENCHMARK_SKIP_FRAMES \
	-u GROAD_FRAGMENT_PROBE \
	-u GROAD_GEOMETRY_TRACE \
	-u GROAD_DESCRIPTOR_TRACE \
	-u GROAD_TEXTURE_FORCE_MIP \
	-u GROAD_TRACE_AND_EXIT \
	-u GROAD_TRACE_CAPTURE \
	-u GROAD_TRACE_FRAME \
	-u GROAD_REPLAY_RENDER_SCALE \
	-u GROAD_WINDOW_WIDTH \
	-u GROAD_WINDOW_HEIGHT \
	-u GROAD_REQUIRE_NATIVE_TARGET \
	-u GROAD_TANG_DEVICE \
	-u GROAD_TANG_OUTPUT_WIDTH \
	-u GROAD_TANG_OUTPUT_HEIGHT \
	GROAD_DRM_RENDER_NODE="$(DRM_RENDER_NODE)" \
	GROAD_DUMP=off \
	GROAD_FRAME_PROBE=off \
	GROAD_LOG=quiet \
	GROAD_PROFILE=off \
	GROAD_STATS_EVERY=0

GROAD_QUAKE_ENV := $(GROAD_RELEASE_ENV) \
	GROAD_WINDOW_WIDTH="$(QUAKE_WINDOW_WIDTH)" \
	GROAD_WINDOW_HEIGHT="$(QUAKE_WINDOW_HEIGHT)" \
	GROAD_REQUIRE_NATIVE_TARGET="$(QUAKE_REQUIRE_NATIVE)"

.PHONY: help quake-fpga quake-software quake-fpga-dump quake-software-dump quake-trace-capture \
	quake-fragment-probe trace-fragment-scan trace-compare-dump trace-setup-dump \
	trace-first-draw trace-pixel-history trace-draw-bisect require-drm require-quake \
	require-quake-software require-quake-data require-quake-resolution require-trace-replay \
	require-geometry-compare require-frame-compare require-trace-bisect require-trace-file

help:
	@printf '%s\n' \
	    'Build the comparison tools with make -C host/linux groad_trace_replay groad_geometry_compare groad_frame_compare.' \
	    'make -f deploy/Makefile quake-trace-capture                  Capture a frame on KU5P.' \
	    'make -f deploy/Makefile trace-compare-dump TRACE_FILE=frame.gtrace' \
	    'Use trace-setup-dump, trace-first-draw, trace-pixel-history or trace-fragment-scan for more detail.' \
	    'make -f deploy/Makefile quake-fpga-fps FPS_FRAMES=120        Benchmark native Quake.' \
	    'Demo benchmarks: cube-fpga-fps, textured-cube-fpga-fps[-mips], model-fpga-fps, model-software-fps.' \
	    'Reports: check-xdma, diagnose-pcie-requester, diagnose-xdma, diagnose-drm, diagnose-axi-ddr, diag-user-bar, diag-clock-profile.' \
	    'Set PCI_BDF for multiple cards, DEVICE for an XDMA prefix, USER_BAR or DRM_RENDER_NODE to select a node.' \
	    'Build xdma_linux_test with make -C host/linux xdma_linux_test before running a DMA test.' \
	    'test-xdma[-small|-medium|-large] writes and verifies DDR4 at a caller-supplied unused DDR_ADDR.'

require-drm:
	@shopt -s nullglob; \
	nodes=(/dev/dri/renderD*); \
	if [[ -n "$(DRM_RENDER_NODE)" ]]; then nodes=("$(DRM_RENDER_NODE)"); fi; \
	for node in "$${nodes[@]}"; do \
		device=/sys/class/drm/"$$(basename "$$node")"/device; \
		driver="$$(basename "$$(readlink -f "$$device/driver")")"; \
		if [[ ( "$$driver" == groadgpu_ku5p || "$$driver" == xdma ) && \
		      -r "$$device/vendor" && "$$(cat "$$device/vendor")" == 0x10ee && \
		      -c "$$node" && -r "$$node" && -w "$$node" ]]; then exit 0; fi; \
	done; \
	echo 'No accessible GROAD DRM render node bound to the KU5P driver.' >&2; exit 1

require-quake: require-quake-data
	@test -x "$(QUAKE_FPGA_BIN)" || { echo "Missing $(QUAKE_FPGA_BIN). Run make quake-fpga." >&2; exit 1; }

require-quake-software: require-quake-data
	@test -x "$(QUAKE_SOFTWARE_BIN)" || { echo "Missing $(QUAKE_SOFTWARE_BIN). Run make quake-software." >&2; exit 1; }

require-quake-data:
	@test -f "$(QUAKE_BASEDIR)/id1/pak0.pak" || { echo "Missing Quake data: $(QUAKE_BASEDIR)/id1/pak0.pak" >&2; exit 1; }
	@if [[ "$$(stat -c %s "$(QUAKE_BASEDIR)/id1/pak0.pak")" -lt 1000000 ]]; then \
		echo "Quake pak0.pak is missing its game data." >&2; exit 1; \
	fi

require-trace-replay:
	@test -x "$(TRACE_TOOLS_DIR)/groad_trace_replay" || { echo "Missing $(TRACE_TOOLS_DIR)/groad_trace_replay" >&2; exit 1; }

require-geometry-compare:
	@test -x "$(TRACE_TOOLS_DIR)/groad_geometry_compare" || { echo "Missing $(TRACE_TOOLS_DIR)/groad_geometry_compare" >&2; exit 1; }

require-frame-compare:
	@test -x "$(TRACE_TOOLS_DIR)/groad_frame_compare" || { echo "Missing $(TRACE_TOOLS_DIR)/groad_frame_compare" >&2; exit 1; }

require-trace-bisect:
	@test -x "$(TRACE_BISECT)" || { echo "Missing $(TRACE_BISECT)" >&2; exit 1; }

require-trace-file:
	@test -s "$(TRACE_FILE)" || { echo "Missing or empty UMD trace: $(TRACE_FILE)" >&2; exit 1; }

require-quake-resolution:
	@case "$(QUAKE_RESOLUTION)" in \
		640x360|800x450|960x540|1280x720|1600x900) ;; \
		*) echo "Unsupported QUAKE_RESOLUTION: $(QUAKE_RESOLUTION)" >&2; exit 1 ;; \
	esac
	@if [[ ! "$(QUAKE_WIDTH)" =~ ^[0-9]+$$ || ! "$(QUAKE_HEIGHT)" =~ ^[0-9]+$$ ]]; then \
		echo "QUAKE_WIDTH and QUAKE_HEIGHT must be positive integers" >&2; \
		exit 1; \
	fi
	@if (( $(QUAKE_WIDTH) < 16 || $(QUAKE_WIDTH) > 1600 || \
	       $(QUAKE_HEIGHT) < 16 || $(QUAKE_HEIGHT) > 900 || \
	       $(QUAKE_WIDTH) % 16 != 0 )); then \
		echo "Unsupported Quake resolution $(QUAKE_WIDTH)x$(QUAKE_HEIGHT)" >&2; \
		echo "Native targets support up to 1600x900 with width aligned to 16 pixels" >&2; \
		exit 1; \
	fi

quake-software: require-quake-software require-quake-resolution
	@$(GROAD_QUAKE_ENV) "$(QUAKE_SOFTWARE_BIN)" \
		-basedir "$(abspath $(QUAKE_BASEDIR))" \
		-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
		+m_freelook 1 +viewsize "$(QUAKE_VIEWSIZE)" +map "$(QUAKE_MAP)"

quake-fpga: require-drm require-quake require-quake-resolution
	@$(GROAD_QUAKE_ENV) "$(QUAKE_FPGA_BIN)" \
		-basedir "$(abspath $(QUAKE_BASEDIR))" \
		-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
		+m_freelook 1 +viewsize "$(QUAKE_VIEWSIZE)" +map "$(QUAKE_MAP)"

quake-software-dump: require-quake-software require-quake-resolution
	@if [[ "$(QUAKE_DUMP_FRAMES)" == "0" ]]; then \
		echo "QUAKE_DUMP_FRAMES must be greater than zero" >&2; \
		exit 1; \
	fi
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/quake-software-dump-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/quake-software-$$stamp"; \
	mkdir -p "$$dump_dir"; \
	{ \
		echo "quake-software-dump date=$$(date -Is) host=$$(hostname) basedir=$(abspath $(QUAKE_BASEDIR)) resolution=$(QUAKE_WIDTH)x$(QUAKE_HEIGHT) map=$(QUAKE_MAP) dump_dir=$$dump_dir skip=$(QUAKE_DUMP_SKIP_FRAMES) frames=$(QUAKE_DUMP_FRAMES)"; \
		$(GROAD_QUAKE_ENV) GROAD_DUMP=all GROAD_DUMP_DIR="$$dump_dir" \
			GROAD_DUMP_PREFIX="quake-software" \
			GROAD_DUMP_SKIP="$(QUAKE_DUMP_SKIP_FRAMES)" \
			GROAD_DUMP_LIMIT="$(QUAKE_DUMP_FRAMES)" GROAD_DUMP_AND_EXIT=1 \
			GROAD_PROFILE=summary "$(QUAKE_SOFTWARE_BIN)" \
			-basedir "$(abspath $(QUAKE_BASEDIR))" \
			-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
			+m_freelook 1 +map "$(QUAKE_MAP)"; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	count=$$(find "$$dump_dir" -maxdepth 1 -type f -name '*.ppm' | wc -l); \
	echo "Dump sequence saved: $$dump_dir ($$count frame(s))" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	if [[ "$$count" != "$(QUAKE_DUMP_FRAMES)" ]]; then \
		echo "Expected $(QUAKE_DUMP_FRAMES) dumps, got $$count" >&2; \
		exit 1; \
	fi; \
	exit "$$rc"

quake-fpga-dump: require-drm require-quake require-quake-resolution
	@if [[ "$(QUAKE_DUMP_FRAMES)" == "0" ]]; then \
		echo "QUAKE_DUMP_FRAMES must be greater than zero" >&2; \
		exit 1; \
	fi
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/quake-fpga-dump-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/quake-fpga-$$stamp"; \
	mkdir -p "$$dump_dir"; \
	{ \
		echo "quake-fpga-dump date=$$(date -Is) host=$$(hostname) basedir=$(abspath $(QUAKE_BASEDIR)) resolution=$(QUAKE_WIDTH)x$(QUAKE_HEIGHT) map=$(QUAKE_MAP) dump_dir=$$dump_dir skip=$(QUAKE_DUMP_SKIP_FRAMES) frames=$(QUAKE_DUMP_FRAMES)"; \
		$(GROAD_QUAKE_ENV) GROAD_DUMP=all \
			GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX="quake-fpga" \
			GROAD_DUMP_SKIP="$(QUAKE_DUMP_SKIP_FRAMES)" \
			GROAD_DUMP_LIMIT="$(QUAKE_DUMP_FRAMES)" GROAD_DUMP_AND_EXIT=1 \
			GROAD_PROFILE=summary "$(QUAKE_FPGA_BIN)" \
			-basedir "$(abspath $(QUAKE_BASEDIR))" \
			-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
			+m_freelook 1 +map "$(QUAKE_MAP)"; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	count=$$(find "$$dump_dir" -maxdepth 1 -type f -name '*.ppm' | wc -l); \
	echo "Dump sequence saved: $$dump_dir ($$count frame(s))" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	if [[ "$$count" != "$(QUAKE_DUMP_FRAMES)" ]]; then \
		echo "Expected $(QUAKE_DUMP_FRAMES) dumps, got $$count" >&2; \
		exit 1; \
	fi; \
	exit "$$rc"

quake-trace-capture: require-drm require-quake require-quake-resolution
	@mkdir -p "$(LOG_DIR)" "$$(dirname "$(TRACE_FILE)")"; \
	log="$(LOG_DIR)/quake-trace-capture-$$(date +%Y%m%d-%H%M%S).log"; \
	{ \
		echo "quake-trace-capture date=$$(date -Is) host=$$(hostname) frame=$(QUAKE_TRACE_FRAME) trace=$(TRACE_FILE) basedir=$(abspath $(QUAKE_BASEDIR)) resolution=$(QUAKE_WIDTH)x$(QUAKE_HEIGHT) map=$(QUAKE_MAP)"; \
		$(GROAD_QUAKE_ENV) GROAD_TRACE_CAPTURE="$(TRACE_FILE)" \
			GROAD_TRACE_FRAME="$(QUAKE_TRACE_FRAME)" \
			GROAD_TRACE_AND_EXIT=1 "$(QUAKE_FPGA_BIN)" \
			-basedir "$(abspath $(QUAKE_BASEDIR))" \
			-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
			+m_freelook 1 +map "$(QUAKE_MAP)"; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	if [[ ! -s "$(TRACE_FILE)" ]]; then \
		echo "UMD trace was not created: $(TRACE_FILE)" | tee -a "$$log"; \
		exit 1; \
	fi; \
	echo "UMD trace saved: $(TRACE_FILE) ($$(stat -c %s "$(TRACE_FILE)") bytes)" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	exit "$$rc"

quake-fragment-probe: require-drm require-trace-replay require-geometry-compare require-trace-file
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/quake-fragment-probe-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/quake-fragment-probe-$$stamp"; \
	mkdir -p "$$dump_dir"; \
	{ \
		echo "quake-fragment-probe date=$$(date -Is) host=$$(hostname) trace=$(TRACE_FILE) pixel=$(FRAGMENT_PROBE) draw_limit=$(FRAGMENT_PROBE_DRAW_LIMIT)"; \
		fpga_geometry="$$dump_dir/fpga.ggeo"; \
		fpga_rc=0; \
		env $(GROAD_UMD_ENV) GROAD_FRAGMENT_PROBE="$(FRAGMENT_PROBE)" \
			GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
			GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=fpga \
			GROAD_GEOMETRY_TRACE="$$fpga_geometry" \
			"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend fpga \
			--draw-limit "$(FRAGMENT_PROBE_DRAW_LIMIT)" \
			--trace "$(TRACE_FILE)" || fpga_rc=$$?; \
		software_rc=2; \
		if [[ "$$fpga_rc" == "0" ]] && \
			scale=$$("$(TRACE_TOOLS_DIR)/groad_geometry_compare" --print-render-scale "$$fpga_geometry"); then \
			echo "Matched fragment-probe render scale: $$scale (from FPGA geometry trace)"; \
			software_rc=0; \
			env -u GROAD_DESCRIPTOR_TRACE GROAD_FRAGMENT_PROBE="$(FRAGMENT_PROBE)" \
				GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
				GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=software \
				GROAD_GEOMETRY_TRACE="$$dump_dir/software.ggeo" \
				"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend software --render-scale "$$scale" \
				--draw-limit "$(FRAGMENT_PROBE_DRAW_LIMIT)" \
				--trace "$(TRACE_FILE)" || software_rc=$$?; \
		else \
			echo "Software probe skipped: no successful FPGA replay with valid render-scale metadata."; \
		fi; \
		echo "fragment-probe status: software=$$software_rc fpga=$$fpga_rc"; \
		[[ "$$software_rc" == "0" && "$$fpga_rc" == "0" ]]; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	probe_count=$$(grep -c -F "GROAD fragment probe:" "$$log" || true); \
	echo "Fragment probe log: $$log ($$probe_count result line(s))" | tee -a "$$log"; \
	echo "Synchronized probe dumps: $$dump_dir" | tee -a "$$log"; \
	if [[ "$$rc" != "0" || "$$probe_count" != "2" ]]; then exit 1; fi

trace-fragment-scan: require-drm require-trace-replay require-geometry-compare require-frame-compare require-trace-file
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/trace-fragment-scan-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/trace-fragment-scan-$$stamp"; \
	pixels="$$dump_dir/pixels.txt"; \
	mkdir -p "$$dump_dir"; \
	{ \
		echo "trace-fragment-scan date=$$(date -Is) host=$$(hostname) trace=$(TRACE_FILE) count=$(FRAGMENT_SCAN_COUNT) threshold=$(FRAGMENT_SCAN_THRESHOLD)"; \
		sha256sum -- "$(TRACE_FILE)" || exit 1; \
		echo "Full-frame comparison uses every draw; selected pixels are supplementary diagnostics."; \
		echo "PXP1 reports ROP/store/flush/AXI; PIN1 adds UV, texel, mip/LOD and ROP inputs when available and associated."; \
		fpga_geometry="$$dump_dir/fpga.ggeo"; \
		software_geometry="$$dump_dir/software.ggeo"; \
		fpga_rc=0; \
		$(GROAD_RELEASE_ENV) GROAD_LOG=info GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
			GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=fpga \
			GROAD_GEOMETRY_TRACE="$$fpga_geometry" \
			"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend fpga \
			--trace "$(TRACE_FILE)" || fpga_rc=$$?; \
		software_rc=2; geometry_rc=2; compare_rc=2; \
		if [[ "$$fpga_rc" == "0" ]] && \
			scale=$$("$(TRACE_TOOLS_DIR)/groad_geometry_compare" --print-render-scale "$$fpga_geometry"); then \
			echo "Matched fragment-scan render scale: $$scale (from FPGA geometry trace)"; \
			software_rc=0; \
			$(GROAD_RELEASE_ENV) GROAD_LOG=info GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
				GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=software \
				GROAD_GEOMETRY_TRACE="$$software_geometry" \
				"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend software --render-scale "$$scale" \
				--trace "$(TRACE_FILE)" || software_rc=$$?; \
		else \
			echo "Software scan skipped: no successful FPGA replay with valid render-scale metadata."; \
		fi; \
		if [[ "$$software_rc" == "0" && "$$fpga_rc" == "0" ]]; then \
			geometry_rc=0; compare_rc=0; \
			"$(TRACE_TOOLS_DIR)/groad_geometry_compare" "$$software_geometry" \
				"$$fpga_geometry" || geometry_rc=$$?; \
			"$(TRACE_TOOLS_DIR)/groad_frame_compare" \
				--pixel-limit "$(TRACE_BISECT_PIXEL_LIMIT)" \
				--channel-tolerance "$(TRACE_BISECT_CHANNEL_TOLERANCE)" \
				--select-count "$(FRAGMENT_SCAN_COUNT)" \
				--selection-threshold "$(FRAGMENT_SCAN_THRESHOLD)" \
				--selection-output "$$pixels" \
				"$$dump_dir/software-frame-000000.ppm" \
				"$$dump_dir/fpga-frame-000000.ppm" || compare_rc=$$?; \
		fi; \
		selected_count=0; \
		if [[ -f "$$pixels" ]]; then selected_count=$$(wc -l < "$$pixels"); fi; \
		echo "Selected fragment pixels: $$selected_count"; \
		probe_rc=0; \
		if [[ "$$software_rc" == "0" && "$$fpga_rc" == "0" && \
		      "$$compare_rc" -le 1 && "$$geometry_rc" -le 1 ]]; then \
			while IFS= read -r pixel; do \
				[[ -n "$$pixel" ]] || continue; \
				echo "FRAGMENT_SCAN pixel=$$pixel backend=fpga"; \
				$(GROAD_RELEASE_ENV) GROAD_FRAGMENT_PROBE="$$pixel" \
					GROAD_LOG=info "$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend fpga \
					--no-wait --trace "$(TRACE_FILE)" || probe_rc=$$?; \
				echo "FRAGMENT_SCAN pixel=$$pixel backend=software"; \
				$(GROAD_RELEASE_ENV) GROAD_FRAGMENT_PROBE="$$pixel" GROAD_LOG=info \
					"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend software --render-scale "$$scale" \
					--no-wait --trace "$(TRACE_FILE)" || probe_rc=$$?; \
			done < "$$pixels"; \
		fi; \
		echo "fragment-scan status: software=$$software_rc fpga=$$fpga_rc geometry=$$geometry_rc compare=$$compare_rc probes=$$probe_rc"; \
		[[ "$$software_rc" == "0" && "$$fpga_rc" == "0" && \
		   "$$geometry_rc" == "0" && "$$compare_rc" == "0" && "$$probe_rc" == "0" ]]; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	selected_count=0; \
	if [[ -f "$$pixels" ]]; then selected_count=$$(wc -l < "$$pixels"); fi; \
	expected=$$((selected_count * 2)); \
	probe_count=$$(grep -c -F "GROAD fragment probe:" "$$log" || true); \
	echo "Fragment scan results: probes=$$probe_count expected=$$expected" | tee -a "$$log"; \
	echo "Fragment scan log: $$log" | tee -a "$$log"; \
	echo "Fragment scan dumps: $$dump_dir" | tee -a "$$log"; \
	if [[ "$$rc" != "0" || "$$probe_count" != "$$expected" ]]; then exit 1; fi

trace-setup-dump: TRACE_SETUP_DUMP = 1
trace-setup-dump: trace-compare-dump

trace-compare-dump: require-drm require-trace-replay require-geometry-compare require-frame-compare require-trace-file
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/trace-compare-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/trace-compare-$$stamp"; \
	mkdir -p "$$dump_dir"; \
	{ \
		echo "trace-compare date=$$(date -Is) host=$$(hostname) trace=$(TRACE_FILE) dump_dir=$$dump_dir"; \
		if [[ "$(TRACE_SETUP_DUMP)" == "1" ]]; then \
			[[ -f "$(TRACE_TOOLS_DIR)/groad_descriptor_compare.py" ]] || { echo "Missing $(TRACE_TOOLS_DIR)/groad_descriptor_compare.py" >&2; exit 1; }; \
			command -v python3 >/dev/null || { echo "Missing python3."; exit 1; }; \
			echo "Job-scoped KMD descriptor/setup capture requested (UAPI 1.20)."; \
		fi; \
		descriptor_env=(); \
		if [[ "$(TRACE_SETUP_DUMP)" == "1" ]]; then descriptor_env=("GROAD_DESCRIPTOR_TRACE=$$dump_dir/fpga.gdesc"); fi; \
		software_geometry="$$dump_dir/software.ggeo"; \
		fpga_geometry="$$dump_dir/fpga.ggeo"; \
		fpga_rc=0; \
		env $(GROAD_UMD_ENV) GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
			GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=fpga \
			GROAD_GEOMETRY_TRACE="$$fpga_geometry" \
			"$${descriptor_env[@]}" \
			"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend fpga \
			--trace "$(TRACE_FILE)" || fpga_rc=$$?; \
		software_rc=2; geometry_rc=2; frame_rc=2; setup_rc=0; \
		if [[ "$(TRACE_SETUP_DUMP)" == "1" ]]; then \
			python3 "$(TRACE_TOOLS_DIR)/groad_descriptor_compare.py" "$$dump_dir/fpga.gdesc" "$$fpga_geometry" || setup_rc=$$?; \
			echo "DDR descriptor/setup capture status: $$setup_rc"; \
		fi; \
		if [[ "$$fpga_rc" == "0" ]] && \
			scale=$$("$(TRACE_TOOLS_DIR)/groad_geometry_compare" --print-render-scale "$$fpga_geometry"); then \
			echo "Matched replay render scale: $$scale (from FPGA geometry trace)"; \
			software_rc=0; \
			env -u GROAD_DESCRIPTOR_TRACE GROAD_DUMP=first GROAD_DUMP_AND_EXIT=1 \
				GROAD_DUMP_DIR="$$dump_dir" GROAD_DUMP_PREFIX=software \
				GROAD_GEOMETRY_TRACE="$$software_geometry" \
				"$(TRACE_TOOLS_DIR)/groad_trace_replay" --backend software --render-scale "$$scale" \
				--trace "$(TRACE_FILE)" || software_rc=$$?; \
		fi; \
		if [[ "$$software_rc" == "0" && "$$fpga_rc" == "0" ]]; then \
			geometry_rc=0; frame_rc=0; \
			"$(TRACE_TOOLS_DIR)/groad_geometry_compare" "$$software_geometry" \
				"$$fpga_geometry" || geometry_rc=$$?; \
			"$(TRACE_TOOLS_DIR)/groad_frame_compare" \
				--pixel-limit "$(TRACE_BISECT_PIXEL_LIMIT)" \
				--channel-tolerance "$(TRACE_BISECT_CHANNEL_TOLERANCE)" \
				"$$dump_dir/software-frame-000000.ppm" \
				"$$dump_dir/fpga-frame-000000.ppm" || frame_rc=$$?; \
		fi; \
		echo "trace-compare status: software=$$software_rc fpga=$$fpga_rc geometry=$$geometry_rc frame=$$frame_rc"; \
		[[ "$$software_rc" == "0" && "$$fpga_rc" == "0" && "$$geometry_rc" == "0" && "$$frame_rc" == "0" && "$$setup_rc" == "0" ]]; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	count=$$(find "$$dump_dir" -maxdepth 1 -type f -name '*.ppm' | wc -l); \
	geometry_count=$$(find "$$dump_dir" -maxdepth 1 -type f -name '*.ggeo' | wc -l); \
	echo "Synchronized trace dumps: $$dump_dir ($$count frame(s))" | tee -a "$$log"; \
	echo "Post-clipping geometry traces: $$geometry_count" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	if [[ "$$rc" != "0" || "$$count" != "2" || "$$geometry_count" != "2" ]]; then exit 1; fi

trace-first-draw trace-pixel-history: require-drm require-trace-replay require-geometry-compare require-frame-compare require-trace-bisect require-trace-file
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/$@-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/$@-$$stamp"; \
	watch_args=(); \
	if [[ "$@" == trace-pixel-history ]]; then watch_args=(--watch-pixel "$(TRACE_PIXEL)"); fi; \
	{ \
		echo "$@ date=$$(date -Is) host=$$(hostname) trace=$(TRACE_FILE) dump_dir=$$dump_dir $${watch_args[*]}"; \
		$(GROAD_RELEASE_ENV) "$(TRACE_BISECT)" $(TRACE_BISECT_TOOLS) --scan \
			--trace "$(TRACE_FILE)" --output "$$dump_dir" \
			"$${watch_args[@]}" \
			--probe-count "$(TRACE_FIRST_DRAW_PROBES)" \
			--pixel-limit "$(TRACE_BISECT_PIXEL_LIMIT)" \
			--channel-tolerance "$(TRACE_BISECT_CHANNEL_TOLERANCE)"; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	echo "Prefix search evidence: $$dump_dir" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	exit "$$rc"

trace-draw-bisect: require-drm require-trace-replay require-geometry-compare require-frame-compare require-trace-bisect require-trace-file
	@mkdir -p "$(LOG_DIR)" "$(DUMP_DIR)"; \
	stamp=$$(date +%Y%m%d-%H%M%S); \
	log="$(LOG_DIR)/trace-draw-bisect-$$stamp.log"; \
	dump_dir="$(DUMP_DIR)/trace-draw-bisect-$$stamp"; \
	{ \
		echo "trace-draw-bisect date=$$(date -Is) host=$$(hostname) trace=$(TRACE_FILE) dump_dir=$$dump_dir"; \
		$(GROAD_RELEASE_ENV) "$(TRACE_BISECT)" $(TRACE_BISECT_TOOLS) \
			--trace "$(TRACE_FILE)" --output "$$dump_dir" \
			--pixel-limit "$(TRACE_BISECT_PIXEL_LIMIT)" \
			--channel-tolerance "$(TRACE_BISECT_CHANNEL_TOLERANCE)"; \
	} 2>&1 | tee "$$log"; \
	rc=$${PIPESTATUS[0]}; \
	echo "Trace draw bisection: $$dump_dir" | tee -a "$$log"; \
	echo "Log saved: $$log"; \
	exit "$$rc"

# FPS uses the application's own completed-frame counters.
fps_runner = bash "$(repo_dir)/deploy/run_fps_benchmark.sh" "$(LOG_DIR)" "$@" "$(FPS_FRAMES)"
demo_env = $(GROAD_RELEASE_ENV) GROAD_PROFILE=summary

.PHONY: quake-fpga-fps cube-fpga-fps textured-cube-fpga-fps textured-cube-fpga-fps-mips \
	model-fpga-fps model-software-fps

quake-fpga-fps: require-drm require-quake-data require-quake-resolution
	@test -x "$(QUAKE_BENCH_BIN)" || { echo "Missing $(QUAKE_BENCH_BIN). Run make quake-fpga." >&2; exit 1; }
	@if [[ ! "$(QUAKE_FPS_SKIP_FRAMES)" =~ ^(0|[1-9][0-9]{0,9})$$ ]] || \
		(( $(QUAKE_FPS_SKIP_FRAMES) > 4294967295 )); then \
		echo 'QUAKE_FPS_SKIP_FRAMES must be a nonnegative 32-bit integer.' >&2; exit 2; \
	fi
	@$(fps_runner) $(GROAD_QUAKE_ENV) GROAD_PROFILE=summary \
		GROAD_BENCHMARK_SKIP_FRAMES="$(QUAKE_FPS_SKIP_FRAMES)" GROAD_BENCHMARK_FRAMES="$(FPS_FRAMES)" \
		"$(QUAKE_BENCH_BIN)" -basedir "$$(realpath -m -- "$(QUAKE_BASEDIR)")" \
		-width "$(QUAKE_WIDTH)" -height "$(QUAKE_HEIGHT)" -window \
		+m_freelook 1 +viewsize "$(QUAKE_VIEWSIZE)" +map "$(QUAKE_MAP)"

cube-fpga-fps: require-drm
	@$(fps_runner) $(demo_env) "$(call station_app,xdma_wayland_cube)" --benchmark-frames "$(FPS_FRAMES)"

textured-cube-fpga-fps textured-cube-fpga-fps-mips: require-drm
	@test -r "$(TEXTURE_FILE)" || { echo "Set TEXTURE_FILE to the texture for this benchmark." >&2; exit 1; }
	@set -e; \
	read -r -a levels <<< "$(if $(filter %-mips,$@),$(TEXTURE_MIP_LEVELS),$(TEXTURE_MIP_LEVEL))"; \
	for mip in "$${levels[@]}"; do \
		if [[ ! "$$mip" =~ ^([0-9]|1[0-5])$$ ]]; then echo "Invalid mip level: $$mip" >&2; exit 2; fi; \
	done; \
	if (( ! $${#levels[@]} )); then echo 'Supply at least one mip level.' >&2; exit 2; fi; \
	for mip in "$${levels[@]}"; do \
		$(fps_runner) $(demo_env) GROAD_TEXTURE_FORCE_MIP="$$mip" \
			"$(call station_app,xdma_wayland_textured_cube)" --texture "$(TEXTURE_FILE)" \
			--benchmark-frames "$(FPS_FRAMES)"; \
	done

model-fpga-fps: require-drm
model-fpga-fps: model_program := xdma_wayland_model
model-software-fps: model_program := xdma_wayland_model_software
model-fpga-fps model-software-fps:
	@test -r "$(MODEL_FILE)" || { echo "Missing model $(MODEL_FILE)." >&2; exit 1; }
	@$(fps_runner) $(demo_env) GROAD_RENDER_TIMEOUT_MS="$(MODEL_TIMEOUT_MS)" \
		"$(call station_app,$(model_program))" --model "$(MODEL_FILE)" \
		--max-triangles "$(MODEL_MAX_TRIANGLES)" --benchmark-frames "$(FPS_FRAMES)"

.PHONY: check-xdma diagnose-pcie-requester diagnose-xdma diagnose-drm diagnose-axi-ddr \
	diag-user-bar diag-clock-profile test-xdma test-xdma-small test-xdma-medium test-xdma-large

test-xdma-small: SIZE = 4096
test-xdma-medium: SIZE = 1048576
test-xdma-large: SIZE = 67108864

check-xdma diagnose-pcie-requester diagnose-xdma diagnose-drm diagnose-axi-ddr \
diag-user-bar diag-clock-profile test-xdma test-xdma-small test-xdma-medium test-xdma-large:
	@set -o pipefail; \
	mkdir -p -- "$(LOG_DIR)" || exit $$?; \
	log=$$(mktemp --suffix=.log -- "$(LOG_DIR)/$@-XXXXXXXX") || exit $$?; \
	echo "Diagnostics log: $$log"; \
	python3 -u "$(repo_dir)/deploy/station_diagnostics.py" "$(if $(filter test-xdma-%,$@),test-xdma,$@)" \
		$(if $(PCI_BDF),--pci-bdf "$(PCI_BDF)") \
		$(if $(DEVICE),--device "$(DEVICE)") \
		$(if $(USER_BAR),--user-bar "$(USER_BAR)") \
		$(if $(DRM_RENDER_NODE),--render-node "$(DRM_RENDER_NODE)") \
		$(if $(filter 1,$(DMA_TEST)),--with-dma) \
		$(if $(DDR_ADDR),--ddr-addr "$(DDR_ADDR)") --size "$(SIZE)" --timeout "$(DIAG_TIMEOUT)" \
		--dma-exec "$(XDMA_TEST_BIN)" --drm-exec "$(DRM_INFO_BIN)" 2>&1 | tee "$$log"
