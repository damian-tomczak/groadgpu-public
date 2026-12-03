# Included from host/linux/Makefile. Tests are opt-in, never part of a bitstream.
GL1_ROOT := ../../tests/gl1
GL1_OUT := $(BUILD_DIR)/gl1
$(GL1_OUT)/%: private WAYLAND_LIBS += -Wl,-rpath,'$$ORIGIN/..'
GL1_ADAPTER := ../../tyrquake/common/groad_gl1_compat.c
GL1_CONTEXT := $(GL1_ROOT)/gl1_test_context.c
GL1_COMMON_HEADERS := $(GL1_ROOT)/gl1_test_context.h $(GL1_ROOT)/build.mk
GL1_GROAD_HEADERS := $(APP_HEADERS) ../../tyrquake/common/groad_gl1_compat.h
GL1_INCLUDES := -I. -I$(BUILD_DIR) -I$(GL1_ROOT) -I../../tyrquake/common
GL1_MESA_CFLAGS := $(shell $(PKG_CONFIG) --cflags egl gl 2>/dev/null)
GL1_MESA_LIBS := $(shell $(PKG_CONFIG) --libs egl gl 2>/dev/null)
GL1_PIGLIT := $(GL1_ROOT)/piglit
GL1_PIGLIT_IDS := general-fragment-center general-triangle-guardband-viewport general-geterror-inside-begin gl-1.0-empty-begin-end-clause
GL1_PIGLIT_general-fragment-center := $(GL1_PIGLIT)/upstream/tests/general/fragment-center.c
GL1_PIGLIT_general-triangle-guardband-viewport := $(GL1_PIGLIT)/upstream/tests/general/triangle-guardband-viewport.c
GL1_PIGLIT_general-geterror-inside-begin := $(GL1_PIGLIT)/upstream/tests/general/geterror-inside-begin.c
GL1_PIGLIT_gl-1.0-empty-begin-end-clause := $(GL1_PIGLIT)/upstream/tests/spec/gl-1.0/empty-begin-end-clause.c
GL1_PIGLIT_SUPPORT := $(GL1_PIGLIT)/piglit_port.c
GL1_PIGLIT_HEADERS := $(GL1_PIGLIT)/piglit-util-gl.h

ifneq ($(filter gl1-tests gl1-tests-groad gl1-tests-mesa piglit-gl10-fpga piglit-release release-apps $(GL1_OUT)/piglit-% $(BUILD_DIR)/piglit,$(MAKECMDGOALS)),)
ifeq ($(wildcard $(GL1_PIGLIT)/upstream/COPYING),)
$(error Missing Piglit sources. Run git submodule update --init -- tests/gl1/piglit/upstream from the repository root)
endif
endif

.PHONY: gl1-tests gl1-tests-groad gl1-tests-mesa

.PHONY: test-taau-capture
test-taau-capture: $(GL1_OUT)/taau_capture
	python3 -B $(GL1_ROOT)/test_taau_capture.py ./$(GL1_OUT)/taau_capture

$(GL1_OUT)/taau_capture: $(GL1_ROOT)/taau_capture.c $(GL1_GROAD_HEADERS) $(GROAD_GL1_APP_LIBS) | $(GL1_OUT)
	$(CC) $(CFLAGS) -ffast-math $(WAYLAND_CFLAGS) $(GL1_INCLUDES) -DGROAD_BACKEND_SOFTWARE=1 -o $@ $(GL1_ROOT)/taau_capture.c $(GROAD_GL1_APP_LIBS) $(WAYLAND_LIBS) -lm

gl1-tests: gl1-tests-groad gl1-tests-mesa
gl1-tests-groad: groad_drm_info $(foreach backend,software fpga,$(GL1_OUT)/groad_gl1_tests_$(backend) $(foreach id,$(GL1_PIGLIT_IDS),$(GL1_OUT)/piglit-$(id)-$(backend)))
gl1-tests-mesa: $(GL1_OUT)/groad_gl1_tests_mesa $(foreach id,$(GL1_PIGLIT_IDS),$(GL1_OUT)/piglit-$(id)-mesa)

$(GL1_OUT):
	mkdir -p $@

