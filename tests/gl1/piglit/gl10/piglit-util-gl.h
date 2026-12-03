/*
 * Copyright (c) The Piglit project 2007
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * on the rights to use, copy, modify, merge, publish, distribute, sub
 * license, and/or sell copies of the Software, and to permit persons to whom
 * the Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice (including the next
 * paragraph) shall be included in all copies or substantial portions of the
 * Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NON-INFRINGEMENT.  IN NO EVENT SHALL
 * VA LINUX SYSTEM, IBM AND/OR THEIR SUPPLIERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
 * OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
 * USE OR OTHER DEALINGS IN THE SOFTWARE.
 */
/* Compact fixture for the pinned desktop OpenGL 1.0 group. */
#ifndef GROAD_PIGLIT_GL10_H
#define GROAD_PIGLIT_GL10_H
#define GL_GLEXT_PROTOTYPES 1
#include <GL/gl.h>
#include <GL/glext.h>
#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define MIN2(a,b) ((a) < (b) ? (a) : (b))
#define MAX2(a,b) ((a) > (b) ? (a) : (b))
#define CLAMP(x,l,h) MIN2(MAX2((x),(l)),(h))
#define ALIGN(v,a) (((v) + (a) - 1) & ~((a) - 1))
enum piglit_result { PIGLIT_PASS, PIGLIT_FAIL, PIGLIT_SKIP, PIGLIT_WARN };
enum {
    PIGLIT_GL_VISUAL_RGB = 1, PIGLIT_GL_VISUAL_RGBA = 2,
    PIGLIT_GL_VISUAL_DOUBLE = 4, PIGLIT_GL_VISUAL_ACCUM = 8,
    PIGLIT_GL_VISUAL_DEPTH = 16, PIGLIT_GL_VISUAL_STENCIL = 32
};
enum { PIGLIT_HAS_ERRORS, PIGLIT_NO_ERRORS, PIGLIT_UNKNOWN_ERROR_STATUS };
struct piglit_subtest {
    const char *name, *option;
    enum piglit_result (*subtest_func)(void *);
    void *data;
};
struct piglit_gl_test_config {
    int window_width, window_height, window_visual;
    int supports_gl_compat_version, supports_gl_core_version, supports_gl_es_version;
    bool requires_displayed_window;
    int khr_no_error_support;
    const struct piglit_subtest *subtests;
    const char **selected_subtests;
    size_t num_selected_subtests;
};
#define PIGLIT_GL_TEST_CONFIG_BEGIN \
    struct piglit_gl_test_config *piglit_get_config(void) { \
    static struct piglit_gl_test_config config = { .window_width=160, .window_height=160, \
                                               .khr_no_error_support=PIGLIT_UNKNOWN_ERROR_STATUS };
#define PIGLIT_GL_TEST_CONFIG_END return &config; }
struct piglit_gl_test_config *piglit_get_config(void);
extern int piglit_width, piglit_height, piglit_automatic;
extern bool piglit_use_fbo;
extern unsigned int piglit_winsys_fbo;
extern float piglit_tolerance[4];
extern const uint8_t fdo_bitmap[];
extern const unsigned int fdo_bitmap_width, fdo_bitmap_height;
void piglit_init(int argc, char **argv);
enum piglit_result piglit_display(void);
bool piglit_check_gl_error_(GLenum expected, const char *file, unsigned line);
#define piglit_check_gl_error(error) piglit_check_gl_error_((error), __FILE__, __LINE__)
_Noreturn void groad_piglit_unsupported_gl(const char *name);
_Noreturn void groad_piglit_unavailable_fixture(const char *detail);
GLint piglit_build_simple_program(const char *vs_source, const char *fs_source);
GLint piglit_build_simple_program_multiple_shaders(GLenum target1,
						  const char *source1,
						  ...);
GLuint piglit_checkerboard_texture(GLuint tex, unsigned level,
    unsigned width, unsigned height,
    unsigned horiz_square_size, unsigned vert_square_size,
    const float *black, const float *white);
int piglit_compare_pixels(int x, int y, const float *expected, const float *probe,
			 const float *tolerance, int num_components);
bool piglit_compare_pixels_float(const float *color1, const float *color2,
				 const float *tolerance, int components);
GLuint piglit_compile_program(GLenum target, const char* text);
GLuint piglit_compile_shader_text(GLenum target, const char *text);
GLvoid piglit_draw_rect(float x, float y, float w, float h);
GLvoid piglit_draw_rect_tex(float x, float y, float w, float h,
                            float tx, float ty, float tw, float th);
float piglit_float_from_half(unsigned short val);
void piglit_frustum_projection(GLboolean push, double l, double r, double b,
			       double t, double n, double f);
void piglit_gen_ortho_projection(double left, double right, double bottom,
				 double top, double near_val, double far_val,
				 GLboolean push);
const char *piglit_get_gl_enum_name(GLenum param);
int piglit_get_gl_version(void);
unsigned short piglit_half_from_float(float val);
bool piglit_is_extension_supported(const char *name);
GLint piglit_link_simple_program(GLint vs, GLint fs);
void piglit_merge_result(enum piglit_result *all, enum piglit_result subtest);
unsigned piglit_num_components(GLenum format);
void piglit_ortho_projection(int w, int h, GLboolean push);
void piglit_present_results(void);
int piglit_probe_image_rgba(int x, int y, int w, int h, const float *image);
int piglit_probe_image_ubyte(int x, int y, int w, int h, GLenum format,
			     const GLubyte *image);
int piglit_probe_pixel_rgb(int x, int y, const float* expected);
int piglit_probe_pixel_rgba(int x, int y, const float* expected);
int piglit_probe_pixel_rgba_silent(int x, int y, const float* expected, float *out_probe);
int piglit_probe_rect_halves_equal_rgba(int x, int y, int w, int h);
int piglit_probe_rect_rgb(int x, int y, int w, int h, const float* expected);
int piglit_probe_rect_rgb_silent(int x, int y, int w, int h, const float *expected);
int piglit_probe_rect_rgba(int x, int y, int w, int h, const float* expected);
bool piglit_probe_rect_two_rgb(int x, int y, int w, int h,
			       const float *expected1,
			       const float *expected2);
int piglit_probe_rects_equal(int x1, int y1, int x2, int y2,
			int w, int h, GLenum format);
void
piglit_register_subtests(const char *names[]);
_Noreturn void piglit_report_result(enum piglit_result result);
void piglit_report_subtest_result(enum piglit_result result,
				  const char *format, ...);
extern void piglit_require_GLSL_version(int version);
void piglit_require_extension(const char *name);
void piglit_require_gl_version(int required_version_times_10);
enum piglit_result
piglit_run_selected_subtests(const struct piglit_subtest *all_subtests,
			     const char **selected_subtests,
			     size_t num_selected_subtests,
			     enum piglit_result previous_result);
void piglit_set_tolerance_for_bits(int rbits, int gbits, int bbits, int abits);
void piglit_swap_buffers(void);
#endif
