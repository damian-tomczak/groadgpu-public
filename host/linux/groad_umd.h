#ifndef GROAD_UMD_H
#define GROAD_UMD_H

#include "groad_window.h"
#include "groad_light_packet.h"
#include "groad_trace.h"
#include "mygpu.h"

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <signal.h>

enum groad_matrix_mode {
    GROAD_MODELVIEW = MYGPU_MODELVIEW,
    GROAD_PROJECTION = MYGPU_PROJECTION,
};

enum groad_matrix_name {
    GROAD_MODELVIEW_MATRIX = MYGPU_MODELVIEW_MATRIX,
    GROAD_PROJECTION_MATRIX = MYGPU_PROJECTION_MATRIX,
};

enum groad_primitive {
    GROAD_TRIANGLES = MYGPU_TRIANGLES,
    GROAD_QUADS = MYGPU_QUADS,
    GROAD_TRIANGLE_STRIP = MYGPU_TRIANGLE_STRIP,
    GROAD_TRIANGLE_FAN = MYGPU_TRIANGLE_FAN,
    GROAD_POLYGON = MYGPU_POLYGON,
};

enum groad_cap {
    GROAD_ALPHA_TEST = MYGPU_ALPHA_TEST,
    GROAD_BLEND = MYGPU_BLEND,
    GROAD_DEPTH_TEST = MYGPU_DEPTH_TEST,
    GROAD_TEXTURE_2D = MYGPU_TEXTURE_2D,
};

enum groad_compare_func {
    GROAD_NEVER = MYGPU_NEVER,
    GROAD_LESS = MYGPU_LESS,
    GROAD_EQUAL = MYGPU_EQUAL,
    GROAD_LEQUAL = MYGPU_LEQUAL,
    GROAD_GREATER = MYGPU_GREATER,
    GROAD_NOTEQUAL = MYGPU_NOTEQUAL,
    GROAD_GEQUAL = MYGPU_GEQUAL,
    GROAD_ALWAYS = MYGPU_ALWAYS,
};

enum groad_blend_factor {
    GROAD_ZERO = MYGPU_ZERO,
    GROAD_ONE = MYGPU_ONE,
    GROAD_SRC_ALPHA = MYGPU_SRC_ALPHA,
    GROAD_ONE_MINUS_SRC_ALPHA = MYGPU_ONE_MINUS_SRC_ALPHA,
    GROAD_DST_COLOR = MYGPU_DST_COLOR,
    GROAD_ONE_MINUS_SRC_COLOR = MYGPU_ONE_MINUS_SRC_COLOR,
};

enum groad_pixel_format {
    GROAD_COLOR_INDEX = MYGPU_COLOR_INDEX,
    GROAD_ALPHA = MYGPU_ALPHA,
    GROAD_RGB = MYGPU_RGB,
    GROAD_RGBA = MYGPU_RGBA,
    GROAD_LUMINANCE = MYGPU_LUMINANCE,
    GROAD_INTENSITY = MYGPU_INTENSITY,
};

enum groad_texture_env_target {
    GROAD_TEXTURE_ENV = MYGPU_TEXTURE_ENV,
};

enum groad_texture_env_parameter {
    GROAD_TEXTURE_ENV_MODE = MYGPU_TEXTURE_ENV_MODE,
};

enum groad_texture_env_mode {
    GROAD_MODULATE = MYGPU_MODULATE,
    GROAD_DECAL = MYGPU_DECAL,
    GROAD_TEXTURE_ENV_BLEND = MYGPU_TEXTURE_ENV_BLEND,
    GROAD_REPLACE = MYGPU_REPLACE,
};

enum groad_pixel_type {
    GROAD_UNSIGNED_BYTE = MYGPU_UNSIGNED_BYTE,
};

enum groad_texture_parameter {
    GROAD_TEXTURE_MAG_FILTER = MYGPU_TEXTURE_MAG_FILTER,
    GROAD_TEXTURE_MIN_FILTER = MYGPU_TEXTURE_MIN_FILTER,
    GROAD_TEXTURE_WRAP_S = MYGPU_TEXTURE_WRAP_S,
    GROAD_TEXTURE_WRAP_T = MYGPU_TEXTURE_WRAP_T,
};

enum groad_texture_filter {
    GROAD_NEAREST = MYGPU_NEAREST,
    GROAD_LINEAR = MYGPU_LINEAR,
    GROAD_NEAREST_MIPMAP_NEAREST = MYGPU_NEAREST_MIPMAP_NEAREST,
    GROAD_LINEAR_MIPMAP_NEAREST = MYGPU_LINEAR_MIPMAP_NEAREST,
    GROAD_NEAREST_MIPMAP_LINEAR = MYGPU_NEAREST_MIPMAP_LINEAR,
    GROAD_LINEAR_MIPMAP_LINEAR = MYGPU_LINEAR_MIPMAP_LINEAR,
};