GL1_LIGHT_DISPATCH := ../../tyrquake/common/groad_gl1_lighting_dispatch.c
GL1_LIGHTING_SOURCES := $(GL1_ADAPTER) $(GL1_LIGHT_DISPATCH) ../../tyrquake/common/groad_gl1_lighting_math.c
GL1_LIGHTING_HEADERS := $(wildcard ../../tyrquake/common/groad_gl1_lighting*.h) \
	../../tyrquake/common/groad_gl1_lighting_api.inc groad_light_packet.h

.PHONY: test-gl1-light-ioctl
test-gl1-light-ioctl: $(GL1_OUT)/lighting_ioctl
	./$(GL1_OUT)/lighting_ioctl

$(GL1_OUT)/lighting_ioctl: $(GL1_ROOT)/lighting_ioctl.c $(GL1_LIGHT_DISPATCH) $(GL1_LIGHTING_HEADERS) $(GL1_GROAD_HEADERS) $(MYGPU_BACKEND_LIB) $(PROJECT_UAPI_HEADER) | $(GL1_OUT)
	$(CC) $(CFLAGS) -ffast-math $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) $(GL1_INCLUDES) -o $@ $< $(GL1_LIGHT_DISPATCH) $(MYGPU_BACKEND_LIB) $(WAYLAND_LIBS) -Wl,--wrap=drmIoctl -lm

# Exercise the FPGA lighting dispatch while rasterizing the test frames in software.
$(GL1_OUT)/lighting_rtl_frames: $(GL1_ROOT)/lighting_rtl_io.c $(GL1_ROOT)/gl1_cases.c $(GL1_CONTEXT) $(GL1_LIGHTING_SOURCES) $(GL1_LIGHTING_HEADERS) $(GL1_GROAD_HEADERS) $(GROAD_UMD_LIB) $(GROAD_WINDOW_LIB) $(MYGPU_BACKEND_LIB) | $(GL1_OUT)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(GL1_INCLUDES) -DGL1_TEST_BACKEND=0 -DGROAD_GL1_RTL_LIGHTING=1 -rdynamic -Wl,--wrap=groad_context_light_vertex -o $@ $< $(GL1_ROOT)/gl1_cases.c $(GL1_CONTEXT) $(GL1_LIGHTING_SOURCES) $(GROAD_UMD_LIB) $(GROAD_WINDOW_LIB) $(MYGPU_BACKEND_LIB) $(WAYLAND_LIBS) -lm -ldl

define GL1_BUILD_GROAD
$(GL1_OUT)/groad_gl1_tests_$(1): $(GL1_ROOT)/gl1_cases.c $(GL1_CONTEXT) $(GL1_COMMON_HEADERS) $(GL1_GROAD_HEADERS) $(GROAD_GL1_APP_LIBS) | $(GL1_OUT)
	$$(CC) $$(CFLAGS) $$(WAYLAND_CFLAGS) $$(GL1_INCLUDES) -DGL1_TEST_BACKEND=$(2) $(3) -rdynamic -o $$@ $$(GL1_ROOT)/gl1_cases.c $$(GL1_CONTEXT) $$(GROAD_GL1_APP_LIBS) $$(WAYLAND_LIBS) -lm -ldl
endef
$(eval $(call GL1_BUILD_GROAD,software,0,-DGROAD_BACKEND_SOFTWARE=1))
$(eval $(call GL1_BUILD_GROAD,fpga,1,))

$(GL1_OUT)/groad_gl1_tests_mesa: $(GL1_ROOT)/gl1_cases.c $(GL1_CONTEXT) $(GL1_COMMON_HEADERS) | $(GL1_OUT)
	$(CC) $(CFLAGS) $(GL1_MESA_CFLAGS) $(GL1_INCLUDES) -DGL1_TEST_BACKEND=2 -o $@ $(GL1_ROOT)/gl1_cases.c $(GL1_CONTEXT) $(GL1_MESA_LIBS) -lm -ldl

