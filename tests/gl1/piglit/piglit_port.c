#define _POSIX_C_SOURCE 200809L
#include "piglit-util-gl.h"
#include "../gl1_test_context.h"

#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

int piglit_width = 150, piglit_height = 150;
static int requested_width, requested_height;
static const char *output_dir;
static unsigned char *frame_rgba;
static bool context_started, submitted, captured, artifacts_written;
static bool fixture_failed;
static const char *fixture_detail = "unspecified fixture error";
static GLenum preceding_errors[32];
static unsigned preceding_error_count;
static unsigned probe_count, failed_probes;
static const float tolerance = 0.01f;

static void fail_fixture(const char *detail)
{
    if (!fixture_failed) {
        fixture_detail = detail;
        fprintf(stderr, "PIGLIT_FIXTURE_ERROR: %s (errno=%d)\n", detail, errno);
    }
    fixture_failed = true;
}

static void cleanup(void)
{
    if (context_started) {
        gl1_test_context_close();
        context_started = false;
    }
    free(frame_rgba);
    frame_rgba = NULL;
}

/* Submission is a fixture boundary, never a replacement for glFlush,
 * glFinish, or glReadPixels. The selected tests finish all drawing before
 * their first probe, so one immutable frame services every original probe. */
static int capture_frame(void)
{
    if (captured) return 0;
    if (fixture_failed) return -1;
    if (!submitted) {
        if (gl1_test_context_submit() != 0) {
            fail_fixture("explicit frame submission failed");
            return -1;
        }
        submitted = true;
    }
    frame_rgba = malloc((size_t)piglit_width * piglit_height * 4);
    if (!frame_rgba) {
        fail_fixture("frame allocation failed");
        return -1;
    }
    /* Save outstanding errors after the test's own assertions, without
     * interpreting them as readback errors or changing the test verdict. */
    GLenum error;
    while ((error = glGetError()) != GL_NO_ERROR) {
        if (preceding_error_count == 32) {
            fail_fixture("could not drain errors before fixture readback");
            return -1;
        }
        preceding_errors[preceding_error_count++] = error;
    }
    /* RGBA8 rows are naturally aligned for every selected window width.
     * No missing PACK_ALIGNMENT implementation is emulated by this port. */
    glReadPixels(0, 0, piglit_width, piglit_height,
                 GL_RGBA, GL_UNSIGNED_BYTE, frame_rgba);
    if (glGetError() != GL_NO_ERROR) {
        fail_fixture("full-frame RGBA readback failed");
        return -1;
    }
    captured = true;
    return 0;
}

static FILE *open_artifact(const char *name)
{
    size_t bytes = strlen(output_dir) + strlen(name) + 2;
    char *path = malloc(bytes);
    if (!path) return NULL;
    snprintf(path, bytes, "%s/%s", output_dir, name);
    /* A repeated invocation must not overwrite earlier evidence. */
    FILE *file = fopen(path, "wx");
    free(path);
    return file;
}

static int save_artifacts(void)
{
    if (artifacts_written) return 0;
    if (capture_frame() != 0) return -1;
    size_t count = (size_t)piglit_width * piglit_height * 4;
    FILE *file = open_artifact("actual.rgba");
    if (!file) goto failed;
    bool bad = fwrite(frame_rgba, 1, count, file) != count;
    if (fclose(file) != 0) bad = true;
    if (bad) goto failed;

    file = open_artifact("actual.ppm");
    if (!file) goto failed;
    bad = fprintf(file, "P6\n%d %d\n255\n", piglit_width, piglit_height) < 0;
    /* PPM is top-down RGB; the lossless companion retains all alpha bytes. */
    for (int y = piglit_height - 1; y >= 0; --y) {
        for (int x = 0; x < piglit_width; ++x) {
            const unsigned char *p = frame_rgba +
                ((size_t)y * piglit_width + x) * 4;
            if (fwrite(p, 1, 3, file) != 3) bad = true;
        }
    }
    if (fclose(file) != 0) bad = true;
    if (bad) goto failed;

    file = open_artifact("actual.json");
    if (!file) goto failed;
    bad = fprintf(file,
        "{\n  \"backend\": \"%s\",\n  \"requested_width\": %d,\n"
        "  \"requested_height\": %d,\n  \"width\": %d,\n  \"height\": %d,\n"
        "  \"raw_file\": \"actual.rgba\",\n  \"raw_format\": \"RGBA8\",\n"
        "  \"raw_origin\": \"bottom-left\",\n  \"raw_stride_bytes\": %d,\n"
        "  \"preview_file\": \"actual.ppm\",\n  \"preview_origin\": \"top-left\",\n"
        "  \"probe_tolerance\": 0.01,\n  \"probes\": %u,\n"
        "  \"failed_probes\": %u,\n  \"explicit_fixture_submit\": true,\n"
        "  \"errors_before_fixture_readback\": [",
        gl1_test_backend(), requested_width, requested_height,
        piglit_width, piglit_height, piglit_width * 4,
        probe_count, failed_probes) < 0;
    for (unsigned i = 0; i < preceding_error_count; ++i)
        if (fprintf(file, "%s%u", i ? ", " : "", preceding_errors[i]) < 0)
            bad = true;
    if (fprintf(file, "]\n}\n") < 0) bad = true;
    if (fclose(file) != 0) bad = true;
    if (bad) goto failed;
    artifacts_written = true;
    return 0;
failed:
    fail_fixture("could not save frame artifacts without overwriting evidence");
    return -1;
}

