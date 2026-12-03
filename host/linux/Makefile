CC ?= gcc
AR ?= ar
.DEFAULT_GOAL := all
CFLAGS ?= -O2 -Wall -Wextra -std=c11
RASTER_CAPS_HEADER := $(firstword $(wildcard ../../third_party/dma_ip_drivers/XDMA/linux-kernel/xdma/groad_raster_caps.h ../../dma_ip_drivers/XDMA/linux-kernel/xdma/groad_raster_caps.h))
CFLAGS += -I$(dir $(RASTER_CAPS_HEADER))
DEPFLAGS := -MMD -MP
PKG_CONFIG ?= pkg-config
WAYLAND_SCANNER ?= wayland-scanner

PROTO_DIR := protocols
WAYLAND_PROTOCOLS_DIR ?= $(shell $(PKG_CONFIG) --variable=pkgdatadir wayland-protocols)
VIEWPORTER_XML ?= $(WAYLAND_PROTOCOLS_DIR)/stable/viewporter/viewporter.xml
BUILD_DIR := build
WAYLAND_CFLAGS := $(shell $(PKG_CONFIG) --cflags wayland-client wayland-cursor libdrm gbm libdecor-0 xkbcommon 2>/dev/null)
WAYLAND_LIBS := $(shell $(PKG_CONFIG) --libs wayland-client wayland-cursor libdrm gbm libdecor-0 xkbcommon 2>/dev/null)
PROJECT_UAPI_CFLAGS := -I../../include/uapi
PROJECT_UAPI_HEADER := $(firstword $(wildcard ../../include/uapi/drm/groad_drm.h ../../../include/uapi/drm/groad_drm.h))
WAYLAND_GEN := \
	$(BUILD_DIR)/viewporter-client-protocol.h \
	$(BUILD_DIR)/viewporter-protocol.c \
	$(BUILD_DIR)/xdg-shell-client-protocol.h \
	$(BUILD_DIR)/xdg-shell-protocol.c \
	$(BUILD_DIR)/linux-dmabuf-unstable-v1-client-protocol.h \
	$(BUILD_DIR)/linux-dmabuf-unstable-v1-protocol.c \
	$(BUILD_DIR)/xdg-decoration-unstable-v1-client-protocol.h \
	$(BUILD_DIR)/xdg-decoration-unstable-v1-protocol.c \
	$(BUILD_DIR)/relative-pointer-unstable-v1-client-protocol.h \
	$(BUILD_DIR)/relative-pointer-unstable-v1-protocol.c \
	$(BUILD_DIR)/pointer-constraints-unstable-v1-client-protocol.h \
	$(BUILD_DIR)/pointer-constraints-unstable-v1-protocol.c
WAYLAND_PROTO_OBJS := \
	$(BUILD_DIR)/viewporter-protocol.o \
	$(BUILD_DIR)/xdg-shell-protocol.o \
	$(BUILD_DIR)/linux-dmabuf-unstable-v1-protocol.o \
	$(BUILD_DIR)/xdg-decoration-unstable-v1-protocol.o \
	$(BUILD_DIR)/relative-pointer-unstable-v1-protocol.o \
	$(BUILD_DIR)/pointer-constraints-unstable-v1-protocol.o
