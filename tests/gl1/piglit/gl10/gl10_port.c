/* Host-side Piglit lifecycle for the KU5P offscreen GL adapter. */
#include "piglit-util-gl.h"
#include "../../gl1_test_context.h"
#include "groad_gl1_compat.h"
#include "../../../../third_party/dma_ip_drivers/XDMA/linux-kernel/xdma/groad_raster_caps.h"

#include <dlfcn.h>
#include <errno.h>
#include <inttypes.h>
#include <stdarg.h>
#include <sys/stat.h>

int piglit_width, piglit_height, piglit_automatic = 1;
bool piglit_use_fbo;
unsigned int piglit_winsys_fbo;
float piglit_tolerance[4] = { 0.01f, 0.01f, 0.01f, 0.01f };
static const char *missing_visual;
static const char *const status[] = {"pass", "fail", "skip", "warn"};

static _Noreturn void infrastructure_error(const char *detail)
{
    fprintf(stderr, "PIGLIT_FIXTURE_ERROR: %s (errno=%d)\n", detail, errno);
    puts("PIGLIT: {\"result\":\"error\"}");
    exit(2);
}

static void verify_gl_provider(void)
{
    Dl_info gl, adapter, umd;
    if (!dladdr(dlsym(RTLD_DEFAULT, "glGetString"), &gl) ||
        !dladdr(dlsym(RTLD_DEFAULT, "groad_gl1_attach_test_framebuffer"), &adapter) ||
        !dladdr(dlsym(RTLD_DEFAULT, "groad_context_use_fpga"), &umd) ||
        gl.dli_fbase != adapter.dli_fbase || gl.dli_fbase == umd.dli_fbase) {
        infrastructure_error("GL functions must be supplied by the shared GROAD GL1 adapter");
    }
    printf("GROAD_PIGLIT_LIBS adapter=%s umd=%s\n", adapter.dli_fname, umd.dli_fname);
}

_Noreturn void groad_piglit_unsupported_gl(const char *name)
{
    fprintf(stderr, "GROAD_UNSUPPORTED: %s\n", name);
    piglit_report_result(PIGLIT_SKIP);
}

_Noreturn void groad_piglit_unavailable_fixture(const char *detail)
{
    fprintf(stderr, "GROAD_FIXTURE_UNSUPPORTED: %s\n", detail);
    piglit_report_result(PIGLIT_SKIP);
}

_Noreturn void piglit_report_result(enum piglit_result r)
{
    if (r != PIGLIT_SKIP && missing_visual) {
        /* Execute the original callbacks for useful first-missing-call
         * diagnostics, without certifying a verdict on a different visual. */
        printf("GROAD_UPSTREAM_VERDICT_ON_OTHER_VISUAL %s\n", status[r]);
        groad_piglit_unavailable_fixture(missing_visual);
    }
    if (r == PIGLIT_PASS)
        glFinish();
    printf("GROAD_PIGLIT_FENCES completed=%" PRIu64 "\n",
           groad_gl1_test_completed_submissions());
    printf("PIGLIT: {\"result\":\"%s\"}\n", status[r]);
    exit(r == PIGLIT_PASS ? 0 : r == PIGLIT_SKIP ? 77 : 1);
}

void piglit_report_subtest_result(enum piglit_result r, const char *fmt, ...)
{
    va_list args;
    va_start(args, fmt);
    fputs("PIGLIT_SUBTEST ", stdout);
    vprintf(fmt, args);
    va_end(args);
    printf(" %s\n", status[r]);
}

void piglit_register_subtests(const char *names[])
{
    for (size_t i = 0; names[i]; i++)
        printf("PIGLIT_SUBTEST_REGISTER %s\n", names[i]);
}

enum piglit_result piglit_run_selected_subtests(const struct piglit_subtest *subs,
    const char **selected, size_t count, enum piglit_result result)
{
    if (count || selected)
        groad_piglit_unavailable_fixture("subtest selection (profile requests the complete binary)");
    for (const struct piglit_subtest *s = subs; s->name; ++s) {
        enum piglit_result sub = s->subtest_func(s->data);
        piglit_report_subtest_result(sub, "%s", s->name);
        piglit_merge_result(&result, sub);
    }
    return result;
}

int piglit_get_gl_version(void)
{
    const char *v = (const char *)glGetString(GL_VERSION);
    int major, minor;
    if (!v || sscanf(v, "%d.%d", &major, &minor) != 2)
        infrastructure_error("could not read the adapter GL version");
    return 10 * major + minor;
}

void piglit_require_gl_version(int required)
{
    if (piglit_get_gl_version() < required) {
        printf("Requires OpenGL %d.%d\n", required / 10, required % 10);
        piglit_report_result(PIGLIT_SKIP);
    }
}

