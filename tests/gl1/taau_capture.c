#define _POSIX_C_SOURCE 200809L
#include "groad_gl1_compat.h"
#include "groad_umd.h"
#include <GL/gl.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { W = 32, H = 32, FRAMES = 4 };
static uint32_t baseline[FRAMES][W * H];

static float float_from_bits(uint32_t bits)
{
    float value;
    volatile uint32_t opaque_bits = bits;
    uint32_t loaded = opaque_bits;
    memcpy(&value, &loaded, sizeof value);
    return value;
}

static double double_from_bits(uint64_t bits)
{
    double value;
    volatile uint64_t opaque_bits = bits;
    uint64_t loaded = opaque_bits;
    memcpy(&value, &loaded, sizeof value);
    return value;
}

static void draw_frame(unsigned frame, int invalid_case)
{
    float origin[3] = {(float)frame, 0, 0}, angles[3] = {0, 0, 0};
    float fov_x = 90, fov_y = 90, modelview[16], projection[16];
    double time = frame / 60.0;
    glViewport(0, 0, W, H);
    glDisable(GL_BLEND);
    glDisable(GL_ALPHA_TEST);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_CULL_FACE);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glFrustum(-4, 4, -4, 4, 4, 6144);
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glGetFloatv(GL_MODELVIEW_MATRIX, modelview);
    glGetFloatv(GL_PROJECTION_MATRIX, projection);
    if (invalid_case >= 0) {
        /* Construct exceptional values as raw bits: this regression itself is
         * compiled with Quake's -ffast-math, so nan()/isfinite() are unsuitable. */
        unsigned field = (unsigned)invalid_case / 2;
        float invalid = float_from_bits(invalid_case & 1 ?
            UINT32_C(0x7fc00001) : UINT32_C(0xff800000));
        if (field < 3) origin[field] = invalid;
        else if (field < 6) angles[field - 3] = invalid;
        else if (field == 6) fov_x = invalid;
        else if (field == 7) fov_y = invalid;
        else if (field == 8)
            time = double_from_bits(invalid_case & 1 ?
                UINT64_C(0x7ff8000000000001) : UINT64_C(0xfff0000000000000));
        else {
            float matrix[16];
            bool is_projection = field >= 25;
            memcpy(matrix, is_projection ? projection : modelview, sizeof matrix);
            matrix[field - (is_projection ? 25 : 9)] = invalid;
            glMatrixMode(is_projection ? GL_PROJECTION : GL_MODELVIEW);
            glLoadMatrixf(matrix);
        }
    }
    groad_gl1_taau_view(origin, angles, fov_x, fov_y, time, false, false);
    /* Invalid camera metadata must not contaminate the actual test geometry. */
    glMatrixMode(GL_PROJECTION);
    glLoadMatrixf(projection);
    glMatrixMode(GL_MODELVIEW);
    glLoadMatrixf(modelview);
    glEnable(GL_TEXTURE_2D);
    glColor3f(1, 1, 1);
    glBegin(GL_QUADS);
    glTexCoord2f(0, 0); glVertex3f(-4, -4, -8);
    glTexCoord2f(1, 0); glVertex3f(4, -4, -8);
    glTexCoord2f(1, 1); glVertex3f(4, 4, -8);
    glTexCoord2f(0, 1); glVertex3f(-4, 4, -8);
    glEnd();
    assert(groad_gl1_taau_pre_hud() == 0);
    glDisable(GL_TEXTURE_2D);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glOrtho(0, W, 0, H, -1, 1);
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glColor3f(0, 0, 1);
    glBegin(GL_QUADS);
    glVertex2f(0, 0); glVertex2f(8, 0);
    glVertex2f(8, 8); glVertex2f(0, 8);
    glEnd();
}