define GL1_BUILD_PIGLIT_GROAD
$(GL1_OUT)/piglit-$(1)-$(2): $(GL1_PIGLIT_$(1)) $(GL1_PIGLIT_SUPPORT) $(GL1_CONTEXT) $(GL1_COMMON_HEADERS) $(GL1_PIGLIT_HEADERS) $(GL1_GROAD_HEADERS) $(GROAD_GL1_APP_LIBS) | $(GL1_OUT)
	$$(CC) $$(CFLAGS) $$(WAYLAND_CFLAGS) $$(GL1_INCLUDES) -I$$(GL1_PIGLIT) -DGL1_TEST_BACKEND=$(3) $(4) -o $$@ $$(GL1_PIGLIT_$(1)) $$(GL1_PIGLIT_SUPPORT) $$(GL1_CONTEXT) $$(GROAD_GL1_APP_LIBS) $$(WAYLAND_LIBS) -lm -ldl
endef
$(foreach id,$(GL1_PIGLIT_IDS),$(eval $(call GL1_BUILD_PIGLIT_GROAD,$(id),software,0,-DGROAD_BACKEND_SOFTWARE=1)))
$(foreach id,$(GL1_PIGLIT_IDS),$(eval $(call GL1_BUILD_PIGLIT_GROAD,$(id),fpga,1,)))

define GL1_BUILD_PIGLIT_MESA
$(GL1_OUT)/piglit-$(1)-mesa: $(GL1_PIGLIT_$(1)) $(GL1_PIGLIT_SUPPORT) $(GL1_CONTEXT) $(GL1_COMMON_HEADERS) $(GL1_PIGLIT_HEADERS) | $(GL1_OUT)
	$$(CC) $$(CFLAGS) $$(GL1_MESA_CFLAGS) $$(GL1_INCLUDES) -I$$(GL1_PIGLIT) -DGL1_TEST_BACKEND=2 -o $$@ $$(GL1_PIGLIT_$(1)) $$(GL1_PIGLIT_SUPPORT) $$(GL1_CONTEXT) $$(GL1_MESA_LIBS) -lm -ldl
endef
$(foreach id,$(GL1_PIGLIT_IDS),$(eval $(call GL1_BUILD_PIGLIT_MESA,$(id))))