static _Noreturn void finish(enum piglit_result result)
{
    if (context_started && !fixture_failed) (void)save_artifacts();
    const char *status = result == PIGLIT_PASS ? "pass" :
        result == PIGLIT_SKIP ? "skip" : "fail";
    int code = result == PIGLIT_PASS ? 0 : result == PIGLIT_SKIP ? 77 : 1;
    if (fixture_failed) {
        status = "error";
        code = 2;
    }
    cleanup();
    if (fixture_failed)
        printf("PIGLIT: {\"result\": \"error\", \"detail\": \"%s\"}\n",
               fixture_detail);
    else
        printf("PIGLIT: {\"result\": \"%s\"}\n", status);
    if (fflush(stdout) != 0) code = 2;
    exit(code);
}

_Noreturn void piglit_report_result(enum piglit_result result)
{
    finish(result);
}

void piglit_ortho_projection(int width, int height, GLboolean push)
{
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    if (push) glPushMatrix();
    glOrtho(0, width, 0, height, -1, 1);
    glMatrixMode(GL_MODELVIEW);
    if (push) glPushMatrix();
    glLoadIdentity();
}

void piglit_draw_rect(float x, float y, float width, float height)
{
    /* Port of the upstream helper's rectangle geometry and triangle strip.
     * Immediate mode replaces its vertex-array submission; these tests do
     * not therefore validate glVertexPointer/glDrawArrays support. */
    if (submitted) {
        fail_fixture("drawing after the fixture readback boundary is unsupported");
        return;
    }
    glBegin(GL_TRIANGLE_STRIP);
    glVertex3f(x, y, 0);
    glVertex3f(x + width, y, 0);
    glVertex3f(x, y + height, 0);
    glVertex3f(x + width, y + height, 0);
    glEnd();
}

static int probe_rect(int x, int y, int width, int height,
                       const float *expected, int channels)
{
    ++probe_count;
    if (!expected || x < 0 || y < 0 || width < 0 || height < 0 ||
        x > piglit_width || y > piglit_height ||
        width > piglit_width - x || height > piglit_height - y) {
        fail_fixture("probe rectangle is outside the fixture framebuffer");
        return 0;
    }
    if (capture_frame() != 0) return 0;
    for (int row = y; row < y + height; ++row) {
        for (int col = x; col < x + width; ++col) {
            const unsigned char *p = frame_rgba +
                ((size_t)row * piglit_width + col) * 4;
            for (int c = 0; c < channels; ++c) {
                float actual = p[c] / 255.0f;
                if (!isfinite(expected[c]) || fabsf(actual - expected[c]) > tolerance) {
                    printf("Probe failure at (%d,%d), channel %d: expected %.6f, "
                           "actual %.6f, tolerance %.6f\n",
                           col, row, c, expected[c], actual, tolerance);
                    ++failed_probes;
                    return 0;
                }
            }
        }
    }
    return 1;
}

int piglit_probe_rect_rgb(int x, int y, int width, int height,
                          const float *expected)
{
    return probe_rect(x, y, width, height, expected, 3);
}

int piglit_probe_rect_rgba(int x, int y, int width, int height,
                           const float *expected)
{
    return probe_rect(x, y, width, height, expected, 4);
}

void piglit_present_results(void)
{
    (void)capture_frame();
}

int main(int argc, char **argv)
{
    if (argc != 3 || strcmp(argv[1], "--output") != 0) {
        fprintf(stderr, "Usage: %s --output DIRECTORY\n", argv[0]);
        fail_fixture("an existing output directory is required");
        finish(PIGLIT_FAIL);
    }
    output_dir = argv[2];
    struct stat st;
    if (stat(output_dir, &st) != 0 || !S_ISDIR(st.st_mode)) {
        fail_fixture("output directory does not exist");
        finish(PIGLIT_FAIL);
    }
    struct piglit_gl_test_config config = piglit_get_config();
    if (config.window_width <= 0 || config.window_height <= 0 ||
        config.window_width > 4096 || config.window_height > 4096 ||
        config.supports_gl_compat_version > 11) {
        fail_fixture("unsupported Piglit fixture configuration");
        finish(PIGLIT_FAIL);
    }
    requested_width = config.window_width;
    requested_height = config.window_height;
    /* The existing framebuffer ABI requires a 16-pixel-aligned width.
     * Apply identical effective dimensions to every backend. */
    piglit_width = (requested_width + 15) & ~15;
    piglit_height = requested_height;
    printf("PIGLIT_FIXTURE requested=%dx%d effective=%dx%d backend=%s\n",
           requested_width, requested_height, piglit_width, piglit_height,
           gl1_test_backend());
    if (atexit(cleanup) != 0) {
        fail_fixture("could not register fixture cleanup");
        finish(PIGLIT_FAIL);
    }
    context_started = true;
    if (gl1_test_context_open(piglit_width, piglit_height) != 0) {
        fail_fixture("could not open the selected GL context");
        finish(PIGLIT_FAIL);
    }
    /* Deterministic framebuffer contents for state-only tests; preserve the
     * default clear color and all other GL state. */
    glClear(GL_COLOR_BUFFER_BIT);
    char *test_argv[] = {argv[0], NULL};
    piglit_init(1, test_argv);
    finish(piglit_display());
}