static void run_frames(const char *directory)
{
    uint32_t pixels[W * H] = {0};
    struct groad_framebuffer fb = {.pixels = pixels, .stride = W * 4,
                                    .width = W, .height = H};
    struct groad_context *ctx = groad_create_context(W, H);
    assert(ctx && groad_context_use_software(ctx, "capture-test", false) == 0);
    if (directory) {
        assert(setenv("GROAD_TAAU_CAPTURE_DIR", directory, 1) == 0);
        assert(setenv("GROAD_TAAU_CAPTURE_FRAMES", "2", 1) == 0);
        assert(setenv("GROAD_TAAU_CAPTURE_SKIP", "1", 1) == 0);
    } else {
        unsetenv("GROAD_TAAU_CAPTURE_DIR");
    }
    assert(groad_gl1_attach_test_framebuffer(ctx, &fb) == 0);
    /* Upload once. Captured replay must not destroy this live GL texture. */
    GLuint texture;
    unsigned char green[] = {0, 255, 0, 255};
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, green);
    glTexParameterf(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameterf(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    for (unsigned frame = 0; frame < FRAMES; ++frame) {
        float before[16], after[16];
        assert(groad_gl1_begin_test_frame() == 0);
        glBindTexture(GL_TEXTURE_2D, texture);
        draw_frame(frame, -1);
        glGetFloatv(GL_PROJECTION_MATRIX, before);
        assert(glGetError() == GL_NO_ERROR);
        assert(groad_gl1_execute_test_frame() == 0);
        glGetFloatv(GL_PROJECTION_MATRIX, after);
        assert(memcmp(before, after, sizeof before) == 0);
        assert(pixels[16 * W + 16] == 0xff00ff00);
        if (directory)
            assert(memcmp(baseline[frame], pixels, sizeof pixels) == 0);
        else
            memcpy(baseline[frame], pixels, sizeof pixels);
    }
    groad_gl1_detach();
    if (directory) {
        /* Explicit opt-in must never replace even an existing empty folder. */
        assert(groad_gl1_attach_test_framebuffer(ctx, &fb) == -1);
        assert(errno == EEXIST);
        groad_gl1_detach();
    }
    groad_destroy_context(ctx);
}

static void run_invalid_frames(const char *directory)
{
    enum { INVALID_CASES = 82 };
    uint32_t pixels[W * H] = {0};
    struct groad_framebuffer fb = {.pixels = pixels, .stride = W * 4,
                                    .width = W, .height = H};
    struct groad_context *ctx = groad_create_context(W, H);
    assert(ctx && groad_context_use_software(ctx, "capture-invalid-test", false) == 0);
    assert(setenv("GROAD_TAAU_CAPTURE_DIR", directory, 1) == 0);
    assert(setenv("GROAD_TAAU_CAPTURE_FRAMES", "3", 1) == 0);
    assert(setenv("GROAD_TAAU_CAPTURE_SKIP", "0", 1) == 0);
    assert(groad_gl1_attach_test_framebuffer(ctx, &fb) == 0);
    /* Valid -> NaN/Inf in every camera scalar -> valid -> valid -> limit reached.
     * This checks rejection and previous-camera invalidation/recovery. */
    for (unsigned frame = 0; frame < INVALID_CASES + 4; ++frame) {
        int invalid_case = frame >= 1 && frame <= INVALID_CASES ? (int)frame - 1 : -1;
        assert(groad_gl1_begin_test_frame() == 0);
        draw_frame(frame, invalid_case);
        assert(glGetError() == GL_NO_ERROR);
        assert(groad_gl1_execute_test_frame() == 0);
    }
    groad_gl1_detach();
    groad_destroy_context(ctx);
}

static void verify_trace(const char *directory)
{
    char path[4096];
    struct groad_trace *trace;
    struct groad_trace_info info;
    groad_scene prefix;
    uint32_t full_pixels[W * H], prefix_pixels[W * H];
    struct groad_framebuffer fb = {.pixels = full_pixels, .stride = W * 4,
                                    .width = W, .height = H};
    struct groad_context *ctx = groad_create_context(W, H);
    assert(ctx);
    snprintf(path, sizeof path, "%s/frame-000000.gtrace", directory);
    assert(groad_trace_load(path, &trace) == 0);
    assert(groad_trace_get_info(trace, &info) == 0);
    assert(info.width == W && info.height == H && info.draw_count == 2);
    assert(groad_context_render_scene(ctx, groad_trace_get_scene(trace), &fb) == 0);
    assert(memcmp(full_pixels, baseline[1], sizeof full_pixels) == 0);
    assert(groad_trace_get_scene_prefix(trace, 1, &prefix) == 0);
    fb.pixels = prefix_pixels;
    assert(groad_context_render_scene(ctx, &prefix, &fb) == 0);
    assert(memcmp(full_pixels, prefix_pixels, sizeof full_pixels) != 0);
    assert(prefix_pixels[16 * W + 16] == 0xff00ff00);
    /* Existing trace save API refuses overwrite and leaves the payload intact. */
    errno = 0;
    assert(groad_context_save_captured_trace(ctx, path) == -1 && errno == EEXIST);
    struct groad_trace *again;
    struct groad_trace_info again_info;
    assert(groad_trace_load(path, &again) == 0);
    assert(groad_trace_get_info(again, &again_info) == 0);
    assert(info.body_hash == again_info.body_hash);
    groad_trace_destroy(again);
    groad_trace_destroy(trace);
    groad_destroy_context(ctx);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    run_frames(NULL);
    run_frames(argv[1]);
    verify_trace(argv[1]);
    char invalid_directory[4096];
    assert(snprintf(invalid_directory, sizeof invalid_directory, "%s-invalid", argv[1]) > 0);
    run_invalid_frames(invalid_directory);
    puts("TAAU capture: full-frame equivalence, prefix separation, persistent GL state, and no-overwrite passed.");
    return 0;
}