MYGPU_BACKEND_LIB := $(BUILD_DIR)/libmygpubackend.a
GROAD_UMD_LIB := $(BUILD_DIR)/libgroadumd.a
GROAD_UMD_SONAME := libgroadumd.so.1
GROAD_GL1_SONAME := libgroadgl1.so.1
GROAD_GL1_LIB := $(BUILD_DIR)/libgroadgl1.so
GROAD_GL1_APP_LIBS := $(GROAD_GL1_LIB) $(BUILD_DIR)/libgroadumd.so
GL1_DIR := ../../tyrquake/common
GL1_OBJS := $(BUILD_DIR)/groad_gl1_compat.o $(BUILD_DIR)/groad_gl1_lighting_math.o $(BUILD_DIR)/groad_gl1_lighting_dispatch.o
GROAD_WINDOW_LIB := $(BUILD_DIR)/libgroadwindow.a
GROAD_IMAGE_LIB := $(BUILD_DIR)/libgroadimage.a
APP_LIBS := $(GROAD_UMD_LIB) $(GROAD_WINDOW_LIB) $(MYGPU_BACKEND_LIB)
TEXTURE_APP_LIBS := $(APP_LIBS) $(GROAD_IMAGE_LIB)
APP_HEADERS := groad_umd.h groad_trace.h groad_window.h mygpu.h mygpu_cmd.h mygpu_geometry_trace.h
MYGPU_BACKEND_OBJS := \
	$(BUILD_DIR)/mygpu_fixed.o \
	$(BUILD_DIR)/mygpu_frame.o \
	$(BUILD_DIR)/mygpu_geometry_trace.o \
	$(BUILD_DIR)/mygpu_descriptor_trace.o \
	$(BUILD_DIR)/mygpu_scene.o \
	$(BUILD_DIR)/mygpu_drm.o \
	$(BUILD_DIR)/mygpu_xdma.o \
	$(BUILD_DIR)/mygpu_wayland.o \
	$(WAYLAND_PROTO_OBJS)
GROAD_UMD_OBJS := $(BUILD_DIR)/groad_umd.o $(BUILD_DIR)/groad_trace.o
GROAD_WINDOW_OBJS := $(BUILD_DIR)/groad_window.o
GROAD_IMAGE_OBJS := $(BUILD_DIR)/groad_image.o
HOST_OBJS := $(sort $(MYGPU_BACKEND_OBJS) $(GROAD_UMD_OBJS) $(GROAD_WINDOW_OBJS) $(GROAD_IMAGE_OBJS))
HOST_DEPS := $(HOST_OBJS:.o=.d)

-include $(HOST_DEPS) $(GL1_OBJS:.o=.d)