enum groad_texture_wrap {
    GROAD_CLAMP = MYGPU_CLAMP,
    GROAD_REPEAT = MYGPU_REPEAT,
    GROAD_CLAMP_TO_EDGE = MYGPU_CLAMP_TO_EDGE,
};

enum groad_pixel_store_parameter {
    GROAD_UNPACK_ROW_LENGTH = MYGPU_UNPACK_ROW_LENGTH,
};

struct groad_context;

typedef struct mygpu_hw_triangle groad_triangle;
typedef struct mygpu_hw_vertex groad_vertex;
typedef struct mygpu_hw_primitive groad_primitive_ref;
typedef struct mygpu_hw_scene groad_scene;

struct groad_context *groad_create_context(int width, int height);
void groad_destroy_context(struct groad_context *ctx);
void groad_bind_framebuffer(struct groad_context *ctx,
                            const struct groad_framebuffer *fb);

void groad_viewport(struct groad_context *ctx, int x, int y,
                    int width, int height);
void groad_clear_color(struct groad_context *ctx,
                       uint8_t r, uint8_t g, uint8_t b);
void groad_clear_buffers(struct groad_context *ctx,
                         bool color, bool depth);
void groad_clear(struct groad_context *ctx);
void groad_matrix_mode(struct groad_context *ctx,
                       enum groad_matrix_mode mode);
void groad_load_identity(struct groad_context *ctx);
void groad_push_matrix(struct groad_context *ctx);
void groad_pop_matrix(struct groad_context *ctx);
void groad_load_matrixf(struct groad_context *ctx, const float values[16]);
void groad_get_floatv(const struct groad_context *ctx,
                      enum groad_matrix_name name, float values[16]);
void groad_scalef(struct groad_context *ctx, float x, float y, float z);
void groad_frustum(struct groad_context *ctx,
                   double left, double right, double bottom, double top,
                   double near_z, double far_z);
void groad_ortho(struct groad_context *ctx,
                 double left, double right, double bottom, double top,
                 double near_z, double far_z);
void groad_perspective(struct groad_context *ctx, float fovy_degrees,
                       float aspect, float near_z, float far_z);
void groad_look_at(struct groad_context *ctx,
                   float eye_x, float eye_y, float eye_z,
                   float center_x, float center_y, float center_z,
                   float up_x, float up_y, float up_z);
void groad_translatef(struct groad_context *ctx, float x, float y, float z);
void groad_rotatef(struct groad_context *ctx, float degrees,
                   float x, float y, float z);
void groad_begin(struct groad_context *ctx, enum groad_primitive prim);
void groad_color4ub(struct groad_context *ctx,
                    uint8_t r, uint8_t g, uint8_t b, uint8_t a);
void groad_enable(struct groad_context *ctx, enum groad_cap cap);
void groad_disable(struct groad_context *ctx, enum groad_cap cap);
void groad_alpha_func(struct groad_context *ctx,
                      enum groad_compare_func func, float reference);
int groad_blend_func(struct groad_context *ctx,
                     enum groad_blend_factor src,
                     enum groad_blend_factor dst);
void groad_depth_func(struct groad_context *ctx,
                      enum groad_compare_func func);
void groad_depth_mask(struct groad_context *ctx, bool enable);
void groad_depth_range(struct groad_context *ctx,
                       double near_value, double far_value);
int groad_tex_envf(struct groad_context *ctx,
                   enum groad_texture_env_target target,
                   enum groad_texture_env_parameter pname,
                   enum groad_texture_env_mode mode);
void groad_tex_coord2f(struct groad_context *ctx, float u, float v);
int groad_gen_textures(struct groad_context *ctx, int count,
                       uint32_t *textures);
int groad_bind_texture(struct groad_context *ctx, enum groad_cap target,
                       uint32_t texture);
int groad_tex_parameterf(struct groad_context *ctx, enum groad_cap target,
                         enum groad_texture_parameter pname, float value);
int groad_pixel_storei(struct groad_context *ctx,
                       enum groad_pixel_store_parameter pname, int value);
int groad_tex_image_2d(struct groad_context *ctx, enum groad_cap target,
                       int level, int internal_format, int width, int height,
                       int border, enum groad_pixel_format format,
                       enum groad_pixel_type type, const void *pixels);