# The 50 KU5P tests in the upstream spec/!opengl 1.0 profile have their own
# fixture and binary names. Most build targets do not need this catalog.
ifneq ($(filter piglit-gl10-fpga $(GL1_OUT)/piglit-gl10-%-fpga piglit-release $(BUILD_DIR)/piglit release-apps,$(MAKECMDGOALS)),)
GL10_FIXTURE := $(GL1_PIGLIT)/gl10
GL10_OUT := $(GL1_OUT)/gl10
GL10_MANIFEST := $(GL1_PIGLIT)/gl10-manifest.json
GL10_RELEASE_BINS := $(BUILD_DIR)/piglit-release-cases
GL10_UPSTREAM := $(GL1_PIGLIT)/upstream
GL10_CATALOG := ../../scripts/piglit_sources.py
GL10_INPUTS := $(shell python3 -B $(GL10_CATALOG) $(GL1_PIGLIT))
ifneq ($(.SHELLSTATUS),0)
$(error Cannot read the Piglit source manifests)
endif
GL10_SOURCES := $(addprefix $(GL10_UPSTREAM)/,$(filter %.c %.h,$(GL10_INPUTS)))
GL10_FIXTURE_SOURCES := $(wildcard $(GL10_FIXTURE)/*.[ch])
GL10_INCLUDES := -I$(GL10_FIXTURE) -I$(GL10_UPSTREAM)/tests/util $(GL1_INCLUDES)
GL10_FLAGS := $(CFLAGS) $(WAYLAND_CFLAGS) $(GL10_INCLUDES) -DGL1_TEST_BACKEND=1 \
              -DGL_GLEXT_PROTOTYPES=1 -D_GNU_SOURCE -std=gnu11
GL10_OBJECTS := $(addprefix $(GL10_OUT)/,gl10_port.o helpers.o shader.o fdo-bitmap.o gl1_test_context.o)

$(GL10_OUT) $(GL10_RELEASE_BINS):
	mkdir -p $@

$(GL10_OUT)/gl_guard.h: $(GL10_FIXTURE)/gen_gl_guard.py $(GL10_CATALOG) $(GL10_MANIFEST) $(GL1_PIGLIT)/upstream-manifest.json $(GL10_SOURCES) $(GL10_FIXTURE_SOURCES) | $(GL10_OUT)
	python3 $< --cc "$(CC)" $(GL10_SOURCES) $(GL10_FIXTURE_SOURCES) > $@.tmp && mv $@.tmp $@

$(GL10_OUT)/%.o: $(GL10_FIXTURE)/%.c $(GL10_OUT)/gl_guard.h | $(GL10_OUT)
	$(CC) $(GL10_FLAGS) -include $(GL10_OUT)/gl_guard.h $(DEPFLAGS) -c $< -o $@
$(GL10_OUT)/fdo-bitmap.o: $(GL10_UPSTREAM)/tests/util/fdo-bitmap.c | $(GL10_OUT)
	$(CC) $(CFLAGS) $(DEPFLAGS) -c $< -o $@
$(GL10_OUT)/gl1_test_context.o: $(GL1_CONTEXT) $(GL1_COMMON_HEADERS) $(GL1_GROAD_HEADERS) | $(GL10_OUT)
	$(CC) $(GL10_FLAGS) $(DEPFLAGS) -c $< -o $@
define GL10_BUILD_CASE
GL10_BINARIES += $$(GL1_OUT)/piglit-gl10-$(1)-fpga
$$(GL1_OUT)/piglit-gl10-$(1)-fpga: $$(GL1_PIGLIT)/$(2) $$(GL10_FIXTURE)/piglit-util-gl.h $$(GL10_OUT)/gl_guard.h $$(GL10_OBJECTS) $$(GROAD_GL1_APP_LIBS)
	$$(CC) $$(GL10_FLAGS) -include $$(GL10_OUT)/gl_guard.h -rdynamic -o $$@ $$< $$(GL10_OBJECTS) $$(GROAD_GL1_APP_LIBS) $$(WAYLAND_LIBS) -lm -ldl

# Release cases use the installed GL1 adapter and UMD and carry no developer RUNPATH.
GL10_RELEASE_CASES += $$(GL10_RELEASE_BINS)/piglit-gl10-$(1)-fpga
$$(GL10_RELEASE_BINS)/piglit-gl10-$(1)-fpga: $$(GL1_PIGLIT)/$(2) $$(GL10_FIXTURE)/piglit-util-gl.h $$(GL10_OUT)/gl_guard.h $$(GL10_OBJECTS) $$(GROAD_GL1_APP_LIBS) | $$(GL10_RELEASE_BINS)
	$$(CC) $$(GL10_FLAGS) $$(DEPFLAGS) -MF $$@.d -MT $$@ -include $$(GL10_OUT)/gl_guard.h -rdynamic -o $$@ $$< $$(GL10_OBJECTS) $$(GROAD_GL1_APP_LIBS) $$(WAYLAND_LIBS) -lm -ldl
endef

$(GL10_OUT)/cases.mk: $(GL10_MANIFEST) $(GL10_FIXTURE)/profile_make.py $(GL10_SOURCES) $(GL10_UPSTREAM)/COPYING | $(GL10_OUT)
	python3 $(GL10_FIXTURE)/profile_make.py $(GL10_MANIFEST) > $@.tmp && mv $@.tmp $@
include $(GL10_OUT)/cases.mk
-include $(GL10_OBJECTS:.o=.d) $(GL10_RELEASE_CASES:%=%.d)

.PHONY: piglit-gl10-fpga
piglit-gl10-fpga: $(GL10_BINARIES)

.PHONY: piglit-release
piglit-release: $(BUILD_DIR)/piglit

$(BUILD_DIR)/piglit: $(GL10_RELEASE_CASES) $(GL10_MANIFEST) $(GL10_UPSTREAM)/COPYING $(GL1_PIGLIT)/COPYING.LGPL-2.1 \
                     $(GL1_PIGLIT)/release_bootstrap.c $(GL1_PIGLIT)/release_main.py \
                     ../../scripts/build_piglit_release.py ../../scripts/run_piglit_gl10.py ../../scripts/gl1_conformance.py
	python3 -B ../../scripts/build_piglit_release.py --cc "$(CC)" --bin-dir "$(GL10_RELEASE_BINS)" --output "$@"
endif