# These utilities and demos compile and link one C source in one invocation.
# Keep its transitive headers in the dependency graph as well.
xdma_wayland_%: private CFLAGS += $(DEPFLAGS) -MF $(BUILD_DIR)/$(@F).app.d -MT $@
groad_lighting groad_drm_info $(BUILD_DIR)/quake: private CFLAGS += $(DEPFLAGS) -MF $(BUILD_DIR)/$(@F).app.d -MT $@
groad_drm_info: | $(BUILD_DIR)
-include $(wildcard $(BUILD_DIR)/*.app.d)

.PHONY: all test-primitives test-matrices test-textures test-fragment-state test-trace test-geometry-trace test-async test-drm-submission clean flash flash-dry-run
.SECONDARY: $(WAYLAND_GEN)

# Linked only by the explicit two-device Quake target. Normal GROAD programs
# retain their existing dependencies and never open a Tang device.
.PHONY: taau-live-client
taau-live-client: $(BUILD_DIR)/libtaaulive.a
.PHONY: taau-bulk-client
taau-bulk-client: $(BUILD_DIR)/libtaaubulk.a
.PHONY: taau-read-batch-client
taau-read-batch-client: $(BUILD_DIR)/libtaaureadbatch.a
$(BUILD_DIR)/taau_bulk_live.o: ../../upscaler/client/taau_bulk_live.c ../../upscaler/client/taau_bulk_live.h ../../upscaler/client/taau_bulk_mailbox.h ../../upscaler/client/taau_live_test.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -c -o $@ $<
$(BUILD_DIR)/libtaaubulk.a: $(BUILD_DIR)/taau_bulk_live.o
	$(AR) rcs $@ $^
$(BUILD_DIR)/taau_live.o: ../../upscaler/client/taau_live.c ../../upscaler/client/taau_live.h ../../upscaler/client/taau_live_test.h ../../upscaler/include/taau_frame_transport.h ../../upscaler/include/taau_transport.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -c -o $@ $<
$(BUILD_DIR)/taau_native_dma.o: ../../upscaler/client/taau_native_dma.c ../../upscaler/client/taau_native_dma.h ../../upscaler/client/taau_native_dma_test.h ../../upscaler/vendor/gowin_pcie_demo/include/gowin_pcie_bar_drv_uapi.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -c -o $@ $<
$(BUILD_DIR)/taau_native_live.o: ../../upscaler/client/taau_native_live.c ../../upscaler/client/taau_native_live.h ../../upscaler/client/taau_native_live_test.h ../../upscaler/client/taau_native_mailbox.h ../../upscaler/client/taau_live.h ../../upscaler/driver/taau_frame_validate.h ../../upscaler/include/taau_frame_transport.h ../../upscaler/include/taau_transport.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -c -o $@ $<
$(BUILD_DIR)/libtaaulive.a: $(BUILD_DIR)/taau_live.o $(BUILD_DIR)/taau_native_dma.o $(BUILD_DIR)/taau_native_live.o
	$(AR) rcs $@ $^
# Separate object and archive: the experimental v3 packet format must never
# replace the native-v1 implementation used by the currently programmed image.
$(BUILD_DIR)/taau_native_read_batch.o: ../../upscaler/client/taau_native_live.c ../../upscaler/client/taau_native_live.h ../../upscaler/client/taau_native_live_test.h ../../upscaler/client/taau_native_mailbox.h ../../upscaler/client/taau_live.h ../../upscaler/driver/taau_frame_validate.h ../../upscaler/include/taau_frame_transport.h ../../upscaler/include/taau_transport.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -DTAAU_NATIVE_READ_BATCH -c -o $@ $<
$(BUILD_DIR)/libtaaureadbatch.a: $(BUILD_DIR)/taau_live.o $(BUILD_DIR)/taau_native_dma.o $(BUILD_DIR)/taau_native_read_batch.o
	$(AR) rcs $@ $^

.PHONY: taau-dmabuf-client
taau-dmabuf-client: $(BUILD_DIR)/libtaaudmabuf.a
$(BUILD_DIR)/taau_native_dmabuf.o: ../../upscaler/client/taau_native_live.c ../../upscaler/client/taau_native_live.h ../../upscaler/client/taau_native_live_test.h ../../upscaler/client/taau_native_mailbox.h ../../upscaler/client/taau_live.h ../../upscaler/driver/taau_frame_validate.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -DTAAU_NATIVE_DMABUF=1 -c -o $@ $<
$(BUILD_DIR)/libtaaudmabuf.a: $(BUILD_DIR)/taau_live.o $(BUILD_DIR)/taau_native_dma.o $(BUILD_DIR)/taau_native_dmabuf.o
	$(AR) rcs $@ $^
-include $(BUILD_DIR)/taau_native_dmabuf.d

.PHONY: taau-host-burst-client
taau-host-burst-client: $(BUILD_DIR)/libtaauhostburst.a
$(BUILD_DIR)/taau_native_host_burst.o: ../../upscaler/client/taau_native_live.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) -DTAAU_NATIVE_DMABUF=1 -DTAAU_NATIVE_READ_RANGE=1 -c -o $@ $<
$(BUILD_DIR)/libtaauhostburst.a: $(BUILD_DIR)/taau_live.o $(BUILD_DIR)/taau_native_dma.o $(BUILD_DIR)/taau_native_host_burst.o
	$(AR) rcs $@ $^
-include $(BUILD_DIR)/taau_native_host_burst.d

.PHONY: taau-read-stream-client
taau-read-stream-client: $(BUILD_DIR)/libtaaureadstream.a
TAAU_READ_STREAM_DEFINES := -DTAAU_NATIVE_DMABUF=1 -DTAAU_NATIVE_READ_STREAM=1
$(BUILD_DIR)/taau_native_stream_live.o: ../../upscaler/client/taau_native_live.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) $(TAAU_READ_STREAM_DEFINES) -c -o $@ $<
$(BUILD_DIR)/taau_native_stream_dma.o: ../../upscaler/client/taau_native_dma.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(DEPFLAGS) $(TAAU_READ_STREAM_DEFINES) -c -o $@ $<
$(BUILD_DIR)/libtaaureadstream.a: $(BUILD_DIR)/taau_live.o $(BUILD_DIR)/taau_native_stream_dma.o $(BUILD_DIR)/taau_native_stream_live.o
	$(AR) rcs $@ $^
-include $(BUILD_DIR)/taau_native_stream_live.d $(BUILD_DIR)/taau_native_stream_dma.d

-include $(BUILD_DIR)/taau_live.d $(BUILD_DIR)/taau_native_dma.d $(BUILD_DIR)/taau_native_live.d
-include $(BUILD_DIR)/taau_bulk_live.d
-include $(BUILD_DIR)/taau_native_read_batch.d

# Headless trace replay deliberately links no window, DRM, or XDMA objects.
TRACE_EXPORT_OBJS := $(BUILD_DIR)/groad_trace.o $(BUILD_DIR)/mygpu_fixed.o \
	$(BUILD_DIR)/mygpu_scene.o $(BUILD_DIR)/mygpu_geometry_trace.o
.PHONY: trace-export test-depth-export test-trace-export
trace-export: $(BUILD_DIR)/groad_trace_export

$(BUILD_DIR)/groad_trace_export: groad_trace_export.c $(TRACE_EXPORT_OBJS) groad_trace.h mygpu.h
	$(CC) $(CFLAGS) -I. -o $@ $< $(TRACE_EXPORT_OBJS) -lm

$(BUILD_DIR)/test_depth_export: test_depth_export.c $(TRACE_EXPORT_OBJS) mygpu.h
	$(CC) $(CFLAGS) -I. -o $@ $< $(TRACE_EXPORT_OBJS) -lm

test-depth-export: $(BUILD_DIR)/test_depth_export
	./$(BUILD_DIR)/test_depth_export

$(BUILD_DIR)/test_trace_export_fixture: test_trace_export_fixture.c $(TRACE_EXPORT_OBJS) groad_trace.h mygpu.h
	$(CC) $(CFLAGS) -I. -o $@ $< $(TRACE_EXPORT_OBJS) -lm

test-trace-export: trace-export test-depth-export $(BUILD_DIR)/test_trace_export_fixture
	python3 -B test_trace_export.py

.PHONY: test-raster-caps
.PHONY: test-pixel-probe
.PHONY: test-descriptor-trace
test-descriptor-trace: $(BUILD_DIR)/test_descriptor_trace
	./$(BUILD_DIR)/test_descriptor_trace

$(BUILD_DIR)/test_descriptor_trace: test_descriptor_trace.c mygpu_descriptor_trace.c mygpu_descriptor_trace.h $(PROJECT_UAPI_HEADER) | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -o $@ test_descriptor_trace.c mygpu_descriptor_trace.c

test-pixel-probe: $(BUILD_DIR)/test_pixel_probe
	./$(BUILD_DIR)/test_pixel_probe

$(BUILD_DIR)/test_pixel_probe: test_pixel_probe.c mygpu_pixel_probe.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) -o $@ $<

test-raster-caps: $(BUILD_DIR)/test_raster_caps
	./$(BUILD_DIR)/test_raster_caps

$(BUILD_DIR)/test_raster_caps: test_raster_caps.c $(RASTER_CAPS_HEADER) | $(BUILD_DIR)
	$(CC) $(CFLAGS) -o $@ $<

all: groad_drm_info groad_trace_replay groad_geometry_compare groad_frame_compare xdma_linux_test xdma_wayland_triangle xdma_wayland_triangle_software xdma_wayland_primitives xdma_wayland_primitives_software xdma_wayland_fragment_texture_test xdma_wayland_fragment_texture_test_software xdma_wayland_fragment_rop_test xdma_wayland_fragment_rop_test_software xdma_wayland_cube xdma_wayland_cube_software xdma_wayland_textured_cube xdma_wayland_texture_quad xdma_wayland_texture_quad_software xdma_wayland_model xdma_wayland_model_software

$(BUILD_DIR)/quake: groad_quake_launcher.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

groad_lighting: groad_lighting.c $(GL1_DIR)/groad_gl1_compat.h $(GROAD_GL1_APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -I$(GL1_DIR) \
		-o $@ $< $(GROAD_GL1_APP_LIBS) $(WAYLAND_LIBS) -lm

groad_drm_info: groad_drm_info.c $(PROJECT_UAPI_HEADER)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -o $@ $< \
		$(WAYLAND_LIBS)

test_primitive_assembly: test_primitive_assembly.c $(MYGPU_BACKEND_LIB) mygpu.h mygpu_cmd.h
	$(CC) $(CFLAGS) -I. -o $@ test_primitive_assembly.c \
		$(MYGPU_BACKEND_LIB) -lm

test-primitives: test_primitive_assembly
	./test_primitive_assembly

test_matrix_stack: test_matrix_stack.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		test_matrix_stack.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

test-matrices: test_matrix_stack
	./test_matrix_stack

test_texture_objects: test_texture_objects.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		test_texture_objects.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

test-textures: test_texture_objects
	./test_texture_objects

test_fragment_pipeline: test_fragment_pipeline.c $(MYGPU_BACKEND_LIB) mygpu.h mygpu_cmd.h
	$(CC) $(CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -o $@ test_fragment_pipeline.c \
		$(MYGPU_BACKEND_LIB) -lm

test-fragment-state: test_fragment_pipeline
	./test_fragment_pipeline

test_groad_trace: test_groad_trace.c $(GROAD_UMD_LIB) $(MYGPU_BACKEND_LIB) groad_trace.h mygpu.h mygpu_cmd.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		test_groad_trace.c $(GROAD_UMD_LIB) $(MYGPU_BACKEND_LIB) \
		$(WAYLAND_LIBS) -lm

test-trace: test_groad_trace
	./test_groad_trace

test_geometry_trace: test_geometry_trace.c groad_geometry_compare $(MYGPU_BACKEND_LIB) mygpu_geometry_trace.h
	$(CC) $(CFLAGS) -I. -o $@ test_geometry_trace.c \
		$(MYGPU_BACKEND_LIB) -lm

test-geometry-trace: test_geometry_trace groad_frame_compare
	./test_geometry_trace

test_xdma_async: test_xdma_async.c $(MYGPU_BACKEND_LIB) mygpu.h mygpu_cmd.h
	$(CC) $(CFLAGS) -I. -o $@ test_xdma_async.c \
		$(MYGPU_BACKEND_LIB) -lm

test-async: test_xdma_async
	./test_xdma_async

test_drm_submission: test_drm_submission.c $(MYGPU_BACKEND_LIB) mygpu.h mygpu_cmd.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -o $@ \
		test_drm_submission.c $(MYGPU_BACKEND_LIB) -lm

test-drm-submission: test_drm_submission
	./test_drm_submission

xdma_linux_test: xdma_linux_test.c
	$(CC) $(CFLAGS) -o $@ $<

groad_trace_replay: groad_trace_replay.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		groad_trace_replay.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

groad_geometry_compare: groad_geometry_compare.c mygpu_geometry_trace.h
	$(CC) $(CFLAGS) -I. -o $@ groad_geometry_compare.c

groad_frame_compare: groad_frame_compare.c
	$(CC) $(CFLAGS) -o $@ groad_frame_compare.c

xdma_wayland_triangle: xdma_wayland_triangle.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_triangle.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_triangle_software: xdma_wayland_triangle_software.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_triangle_software.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_primitives: xdma_wayland_primitives.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_primitives.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_primitives_software: xdma_wayland_primitives.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) \
		-DPRIMITIVES_SOFTWARE=1 -o $@ xdma_wayland_primitives.c \
		$(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_fragment_texture_test: xdma_wayland_fragment_texture_test.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_fragment_texture_test.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_fragment_texture_test_software: xdma_wayland_fragment_texture_test.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) \
		-DFRAGMENT_TEXTURE_SOFTWARE=1 -o $@ \
		xdma_wayland_fragment_texture_test.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_fragment_rop_test: xdma_wayland_fragment_rop_test.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_fragment_rop_test.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_fragment_rop_test_software: xdma_wayland_fragment_rop_test.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) \
		-DFRAGMENT_ROP_SOFTWARE=1 -o $@ \
		xdma_wayland_fragment_rop_test.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_cube: xdma_wayland_cube.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_cube.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_cube_software: xdma_wayland_cube_software.c $(APP_LIBS) $(APP_HEADERS)
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_cube_software.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_textured_cube: xdma_wayland_textured_cube.c $(TEXTURE_APP_LIBS) $(APP_HEADERS) groad_image.h groad_demo_asset.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_textured_cube.c $(TEXTURE_APP_LIBS) $(WAYLAND_LIBS) -lm -lz

xdma_wayland_texture_quad: xdma_wayland_texture_quad.c $(TEXTURE_APP_LIBS) $(APP_HEADERS) groad_image.h groad_demo_asset.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_texture_quad.c $(TEXTURE_APP_LIBS) $(WAYLAND_LIBS) -lm -lz

xdma_wayland_texture_quad_software: xdma_wayland_texture_quad.c $(TEXTURE_APP_LIBS) $(APP_HEADERS) groad_image.h groad_demo_asset.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -DTEXTURE_QUAD_SOFTWARE=1 -o $@ \
		xdma_wayland_texture_quad.c $(TEXTURE_APP_LIBS) $(WAYLAND_LIBS) -lm -lz

xdma_wayland_model: xdma_wayland_model.c $(APP_LIBS) $(APP_HEADERS) groad_demo_asset.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_model.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

xdma_wayland_model_software: xdma_wayland_model_software.c $(APP_LIBS) $(APP_HEADERS) groad_demo_asset.h
	$(CC) $(CFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -o $@ \
		xdma_wayland_model_software.c $(APP_LIBS) $(WAYLAND_LIBS) -lm

$(MYGPU_BACKEND_LIB): $(MYGPU_BACKEND_OBJS)
	$(AR) rcs $@ $^

$(GROAD_UMD_LIB): $(GROAD_UMD_OBJS)
	$(AR) rcs $@ $^

$(BUILD_DIR)/$(GROAD_UMD_SONAME): $(GROAD_UMD_OBJS) $(GROAD_WINDOW_OBJS) $(MYGPU_BACKEND_OBJS)
	$(CC) $(LDFLAGS) -shared -Wl,-soname,$(GROAD_UMD_SONAME) -Wl,-z,defs -o $@ $^ $(WAYLAND_LIBS) -lm

$(BUILD_DIR)/libgroadumd.so: $(BUILD_DIR)/$(GROAD_UMD_SONAME)
	ln -sfn $(GROAD_UMD_SONAME) $@

# The adapter owns GL state. All GROAD GL clients share the same implementation.
$(BUILD_DIR)/groad_gl1_lighting_math.o $(BUILD_DIR)/groad_gl1_lighting_dispatch.o: private CFLAGS += -fvisibility=hidden
$(GL1_OBJS): $(BUILD_DIR)/%.o: $(GL1_DIR)/%.c Makefile | $(BUILD_DIR)
	$(CC) $(CFLAGS) -fPIC $(DEPFLAGS) $(WAYLAND_CFLAGS) -I. -I$(BUILD_DIR) -c -o $@ $<

$(BUILD_DIR)/$(GROAD_GL1_SONAME): $(GL1_OBJS) $(BUILD_DIR)/libgroadumd.so
	$(CC) $(LDFLAGS) -shared -Wl,-soname,$(GROAD_GL1_SONAME) -Wl,-z,defs -o $@ $^ -lm

$(GROAD_GL1_LIB): $(BUILD_DIR)/$(GROAD_GL1_SONAME)
	ln -sfn $(GROAD_GL1_SONAME) $@

$(GROAD_WINDOW_LIB): $(GROAD_WINDOW_OBJS)
	$(AR) rcs $@ $^

$(GROAD_IMAGE_LIB): $(GROAD_IMAGE_OBJS)
	$(AR) rcs $@ $^

$(BUILD_DIR)/groad_umd.o: groad_trace.h

$(BUILD_DIR)/mygpu_%.o: mygpu_%.c mygpu.h mygpu_cmd.h $(WAYLAND_GEN) Makefile | $(BUILD_DIR)
	$(CC) $(CFLAGS) -fPIC $(DEPFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -I$(BUILD_DIR) -c -o $@ $<

$(BUILD_DIR)/groad_%.o: groad_%.c groad_%.h mygpu.h groad_window.h Makefile | $(BUILD_DIR)
	$(CC) $(CFLAGS) -fPIC $(DEPFLAGS) $(WAYLAND_CFLAGS) $(PROJECT_UAPI_CFLAGS) -I. -I$(BUILD_DIR) -c -o $@ $<

$(BUILD_DIR)/%-protocol.o: $(BUILD_DIR)/%-protocol.c Makefile | $(BUILD_DIR)
	$(CC) $(CFLAGS) -fPIC $(DEPFLAGS) $(WAYLAND_CFLAGS) -I$(BUILD_DIR) -c -o $@ $<

$(BUILD_DIR):
	mkdir -p $@

$(BUILD_DIR)/viewporter-client-protocol.h: $(VIEWPORTER_XML) | $(BUILD_DIR)
	$(WAYLAND_SCANNER) client-header $< $@

$(BUILD_DIR)/viewporter-protocol.c: $(VIEWPORTER_XML) | $(BUILD_DIR)
	$(WAYLAND_SCANNER) private-code $< $@

$(BUILD_DIR)/%-client-protocol.h: $(PROTO_DIR)/%.xml | $(BUILD_DIR)
	$(WAYLAND_SCANNER) client-header $< $@

$(BUILD_DIR)/%-protocol.c: $(PROTO_DIR)/%.xml | $(BUILD_DIR)
	$(WAYLAND_SCANNER) private-code $< $@

clean:
	rm -rf $(BUILD_DIR) groad_lighting test_primitive_assembly test_matrix_stack test_texture_objects test_fragment_pipeline test_groad_trace test_geometry_trace test_xdma_async test_drm_submission groad_drm_info groad_trace_replay groad_geometry_compare groad_frame_compare xdma_linux_test xdma_wayland_triangle xdma_wayland_triangle_software xdma_wayland_primitives xdma_wayland_primitives_software xdma_wayland_fragment_texture_test xdma_wayland_fragment_texture_test_software xdma_wayland_fragment_rop_test xdma_wayland_fragment_rop_test_software xdma_wayland_cube xdma_wayland_cube_software xdma_wayland_textured_cube xdma_wayland_texture_quad xdma_wayland_texture_quad_software xdma_wayland_model xdma_wayland_model_software

.PHONY: flash flash-dry-run
flash flash-dry-run:
	$(MAKE) -C ../.. $@

# Optional GL1 regression suite (also available in the diagnostic source snapshot).
-include ../../tests/gl1/build.mk
