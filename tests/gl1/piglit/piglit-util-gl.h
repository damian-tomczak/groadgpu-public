/* Minimal test-fixture port, not an implementation of the Piglit framework. */
#ifndef GROAD_PIGLIT_UTIL_GL_H
#define GROAD_PIGLIT_UTIL_GL_H

#include <GL/gl.h>
#include <stdbool.h>
#include <stdio.h>

enum piglit_result { PIGLIT_PASS, PIGLIT_FAIL, PIGLIT_SKIP };
enum {
    PIGLIT_GL_VISUAL_RGB = 1,
    PIGLIT_GL_VISUAL_RGBA = 2,
    PIGLIT_GL_VISUAL_DOUBLE = 4,
    PIGLIT_HAS_ERRORS = 0,
    PIGLIT_NO_ERRORS = 1,
};

struct piglit_gl_test_config {
    int supports_gl_compat_version;
    int window_width, window_height;
    unsigned window_visual;
    int khr_no_error_support;
};

#define PIGLIT_GL_TEST_CONFIG_BEGIN \
    struct piglit_gl_test_config piglit_get_config(void) { \
        struct piglit_gl_test_config config = { \
            .supports_gl_compat_version = 10, \
            .window_width = 150, .window_height = 150, \
            .window_visual = PIGLIT_GL_VISUAL_RGB, \
            .khr_no_error_support = PIGLIT_HAS_ERRORS, \
        };
#define PIGLIT_GL_TEST_CONFIG_END return config; }

extern int piglit_width, piglit_height;
struct piglit_gl_test_config piglit_get_config(void);
void piglit_init(int argc, char **argv);
enum piglit_result piglit_display(void);
_Noreturn void piglit_report_result(enum piglit_result result);
void piglit_ortho_projection(int width, int height, GLboolean push);
void piglit_draw_rect(float x, float y, float width, float height);
void piglit_present_results(void);
int piglit_probe_rect_rgb(int x, int y, int width, int height,
                          const float *expected);
int piglit_probe_rect_rgba(int x, int y, int width, int height,
                           const float *expected);
#endif