int groad_tex_image_2d_indexed8(
    struct groad_context *ctx, enum groad_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index);
int groad_tex_sub_image_2d(struct groad_context *ctx,
                           enum groad_cap target, int level,
                           int xoffset, int yoffset, int width, int height,
                           enum groad_pixel_format format,
                           enum groad_pixel_type type, const void *pixels);
int groad_generate_mipmap(struct groad_context *ctx,
                          enum groad_cap target);
void groad_vertex3f(struct groad_context *ctx, float x, float y, float z);
void groad_end(struct groad_context *ctx);

void groadViewport(struct groad_context *ctx, int x, int y,
                   int width, int height);
void groadClearColor(struct groad_context *ctx,
                     uint8_t r, uint8_t g, uint8_t b);
void groadClear(struct groad_context *ctx);
void groadMatrixMode(struct groad_context *ctx,
                     enum groad_matrix_mode mode);
void groadLoadIdentity(struct groad_context *ctx);
void groadPushMatrix(struct groad_context *ctx);
void groadPopMatrix(struct groad_context *ctx);
void groadLoadMatrixf(struct groad_context *ctx, const float values[16]);
void groadGetFloatv(const struct groad_context *ctx,
                    enum groad_matrix_name name, float values[16]);
void groadScalef(struct groad_context *ctx, float x, float y, float z);
void groadFrustum(struct groad_context *ctx,
                  double left, double right, double bottom, double top,
                  double near_z, double far_z);
void groadOrtho(struct groad_context *ctx,
                double left, double right, double bottom, double top,
                double near_z, double far_z);
void groadPerspective(struct groad_context *ctx, float fovy_degrees,
                      float aspect, float near_z, float far_z);
void groadLookAt(struct groad_context *ctx,
                 float eye_x, float eye_y, float eye_z,
                 float center_x, float center_y, float center_z,
                 float up_x, float up_y, float up_z);
void groadTranslatef(struct groad_context *ctx, float x, float y, float z);
void groadRotatef(struct groad_context *ctx, float degrees,
                  float x, float y, float z);
void groadBegin(struct groad_context *ctx, enum groad_primitive prim);
void groadColor4ub(struct groad_context *ctx,
                   uint8_t r, uint8_t g, uint8_t b, uint8_t a);
void groadEnable(struct groad_context *ctx, enum groad_cap cap);
void groadDisable(struct groad_context *ctx, enum groad_cap cap);
void groadAlphaFunc(struct groad_context *ctx,
                    enum groad_compare_func func, float reference);
int groadBlendFunc(struct groad_context *ctx,
                   enum groad_blend_factor src,
                   enum groad_blend_factor dst);
void groadDepthFunc(struct groad_context *ctx,
                    enum groad_compare_func func);
void groadDepthMask(struct groad_context *ctx, bool enable);
void groadDepthRange(struct groad_context *ctx,
                     double near_value, double far_value);
int groadTexEnvf(struct groad_context *ctx,
                 enum groad_texture_env_target target,
                 enum groad_texture_env_parameter pname,
                 enum groad_texture_env_mode mode);
void groadTexCoord2f(struct groad_context *ctx, float u, float v);
int groadGenTextures(struct groad_context *ctx, int count,
                     uint32_t *textures);
int groadBindTexture(struct groad_context *ctx, enum groad_cap target,
                     uint32_t texture);
int groadTexParameterf(struct groad_context *ctx, enum groad_cap target,
                       enum groad_texture_parameter pname, float value);
int groadPixelStorei(struct groad_context *ctx,
                     enum groad_pixel_store_parameter pname, int value);
int groadTexImage2D(struct groad_context *ctx, enum groad_cap target,
                    int level, int internal_format, int width, int height,
                    int border, enum groad_pixel_format format,
                    enum groad_pixel_type type, const void *pixels);
int groadTexImage2DIndexed8(
    struct groad_context *ctx, enum groad_cap target,
    int width, int height, int row_stride, const uint8_t *indices,
    const uint8_t *palette_rgba, int transparent_index);
int groadTexSubImage2D(struct groad_context *ctx,
                       enum groad_cap target, int level,
                       int xoffset, int yoffset, int width, int height,
                       enum groad_pixel_format format,
                       enum groad_pixel_type type, const void *pixels);
int groadGenerateMipmap(struct groad_context *ctx,
                        enum groad_cap target);
void groadVertex3f(struct groad_context *ctx, float x, float y, float z);
void groadEnd(struct groad_context *ctx);

