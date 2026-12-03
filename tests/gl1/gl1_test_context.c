#define _POSIX_C_SOURCE 200809L
#include "gl1_test_context.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef GL1_TEST_BACKEND
#error Select GL1_TEST_BACKEND: 0=GROAD CPU, 1=GROAD FPGA, 2=Mesa reference
#endif
#if GL1_TEST_BACKEND == 2
#include <EGL/egl.h>
#include <EGL/eglext.h>
static EGLDisplay display = EGL_NO_DISPLAY;
static EGLContext context = EGL_NO_CONTEXT;
static EGLSurface surface = EGL_NO_SURFACE;
#else
#include "groad_umd.h"
#include "groad_gl1_compat.h"
static struct groad_context *context;
static struct groad_framebuffer fb;
static bool owned_pixels;
#endif
const char *gl1_test_backend(void)
{
#if GL1_TEST_BACKEND == 2
    return "mesa";
#elif GL1_TEST_BACKEND == 1
    return "fpga";
#else
    return "software";
#endif
}
int gl1_test_context_open(int width, int height)
{
#if GL1_TEST_BACKEND == 2
    /* Force a CPU reference, isolated from the GROAD driver. */
    setenv("LIBGL_ALWAYS_SOFTWARE", "1", 1);
    setenv("GALLIUM_DRIVER", "llvmpipe", 1);
    PFNEGLGETPLATFORMDISPLAYEXTPROC get_display =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    if (!get_display) return -1;
    display = get_display(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    EGLint major, minor, count;
    EGLConfig config;
    EGLint attrs[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_DEPTH_SIZE, 24, EGL_NONE};
    EGLint size[] = {EGL_WIDTH, width, EGL_HEIGHT, height, EGL_NONE};
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor) ||
        !eglBindAPI(EGL_OPENGL_API) ||
        !eglChooseConfig(display, attrs, &config, 1, &count) || count < 1)
        return -1;
    surface = eglCreatePbufferSurface(display, config, size);
    context = eglCreateContext(display, config, EGL_NO_CONTEXT, NULL);
    if (surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT ||
        !eglMakeCurrent(display, surface, surface, context)) return -1;
    const char *renderer = (const char *)glGetString(GL_RENDERER);
    if (!renderer || !strstr(renderer, "llvmpipe")) {
        fprintf(stderr, "Reference must be llvmpipe, got %s\n", renderer ? renderer : "null");
        return -1;
    }
#else
    context = groad_create_context(width, height);
    if (!context) return -1;
#if GL1_TEST_BACKEND == 1
    if (groad_context_use_fpga(context, "gl1-test", false) != 0 ||
        groad_context_begin_offscreen_frame(context, &fb) != 0) return -1;
#else
    if (groad_context_use_software(context, "gl1-test", false) != 0) return -1;
    fb.width = width; fb.height = height; fb.stride = width * 4;
    fb.pixels = calloc((size_t)width * height, 4);
    if (!fb.pixels) return -1;
    owned_pixels = true;
#endif
    if (groad_gl1_attach_test_framebuffer(context, &fb) != 0 ||
        groad_gl1_begin_test_frame() != 0) return -1;
#endif
    printf("GL1_CONTEXT backend=%s vendor=%s renderer=%s version=%s\n",
        gl1_test_backend(), glGetString(GL_VENDOR), glGetString(GL_RENDERER), glGetString(GL_VERSION));
    return 0;
}
int gl1_test_context_submit(void)
{
#if GL1_TEST_BACKEND == 2
    glFinish();
    return 0;
#else
    return groad_gl1_execute_test_frame();
#endif
}
void gl1_test_context_close(void)
{
#if GL1_TEST_BACKEND == 2
    if (display != EGL_NO_DISPLAY) {
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
        eglTerminate(display);
    }
#else
    groad_gl1_drop_test_frame();
    groad_gl1_detach();
    if (context) groad_destroy_context(context);
    if (owned_pixels) free(fb.pixels);
#endif
}
int gl1_test_write_ppm(const char *path, int width, int height, const unsigned char *rgb)
{
    FILE *file = fopen(path, "wbx");
    if (!file) return -1;
    int failed = fprintf(file, "P6\n%d %d\n255\n", width, height) < 0;
    for (int y = height - 1; y >= 0; --y)
        if (fwrite(rgb + (size_t)y * width * 3, 3, width, file) != (size_t)width) failed = 1;
    if (fclose(file) != 0) failed = 1;
    return failed ? -1 : 0;
}