void piglit_require_GLSL_version(int required)
{
    if (piglit_get_gl_version() < 20 &&
        !piglit_is_extension_supported("GL_ARB_shading_language_100")) {
        printf("Requires GLSL %d.%02d\n", required / 100, required % 100);
        piglit_report_result(PIGLIT_SKIP);
    }
    const char *v = (const char *)glGetString(GL_SHADING_LANGUAGE_VERSION);
    int major, minor;
    if (!v || sscanf(v, "%d.%d", &major, &minor) != 2 ||
        100 * major + minor < required)
        piglit_report_result(PIGLIT_SKIP);
}

bool piglit_is_extension_supported(const char *name)
{
    const char *ext = (const char *)glGetString(GL_EXTENSIONS);
    size_t len = strlen(name);
    if (!ext || !len || strchr(name, ' '))
        return false;
    for (const char *p = ext; (p = strstr(p, name)) != NULL; p += len) {
        if ((p == ext || p[-1] == ' ') && (p[len] == ' ' || p[len] == '\0'))
            return true;
    }
    return false;
}

void piglit_require_extension(const char *name)
{
    if (!piglit_is_extension_supported(name)) {
        printf("Requires extension %s\n", name);
        piglit_report_result(PIGLIT_SKIP);
    }
}

const char *piglit_get_gl_enum_name(GLenum value)
{
    static char strings[4][24];
    static unsigned slot;
    char *name = strings[slot++ % ARRAY_SIZE(strings)];
    snprintf(name, sizeof(strings[0]), "0x%x", value);
    return name;
}

bool piglit_check_gl_error_(GLenum expected, const char *file, unsigned line)
{
    GLenum actual = glGetError();
    if (actual == expected)
        return true;
    printf("Unexpected GL error: 0x%x; expected 0x%x (%s:%u)\n", actual, expected, file, line);
    return false;
}

void piglit_swap_buffers(void)
{
    groad_piglit_unavailable_fixture("front/back window-system buffer swap");
}

void piglit_present_results(void)
{
    /* The headless drawable has no window to swap. Finish the requested
     * preview using the same GL entry point as the application. */
    glFinish();
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    struct stat info;
    if (argc == 2 && !strcmp(argv[1], "-auto")) {
        /* Pure stdout mode used by normal Piglit automation. */
    } else if (argc != 3 || strcmp(argv[1], "--output") ||
               stat(argv[2], &info) || !S_ISDIR(info.st_mode)) {
        infrastructure_error("expected --output DIRECTORY or -auto");
    }
    verify_gl_provider();
    struct piglit_gl_test_config *cfg = piglit_get_config();
    piglit_width = cfg->window_width;
    piglit_height = cfg->window_height;
    if (piglit_width <= 0 || piglit_height <= 0 || piglit_width > 4096 || piglit_height > 4096)
        infrastructure_error("invalid framebuffer dimensions");
    int padded_width = (piglit_width + 15) & ~15;
    printf("PIGLIT_FIXTURE requested=%dx%d storage=%dx%d\n", piglit_width, piglit_height,
           padded_width, piglit_height);
    bool oversized = (unsigned)padded_width > GROAD_NATIVE_TARGET_WIDTH ||
                     (unsigned)piglit_height > GROAD_NATIVE_TARGET_HEIGHT;
    /* Still authenticate the physical backend for an unsupported draw size. */
    if (atexit(gl1_test_context_close) ||
        gl1_test_context_open(oversized ? 160 : padded_width, oversized ? 160 : piglit_height))
        infrastructure_error("could not open KU5P context");
    if (strcmp(gl1_test_backend(), "fpga") != 0)
        infrastructure_error("the selected backend is not KU5P");
    if (oversized) {
        char detail[128];
        snprintf(detail, sizeof(detail), "requested %dx%d exceeds native KU5P %ux%u",
                 piglit_width, piglit_height, GROAD_NATIVE_TARGET_WIDTH, GROAD_NATIVE_TARGET_HEIGHT);
        groad_piglit_unavailable_fixture(detail);
    }
    glViewport(0, 0, piglit_width, piglit_height);
    piglit_require_gl_version(cfg->supports_gl_compat_version);
    if (cfg->requires_displayed_window)
        groad_piglit_unavailable_fixture("test requires a displayed window with front and back buffers");
    if (cfg->window_visual & PIGLIT_GL_VISUAL_STENCIL)
        missing_visual = "requested stencil attachment unavailable on the offscreen target";
    else if (cfg->window_visual & PIGLIT_GL_VISUAL_ACCUM)
        missing_visual = "requested accumulation attachment unavailable on the offscreen target";
    else if (cfg->window_visual & PIGLIT_GL_VISUAL_RGBA)
        missing_visual = "requested destination alpha unavailable on the XRGB8888 target";
    if (missing_visual)
        printf("GROAD_VISUAL_LIMIT %s\n", missing_visual);
    char *test_argv[] = {argv[0], NULL};
    puts("GROAD_PIGLIT_BODY piglit_init");
    piglit_init(1, test_argv);
    puts("GROAD_PIGLIT_BODY piglit_display");
    piglit_report_result(piglit_display());
}