void groad_scene_init(groad_scene *scene);
void groad_scene_reset(groad_scene *scene);
void groad_scene_destroy(groad_scene *scene);
int groad_scene_reserve(groad_scene *scene, uint32_t vertex_capacity,
                        uint32_t triangle_capacity);
void groad_sleep_for_frame(int fps,
                           volatile sig_atomic_t *interrupted);

int groad_context_use_software(struct groad_context *ctx,
                               const char *label,
                               bool force_profile);
int groad_context_light_vertex(struct groad_context *ctx,
                               const uint32_t words[GROAD_LIGHT_PACKET_WORDS],
                               uint32_t *argb);
int groad_context_use_fpga(struct groad_context *ctx,
                           const char *label,
                           bool force_profile);
bool groad_context_uses_fpga(const struct groad_context *ctx);
bool groad_context_should_log_info(const struct groad_context *ctx);
void groad_context_begin_frame(struct groad_context *ctx);
int groad_context_begin_window_frame(struct groad_context *ctx,
                                     struct groad_window *window,
                                     struct groad_framebuffer *fb);
/* Acquire a native-size, mapped FPGA target without a window. No draw is
 * submitted. The target is owned by ctx and remains valid until its backend
 * changes or ctx is destroyed. CPU callers allocate their own framebuffer.
 * Requires a successfully selected FPGA backend and native-target capability;
 * unsupported targets fail rather than scaling or using software. */
int groad_context_begin_offscreen_frame(struct groad_context *ctx,
                                        struct groad_framebuffer *fb);
void groad_context_begin_build(struct groad_context *ctx);
void groad_context_end_build(struct groad_context *ctx);
void groad_context_begin_software_draw(struct groad_context *ctx);
void groad_context_end_software_draw(struct groad_context *ctx);
int groad_context_begin_scene(struct groad_context *ctx);
int groad_context_end_scene(struct groad_context *ctx);
/* Read the active scene without ending capture or changing texture indices.
 * A full trace saved after end_scene plus this count identifies a draw prefix. */
int groad_context_captured_draw_count(const struct groad_context *ctx,
                                      uint32_t *draw_count);
/* Save a finalized scene to a new path; never replace an existing capture. */
int groad_context_save_captured_trace(struct groad_context *ctx,
                                      const char *path);
/* Opt-in capture playback on an isolated software pipeline. Preserves the
 * producer's matrices, texture objects, and other live GL state. */
/* Make the current capture visible to a reader without ending the frame.
 * submitted is true only after a hardware render and its fence completed. */
int groad_context_readback_capture(struct groad_context *ctx,
                                   const struct groad_framebuffer *fb,
                                   bool *submitted);
int groad_context_render_captured_reference(struct groad_context *ctx,
                                            const struct groad_framebuffer *fb);
int groad_context_render_scene(struct groad_context *ctx,
                               const groad_scene *scene,
                               const struct groad_framebuffer *fb);
int groad_context_render_captured_scene(struct groad_context *ctx,
                                        const struct groad_framebuffer *fb);
int groad_context_present_scene(struct groad_context *ctx,
                                struct groad_window *window,
                                const groad_scene *scene,
                                const struct groad_framebuffer *fb);
int groad_context_present_captured_scene(
    struct groad_context *ctx, struct groad_window *window,
    const struct groad_framebuffer *fb);
int groad_context_replay_trace(struct groad_context *ctx,
                               struct groad_window *window,
                               const struct groad_trace *trace,
                               const struct groad_framebuffer *fb);
int groad_context_replay_trace_prefix(struct groad_context *ctx,
                                      struct groad_window *window,
                                      const struct groad_trace *trace,
                                      uint32_t draw_limit,
                                      const struct groad_framebuffer *fb);
int groad_context_flush(struct groad_context *ctx);
int groad_context_frame_ready(struct groad_context *ctx,
                              const struct groad_framebuffer *fb);
void groad_context_submit_frame(struct groad_context *ctx,
                                struct groad_window *window);
int groad_context_poll_events(struct groad_context *ctx,
                              struct groad_window *window,
                              unsigned frame_index);
void groad_context_finish_frame(struct groad_context *ctx,
                                unsigned frame_index);
/* Main-thread completion after an asynchronous frame has been submitted to
 * the compositor. FPS and benchmark warmup follow completed frames. */
void groad_context_finish_presented_frame(struct groad_context *ctx,
                                         unsigned frame_index);
/* Total benchmark submission budget, including warmup. Zero is unbounded. */
uint64_t groad_context_submission_limit(const struct groad_context *ctx);
bool groad_context_should_stop(const struct groad_context *ctx);
void groad_context_finish(struct groad_context *ctx, unsigned frame_count);

#endif
