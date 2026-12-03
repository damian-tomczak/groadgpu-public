#define _POSIX_C_SOURCE 200809L
#include "gl1_test_context.h"

#include <dlfcn.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define W 128
#define H 128
#define TOLERANCE 2

static unsigned char actual[W * H * 3];
static unsigned char expected[W * H * 3];
static const char *output;
static char detail[256];

static int error_is(GLenum want)
{
    GLenum got = glGetError();

    snprintf(detail, sizeof detail, "GL error expected=0x%x actual=0x%x",
             want, got);
    return got == want ? 0 : 1;
}

static void fill(unsigned r, unsigned g, unsigned b)
{
    for (int i = 0; i < W * H; ++i) {
        expected[i * 3] = r;
        expected[i * 3 + 1] = g;
        expected[i * 3 + 2] = b;
    }
}

static void init_image(void)
{
    glViewport(0, 0, W, H);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glDisable(GL_TEXTURE_2D);
    glDisable(GL_BLEND);
    glDisable(GL_ALPHA_TEST);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_CULL_FACE);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    fill(0, 0, 0);
}

static void quad(float z, float r, float g, float b, float a)
{
    glColor4f(r, g, b, a);
    glBegin(GL_QUADS);
    glTexCoord2f(0.25f, 0.25f);
    glVertex3f(-1, -1, z);
    glVertex3f(1, -1, z);
    glVertex3f(1, 1, z);
    glVertex3f(-1, 1, z);
    glEnd();
}

static int image_result(int submit)
{
    GLenum draw_error = glGetError();

    if (submit && gl1_test_context_submit() != 0) {
        snprintf(detail, sizeof detail, "submit failed errno=%d", errno);
        return 2;
    }

    glReadPixels(0, 0, W, H, GL_RGB, GL_UNSIGNED_BYTE, actual);
    GLenum read_error = glGetError();
    char path[4096];
    int path_length = snprintf(path, sizeof path, "%s/actual.ppm", output);

    if (path_length < 0 || (size_t)path_length >= sizeof path) {
        snprintf(detail, sizeof detail, "actual.ppm output path is too long");
        return 2;
    }
    /* The fixture writer creates each artifact exclusively, never truncating
     * a previous capture if the output already contains that name. */
    if (gl1_test_write_ppm(path, W, H, actual) != 0) {
        snprintf(detail, sizeof detail, "Writing actual.ppm failed errno=%d", errno);
        return 2;
    }

    path_length = snprintf(path, sizeof path, "%s/expected.ppm", output);
    if (path_length < 0 || (size_t)path_length >= sizeof path) {
        snprintf(detail, sizeof detail, "expected.ppm output path is too long");
        return 2;
    }
    if (gl1_test_write_ppm(path, W, H, expected) != 0) {
        snprintf(detail, sizeof detail, "Writing expected.ppm failed errno=%d", errno);
        return 2;
    }

    unsigned differences = 0;
    unsigned max_delta = 0;

    for (int i = 0; i < W * H; ++i) {
        int differs = 0;

        for (int c = 0; c < 3; ++c) {
            unsigned delta = abs((int)actual[3 * i + c] -
                                 (int)expected[3 * i + c]);

            if (delta > max_delta) {
                max_delta = delta;
            }
            if (delta > TOLERANCE) {
                differs = 1;
            }
        }
        differences += differs;
    }

    snprintf(detail, sizeof detail,
             "whole-frame RGB: pixels=%d differing=%u max_delta=%u tolerance=%d "
             "draw_error=0x%x read_error=0x%x",
             W * H, differences, max_delta, TOLERANCE, draw_error, read_error);
    return differences || draw_error || read_error ? 1 : 0;
}

static int clear_test(void)
{
    init_image();
    glClearColor(0.25f, 0.5f, 0.75f, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    fill(64, 128, 191);
    return image_result(1);
}

static int color_test(void)
{
    init_image();
    quad(0, 0.25f, 0.5f, 0.75f, 1);
    fill(64, 128, 191);
    return image_result(1);
}

/* Each case starts with a fresh GL context. These constants make the
 * expected intensities independent of the renderer's lighting algorithm. */
static const GLfloat black[4] = {0, 0, 0, 1};
static const GLfloat white[4] = {1, 1, 1, 1};

static void white_directional_light(void)
{
    glLightModelfv(GL_LIGHT_MODEL_AMBIENT, black);
    glEnable(GL_LIGHTING);
    glEnable(GL_LIGHT0);
    glMaterialfv(GL_FRONT_AND_BACK, GL_DIFFUSE, white);
}

static int lighting_components(void)
{
    init_image();
    glEnable(GL_LIGHTING);
    glEnable(GL_LIGHT0);
    glEnable(GL_LIGHT1);
    glLightModelfv(GL_LIGHT_MODEL_AMBIENT, (GLfloat[]){0.5f, 0, 0, 1});
    glMaterialfv(GL_FRONT, GL_AMBIENT, (GLfloat[]){0.5f, 0, 0, 1});
    glMaterialfv(GL_FRONT, GL_DIFFUSE, (GLfloat[]){0, 0.5f, 0, 0.75f});
    glMaterialfv(GL_FRONT, GL_SPECULAR, (GLfloat[]){0, 0, 0.5f, 0});
    glMaterialf(GL_FRONT, GL_SHININESS, 32);
    glMaterialfv(GL_FRONT, GL_EMISSION, (GLfloat[]){0.25f, 0, 0, 0});
    glLightfv(GL_LIGHT0, GL_DIFFUSE, (GLfloat[]){0, 0.5f, 0, 1});
    glLightfv(GL_LIGHT0, GL_SPECULAR, black);
    glLightfv(GL_LIGHT1, GL_SPECULAR, (GLfloat[]){0, 0, 0.5f, 1});
    glEnable(GL_ALPHA_TEST);
    glAlphaFunc(GL_GREATER, 0.5f);
    /* Current color and its zero alpha are ignored. The diffuse material
     * supplies alpha, while ambient + emission contribute 0.5 red. */
    quad(0, 1, 0, 0, 0);
    fill(128, 64, 64);
    return image_result(1);
}

static int lighting_eye_normal(void)
{
    init_image();
    white_directional_light();
    glEnable(GL_NORMALIZE);
    /* Translation must not act on a directional light; its direction is
     * captured now, independently of the matrix used to submit vertices. */
    glPushMatrix();
    glTranslatef(1, 2, 3);
    glRotatef(90, 0, 1, 0);
    glLightfv(GL_LIGHT0, GL_POSITION, (GLfloat[]){0, 0, 1, 0});
    glPopMatrix();
    glScalef(1, 1, 2);
    glNormal3f(0.5f, 0, 1);
    glViewport(0, 0, W / 2, H);
    quad(0, 0, 0, 0, 1);
    glDisable(GL_NORMALIZE);
    glViewport(W / 2, 0, W / 2, H);
    quad(0, 0, 0, 0, 1);
    /* Inverse transpose produces (0.5,0,0.5), L=(1,0,0).
     * Left: normalized dot 1/sqrt(2). Right: unnormalized dot 0.5. */
    fill(128, 128, 128);
    for (int y = 0; y < H; ++y)
        memset(&expected[3 * y * W], 180, 3 * (W / 2));
    return image_result(1);
}

static int lighting_spot(void)
{
    init_image();
    white_directional_light();
    glLightfv(GL_LIGHT0, GL_POSITION, (GLfloat[]){0, 0, 2, 1});
    glLightf(GL_LIGHT0, GL_LINEAR_ATTENUATION, 0.5f);
    glLightf(GL_LIGHT0, GL_SPOT_EXPONENT, 2);
    glLightf(GL_LIGHT0, GL_SPOT_CUTOFF, 45);
    glLightfv(GL_LIGHT0, GL_SPOT_DIRECTION, (GLfloat[]){0, 0, -1});
    /* The second light points away. A cut-off bug would add red. */
    glEnable(GL_LIGHT1);
    glLightfv(GL_LIGHT1, GL_POSITION, (GLfloat[]){0, 0, 2, 1});
    glLightf(GL_LIGHT1, GL_SPOT_CUTOFF, 45);
    glLightfv(GL_LIGHT1, GL_SPOT_DIRECTION, (GLfloat[]){0, 0, 1});
    glLightfv(GL_LIGHT1, GL_DIFFUSE, (GLfloat[]){1, 0, 0, 1});
    quad(0, 0, 0, 0, 1);
    /* At every corner d=sqrt(6), cos(theta)=N.L=2/sqrt(6).
     * Intensity = (2/sqrt(6))^3 / (1+sqrt(6)/2) = 0.24467. */
    fill(62, 62, 62);
    return image_result(1);
}

static int lighting_interpolation(void)
{
    init_image();
    white_directional_light();
    glBegin(GL_QUADS);
    glNormal3f(0, 0, -1);
    glVertex2f(-1, -1);
    glNormal3f(0, 0, 1);
    glVertex2f(1, -1);
    glVertex2f(1, 1);
    glNormal3f(0, 0, -1);
    glVertex2f(-1, 1);
    glEnd();
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            unsigned value = lroundf(255.0f * (x + 0.5f) / W);
            memset(&expected[3 * (y * W + x)], value, 3);
        }
    }
    return image_result(1);
}

static int render_lighting_two_sided(int clockwise_front)
{
    init_image();
    white_directional_light();
    glLightModeli(GL_LIGHT_MODEL_TWO_SIDE, GL_TRUE);
    if (clockwise_front) glFrontFace(GL_CW);
    glMaterialfv(GL_FRONT, GL_DIFFUSE, (GLfloat[]){1, 0, 0, 1});
    glMaterialfv(GL_BACK, GL_DIFFUSE, (GLfloat[]){0, 1, 0, 1});
    glBegin(GL_QUADS);
    glNormal3f(0, 0, clockwise_front ? -1 : 1);
    glVertex2f(-1, -1);
    glVertex2f(0, -1);
    glVertex2f(0, 1);
    glVertex2f(-1, 1);
    glNormal3f(0, 0, clockwise_front ? 1 : -1);
    glVertex2f(0, -1);
    glVertex2f(0, 1);
    glVertex2f(1, 1);
    glVertex2f(1, -1);
    glEnd();
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            expected[3 * (y * W + x) + ((x >= W / 2) != clockwise_front)] = 255;
        }
    }
    return image_result(1);
}

static int lighting_two_sided(void)
{
    return render_lighting_two_sided(0);
}

static int lighting_clockwise(void)
{
    return render_lighting_two_sided(1);
}

static int lighting_local_viewer(void)
{
    init_image();
    white_directional_light();
    glLightModeli(GL_LIGHT_MODEL_LOCAL_VIEWER, GL_TRUE);
    glMaterialfv(GL_FRONT, GL_DIFFUSE, black);
    glMaterialfv(GL_FRONT, GL_SPECULAR, white);
    glMaterialf(GL_FRONT, GL_SHININESS, 4);
    /* Corners have unit view vector V.z = 0.5/1.5 = 1/3.
     * For L=(0,0,1) the specular term is ((1+V.z)/2)^2 = 4/9. */
    quad(-0.5f, 0, 0, 0, 1);
    fill(113, 113, 113);
    return image_result(1);
}

static int lighting_tracking_flat(void)
{
    init_image();
    glLightModelfv(GL_LIGHT_MODEL_AMBIENT, black);
    glEnable(GL_LIGHTING);
    glColorMaterial(GL_FRONT_AND_BACK, GL_EMISSION);
    glEnable(GL_COLOR_MATERIAL);
    glShadeModel(GL_FLAT);
    glBegin(GL_QUADS);
    glColor3f(1, 0, 0);
    glVertex2f(-1, -1);
    glVertex2f(1, -1);
    glVertex2f(1, 1);
    glColor3f(0, 1, 0);
    glVertex2f(-1, 1);
    glEnd();
    /* For GL_QUADS the fourth vertex colors the entire quad. */
    fill(0, 255, 0);
    return image_result(1);
}

static int lighting_strip_material(void)
{
    init_image();
    glEnable(GL_LIGHTING);
    glLightModelfv(GL_LIGHT_MODEL_AMBIENT, black);
    glLightModeli(GL_LIGHT_MODEL_TWO_SIDE, GL_TRUE);
    glMaterialfv(GL_BACK, GL_EMISSION, (GLfloat[]){0, 0, 1, 1});
    glBegin(GL_TRIANGLE_STRIP);
    for (int i = 0; i < 4; ++i) {
        int right = i & 1;
        /* Each front vertex captures its own emission. Failing to reverse
         * the winding of the second strip triangle would turn it blue. */
        glMaterialfv(GL_FRONT, GL_EMISSION, (GLfloat[]){right, 0, 0, 1});
        glVertex2f(right ? 1 : -1, i < 2 ? -1 : 1);
    }
    glEnd();
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x)
            expected[3 * (y * W + x)] = lroundf(255.0f * (x + 0.5f) / W);
    }
    return image_result(1);
}

static int lighting_disable(void)
{
    init_image();
    white_directional_light();
    quad(0, 0.25f, 0.5f, 0.75f, 1);
    glDisable(GL_LIGHTING);
    glBegin(GL_QUADS);
    glVertex2f(-1, -1);
    glVertex2f(1, -1);
    glVertex2f(1, 1);
    glVertex2f(-1, 1);
    glEnd();
    fill(64, 128, 191);
    return image_result(1);
}

static int lighting_queries(void)
{
    GLint count = 0;
    GLfloat normal[3] = {0};
    GLfloat position[4] = {0};
    GLfloat diffuse[4] = {0};

    glGetIntegerv(GL_MAX_LIGHTS, &count);
    glNormal3sv((GLshort[]){0, 32767, 0});
    glGetFloatv(GL_CURRENT_NORMAL, normal);
    glTranslatef(1, 2, 3);
    glLightfv(GL_LIGHT7, GL_POSITION, (GLfloat[]){2, 3, 4, 1});
    glLoadIdentity();
    glGetLightfv(GL_LIGHT7, GL_POSITION, position);
    glGetMaterialfv(GL_BACK, GL_DIFFUSE, diffuse);
    snprintf(detail, sizeof detail, "max=%d normal_y=%g light_eye=(%g,%g,%g,%g) back_diffuse=(%g,%g,%g,%g)",
             count, normal[1], position[0], position[1], position[2], position[3],
             diffuse[0], diffuse[1], diffuse[2], diffuse[3]);
    return glGetError() != GL_NO_ERROR || count < 8 || glIsEnabled(GL_LIGHTING) ||
           glIsEnabled(GL_LIGHT7) || normal[1] != 1 ||
           position[0] != 3 || position[1] != 5 || position[2] != 7 ||
           position[3] != 1 || diffuse[0] != 0.8f || diffuse[1] != 0.8f ||
           diffuse[2] != 0.8f || diffuse[3] != 1;
}

static int lighting_errors(void)
{
    glLightf(GL_LIGHT0, GL_SPOT_CUTOFF, 120);
    if (error_is(GL_INVALID_VALUE)) return 1;
    glMaterialf(GL_FRONT, GL_SHININESS, 129);
    if (error_is(GL_INVALID_VALUE)) return 1;
    glColorMaterial(GL_FRONT, GL_SHININESS);
    if (error_is(GL_INVALID_ENUM)) return 1;
    glBegin(GL_TRIANGLES);
    glLightf(GL_LIGHT0, GL_SPOT_CUTOFF, 60);
    glEnd();
    if (error_is(GL_INVALID_OPERATION)) return 1;
    glBegin(GL_TRIANGLES);
    glNormal3i(0, 0, 1);
    glMaterialfv(GL_FRONT, GL_EMISSION, white);
    glEnd();
    return error_is(GL_NO_ERROR);
}

static int cull_test(void)
{
    init_image();
    glEnable(GL_CULL_FACE);
    glCullFace(GL_FRONT_AND_BACK);
    quad(0, 1, 0, 0, 1);
    return image_result(1);
}

static int depth_test(void)
{
    init_image();
    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_LESS);
    glDepthMask(GL_TRUE);
    quad(-0.5f, 0, 1, 0, 1);
    quad(0.5f, 1, 0, 0, 1);
    fill(0, 255, 0);
    return image_result(1);
}

static int alpha_test(void)
{
    init_image();
    glEnable(GL_ALPHA_TEST);
    glAlphaFunc(GL_GREATER, 0.5f);
    quad(0, 1, 0, 0, 0.25f);
    return image_result(1);
}

static int blend_test(void)
{
    init_image();
    quad(0, 0, 0, 1, 1);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    quad(0, 1, 0, 0, 0.5f);
    fill(128, 0, 127);
    return image_result(1);
}

static int viewport_test(void)
{
    init_image();
    glViewport(32, 32, 64, 64);
    quad(0, 1, 0, 0, 1);
    for (int y = 32; y < 96; ++y) {
        for (int x = 32; x < 96; ++x) {
            expected[(y * W + x) * 3] = 255;
        }
    }
    return image_result(1);
}

static int texture_test(void)
{
    GLuint texture;
    unsigned char texels[16] = {
        255, 0, 0, 255, 255, 0, 0, 255,
        255, 0, 0, 255, 255, 0, 0, 255
    };

    init_image();
    glGenTextures(1, &texture);
    glBindTexture(GL_TEXTURE_2D, texture);
    glTexParameterf(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameterf(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 2, 2, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, texels);
    glEnable(GL_TEXTURE_2D);
    glTexEnvf(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_REPLACE);
    quad(0, 1, 1, 1, 1);
    fill(255, 0, 0);
    return image_result(1);
}

static int finish_test(void)
{
    init_image();
    quad(0, 1, 0, 0, 1);
    fill(255, 0, 0);
    glFinish();
    return image_result(0);
}

static int check_rgb_float(int x, int y, float r, float g, float b)
{
    GLfloat pixel[3] = {-1, -1, -1};

    glReadPixels(x, y, 1, 1, GL_RGB, GL_FLOAT, pixel);
    GLenum error = glGetError();
    if (error == GL_NO_ERROR && fabsf(pixel[0] - r) <= 2.0f / 255 &&
        fabsf(pixel[1] - g) <= 2.0f / 255 && fabsf(pixel[2] - b) <= 2.0f / 255)
        return 0;
    snprintf(detail, sizeof detail, "read (%d,%d): wanted %.3f %.3f %.3f, got %.3f %.3f %.3f, error=0x%x",
             x, y, r, g, b, pixel[0], pixel[1], pixel[2], error);
    return 1;
}

static int ordered_readback(void)
{
    init_image();
    glClearColor(0, 0, 1, 1);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    if (check_rgb_float(4, 4, 0, 0, 1)) return 1;
    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_LESS);
    glViewport(0, 0, W / 2, H);
    quad(-0.5f, 0, 0.5f, 0, 1);
    if (check_rgb_float(4, 4, 0, 0.5f, 0) ||
        check_rgb_float(W - 4, 4, 0, 0, 1)) return 1;

    /* The second draw must see the first draw's depth, including after a
     * read. A color-only clear between draws must also preserve that depth. */
    glViewport(0, 0, W, H);
    quad(0.5f, 1, 0, 0, 1);
    if (check_rgb_float(4, 4, 0, 0.5f, 0) ||
        check_rgb_float(W - 4, 4, 1, 0, 0)) return 1;
    glClear(GL_COLOR_BUFFER_BIT);
    if (check_rgb_float(4, 4, 0, 0, 1)) return 1;
    quad(0, 1, 1, 0, 1);
    if (check_rgb_float(4, 4, 0, 0, 1) ||
        check_rgb_float(W - 4, 4, 1, 1, 0)) return 1;
    glClear(GL_DEPTH_BUFFER_BIT);
    glViewport(0, 0, W / 2, H);
    quad(0.75f, 0, 1, 0, 1);
    fill(255, 255, 0);
    for (int y = 0; y < H; ++y)
        for (int x = 0; x < W / 2; ++x)
            expected[(y * W + x) * 3] = 0;
    return image_result(0);
}

static int packed_readback(void)
{
    unsigned char result[48], wanted[sizeof result];
    GLfloat floats[3];
    unsigned char swapped[sizeof floats];

    init_image();
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glViewport(0, H / 2, W, H / 2);
    quad(0, 0, 1, 0, 1);
    /* Read a 2x2 rectangle spanning the boundary between different colors.
     * Stride = align(3 RGB pixels, 8) = 16; the first pixel is at 16+3. */
    memset(result, 0xa5, sizeof result);
    memcpy(wanted, result, sizeof result);
    glPixelStorei(GL_PACK_ALIGNMENT, 8);
    glPixelStorei(GL_PACK_ROW_LENGTH, 3);
    glPixelStorei(GL_PACK_SKIP_ROWS, 1);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 1);
    glPixelStorei(GL_PACK_LSB_FIRST, GL_TRUE);
    memcpy(wanted + 19, (unsigned char[]){255,0,0, 255,0,0}, 6);
    memcpy(wanted + 35, (unsigned char[]){0,255,0, 0,255,0}, 6);
    glReadPixels(10, H / 2 - 1, 2, 2, GL_RGB, GL_UNSIGNED_BYTE, result);
    if (glGetError() || memcmp(result, wanted, sizeof result)) {
        snprintf(detail, sizeof detail, "RGB byte read, row order, skips, alignment or guard mismatch");
        return 1;
    }
    glPixelStorei(GL_PACK_ROW_LENGTH, 0);
    glPixelStorei(GL_PACK_SKIP_ROWS, 0);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 0);
    memset(result, 0xaa, sizeof result);
    glReadPixels(-1, H / 2, 3, 1, GL_RGB, GL_UNSIGNED_BYTE, result + 2);
    /* The first requested pixel is outside the drawable and has undefined
     * color. Valid pixels must occupy their original positions in memory. */
    if (glGetError() || result[1] != 0xaa || result[11] != 0xaa ||
        memcmp(result + 5, (unsigned char[]){0,255,0, 0,255,0}, 6)) {
        snprintf(detail, sizeof detail, "Clipped read shifted valid pixels or overwrote a guard");
        return 1;
    }
    glReadPixels(10, H / 2, 1, 1, GL_RGB, GL_FLOAT, floats);
    glPixelStorei(GL_PACK_SWAP_BYTES, GL_TRUE);
    glReadPixels(10, H / 2, 1, 1, GL_RGB, GL_FLOAT, swapped);
    if (glGetError() || floats[0] != 0 || floats[1] != 1 || floats[2] != 0) {
        snprintf(detail, sizeof detail, "GL_RGB/GL_FLOAT source mismatch");
        return 1;
    }
    for (size_t i = 0; i < sizeof floats; ++i) {
        size_t start = i - i % sizeof(GLfloat);
        if (swapped[i] != ((unsigned char *)floats)[start + sizeof(GLfloat) - 1 - i % sizeof(GLfloat)]) {
            snprintf(detail, sizeof detail, "GL_PACK_SWAP_BYTES mismatch at byte %zu", i);
            return 1;
        }
    }
    glPixelStorei(GL_PACK_SWAP_BYTES, GL_FALSE);
    GLbyte green_byte = 0;
    GLshort green_short = 0;
    GLushort green_ushort = 0;
    GLint green_int = 0;
    GLuint green_uint = 0;
    GLfloat luminance_alpha[2] = {-1, -1};
    glReadPixels(10, H / 2, 1, 1, GL_GREEN, GL_BYTE, &green_byte);
    glReadPixels(10, H / 2, 1, 1, GL_GREEN, GL_SHORT, &green_short);
    glReadPixels(10, H / 2, 1, 1, GL_GREEN, GL_UNSIGNED_SHORT, &green_ushort);
    glReadPixels(10, H / 2, 1, 1, GL_GREEN, GL_INT, &green_int);
    glReadPixels(10, H / 2, 1, 1, GL_GREEN, GL_UNSIGNED_INT, &green_uint);
    glReadPixels(10, H / 2, 1, 1, GL_LUMINANCE_ALPHA, GL_FLOAT, luminance_alpha);
    if (glGetError() || green_byte != 0x7f || green_short != 0x7fff ||
        green_ushort != 0xffff || green_int != 0x7fffffff || green_uint != 0xffffffffu ||
        luminance_alpha[0] != 1.0f || luminance_alpha[1] != 1.0f) {
        snprintf(detail, sizeof detail, "Scalar color conversion or luminance/alpha mismatch");
        return 1;
    }
    snprintf(detail, sizeof detail, "Verified scalar conversions, pack layout and guard bytes");
    return 0;
}

static int readback_errors(void)
{
    static const struct { GLenum name; GLint value; } defaults[] = {
        {GL_PACK_ALIGNMENT, 4}, {GL_PACK_ROW_LENGTH, 0}, {GL_PACK_SKIP_PIXELS, 0},
        {GL_PACK_SKIP_ROWS, 0}, {GL_PACK_SWAP_BYTES, GL_FALSE}, {GL_PACK_LSB_FIRST, GL_FALSE}
    };
    unsigned char bytes[16], before[sizeof bytes];
    memset(bytes, 0x7b, sizeof bytes);
    memcpy(before, bytes, sizeof bytes);
    for (size_t i = 0; i < sizeof defaults / sizeof *defaults; ++i) {
        GLint value = -1;
        glGetIntegerv(defaults[i].name, &value);
        if (glGetError() || value != defaults[i].value) {
            snprintf(detail, sizeof detail, "Wrong default for 0x%x: %d", defaults[i].name, value);
            return 1;
        }
    }
    glPixelStorei(GL_PACK_ALIGNMENT, 3);
    if (error_is(GL_INVALID_VALUE)) return 1;
    glPixelStorei(GL_PACK_SKIP_ROWS, -1);
    if (error_is(GL_INVALID_VALUE)) return 1;
    GLint alignment = 0;
    glGetIntegerv(GL_PACK_ALIGNMENT, &alignment);
    if (glGetError() || alignment != 4) {
        snprintf(detail, sizeof detail, "Rejected alignment changed GL_PACK_ALIGNMENT");
        return 1;
    }
    GLint row_length = 0;
    glPixelStorei(GL_PACK_ROW_LENGTH, 16777217);
    glGetIntegerv(GL_PACK_ROW_LENGTH, &row_length);
    if (glGetError() || row_length != 16777217) {
        snprintf(detail, sizeof detail, "Lost integer precision in GL_PACK_ROW_LENGTH: %d", row_length);
        return 1;
    }
    glPixelStorei(GL_PACK_ROW_LENGTH, 0);
    glReadPixels(0, 0, -1, 1, GL_RGB, GL_FLOAT, bytes);
    if (error_is(GL_INVALID_VALUE)) return 1;
    glReadPixels(0, 0, 1, 1, GL_TRIANGLES, GL_UNSIGNED_BYTE, bytes);
    if (error_is(GL_INVALID_ENUM)) return 1;
    glBegin(GL_TRIANGLES);
    glReadPixels(0, 0, 1, 1, GL_RGB, GL_UNSIGNED_BYTE, bytes);
    glEnd();
    if (error_is(GL_INVALID_OPERATION)) return 1;
    glReadPixels(0, 0, 0, 1, GL_RGB, GL_UNSIGNED_BYTE, bytes);
    if (error_is(GL_NO_ERROR)) return 1;
    if (memcmp(bytes, before, sizeof bytes)) {
        snprintf(detail, sizeof detail, "A rejected or empty read changed destination bytes");
        return 1;
    }
    snprintf(detail, sizeof detail, "Verified pack defaults, validation and unchanged destination");
    return 0;
}

static int matrix_test(void)
{
    float matrix[16];
    const float wanted[16] = {
        2, 0, 0, 0,
        0, 3, 0, 0,
        0, 0, 4, 0,
        1, 2, 3, 1
    };

    for (int i = 0; i < 16; ++i) {
        matrix[i] = NAN;
    }
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glTranslatef(1, 2, 3);
    glScalef(2, 3, 4);
    glGetFloatv(GL_MODELVIEW_MATRIX, matrix);

    GLenum error = glGetError();

    for (int i = 0; i < 16; ++i) {
        if (!isfinite(matrix[i]) || fabsf(matrix[i] - wanted[i]) > 1e-5f) {
            snprintf(detail, sizeof detail,
                     "MODELVIEW postmultiplication: bad_index=%d expected=%g "
                     "actual=%g tolerance=1e-5 gl_error=0x%x",
                     i, wanted[i], matrix[i], error);
            return 1;
        }
    }
    snprintf(detail, sizeof detail,
             "MODELVIEW postmultiplication tolerance=1e-5 gl_error=0x%x", error);
    return error != GL_NO_ERROR;
}

static int invalid_enum(void)
{
    glEnable(0xffffffffu);
    return error_is(GL_INVALID_ENUM);
}

static int error_reset(void)
{
    glEnable(0xffffffffu);
    if (error_is(GL_INVALID_ENUM)) {
        return 1;
    }
    return error_is(GL_NO_ERROR);
}

static int nested_begin(void)
{
    glBegin(GL_TRIANGLES);
    glBegin(GL_TRIANGLES);
    glEnd();
    return error_is(GL_INVALID_OPERATION);
}

static int stack_underflow(void)
{
    glMatrixMode(GL_MODELVIEW);
    glPopMatrix();
    return error_is(GL_STACK_UNDERFLOW);
}

/* These three state cases only check acceptance of the specified arguments.
 * They do not establish texture-matrix, blending or pixel-unpack semantics. */
static int texture_matrix(void)
{
    glMatrixMode(GL_TEXTURE);
    return error_is(GL_NO_ERROR);
}

static int blend_replace(void)
{
    glBlendFunc(GL_ONE, GL_ZERO);
    return error_is(GL_NO_ERROR);
}

static int pixel_alignment(void)
{
    glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    return error_is(GL_NO_ERROR);
}

static int query_viewport(void)
{
    GLint viewport[4] = {-1, -1, -1, -1};

    glViewport(0, 0, W, H);
    glGetIntegerv(GL_VIEWPORT, viewport);
    GLenum error = glGetError();

    snprintf(detail, sizeof detail,
             "VIEWPORT expected=[0,0,%d,%d] actual=[%d,%d,%d,%d] gl_error=0x%x",
             W, H, viewport[0], viewport[1], viewport[2], viewport[3], error);
    return error != GL_NO_ERROR || viewport[0] || viewport[1] ||
           viewport[2] != W || viewport[3] != H;
}

static int query_default_shade(void)
{
    GLint shade_model = 0;

    glGetIntegerv(GL_SHADE_MODEL, &shade_model);
    GLenum error = glGetError();

    snprintf(detail, sizeof detail,
             "SHADE_MODEL expected=0x%x actual=0x%x gl_error=0x%x",
             GL_SMOOTH, (unsigned)shade_model, error);
    return error != GL_NO_ERROR || shade_model != GL_SMOOTH;
}

/* API cases measure symbol availability only. A PASS here is not evidence that
 * the entry point implements its OpenGL behavior or even accepts valid calls. */
static int api(const char *name)
{
    if (!dlsym(RTLD_DEFAULT, name)) {
        snprintf(detail, sizeof detail, "Missing API entry point: %s", name);
        return 77;
    }
    snprintf(detail, sizeof detail,
             "Entry point present only; behavior not tested: %s", name);
    return 0;
}

static int api_drawarrays(void)
{
    return api("glDrawArrays");
}

static int api_delete(void)
{
    return api("glDeleteTextures");
}

static int api_stencil(void)
{
    return api("glStencilFunc");
}

static int api_scissor(void)
{
    return api("glScissor");
}

static int api_lighting(void)
{
    return api("glLightfv");
}

struct testcase {
    const char *name;
    int (*run)(void);
};

static const struct testcase cases[] = {
    {"render.clear", clear_test},
    {"render.solid-quad", color_test},
    {"lighting.components-alpha", lighting_components},
    {"lighting.eye-space-normal", lighting_eye_normal},
    {"lighting.positional-spot", lighting_spot},
    {"lighting.smooth", lighting_interpolation},
    {"lighting.two-sided", lighting_two_sided},
    {"lighting.clockwise-front", lighting_clockwise},
    {"lighting.local-viewer", lighting_local_viewer},
    {"lighting.flat-color-material", lighting_tracking_flat},
    {"lighting.strip-material", lighting_strip_material},
    {"lighting.disable", lighting_disable},
    {"lighting.state-queries", lighting_queries},
    {"lighting.errors", lighting_errors},
    {"render.cull-both", cull_test},
    {"render.depth-less", depth_test},
    {"render.alpha-discard", alpha_test},
    {"render.blend-alpha", blend_test},
    {"render.viewport", viewport_test},
    {"render.texture-nearest", texture_test},
    {"sync.finish-readback", finish_test},
    {"readback.draw-read-draw", ordered_readback},
    {"readback.pack", packed_readback},
    {"readback.errors", readback_errors},
    {"matrix.postmultiply", matrix_test},
    {"errors.invalid-enum", invalid_enum},
    {"errors.reset", error_reset},
    {"errors.nested-begin", nested_begin},
    {"errors.stack-underflow", stack_underflow},
    {"state.texture-matrix", texture_matrix},
    {"state.blend-one-zero", blend_replace},
    {"state.unpack-alignment", pixel_alignment},
    {"state.query-viewport", query_viewport},
    {"state.default-shade-model", query_default_shade},
    {"api.glDrawArrays", api_drawarrays},
    {"api.glDeleteTextures", api_delete},
    {"api.glStencilFunc", api_stencil},
    {"api.glScissor", api_scissor},
    {"api.glLightfv", api_lighting}
};

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--list")) {
        for (unsigned i = 0; i < sizeof cases / sizeof *cases; ++i) {
            puts(cases[i].name);
        }
        return 0;
    }

    const char *name = NULL;

    for (int i = 1; i < argc; ++i) {
        if (!strcmp(argv[i], "--case") && i + 1 < argc) {
            name = argv[++i];
        } else if (!strcmp(argv[i], "--output") && i + 1 < argc) {
            output = argv[++i];
        } else {
            return 2;
        }
    }
    if (!name || !output) {
        return 2;
    }

    const struct testcase *test = NULL;

    for (unsigned i = 0; i < sizeof cases / sizeof *cases; ++i) {
        if (!strcmp(name, cases[i].name)) {
            test = &cases[i];
        }
    }
    if (!test) {
        return 2;
    }

    int rc = 2;

    if (gl1_test_context_open(W, H) != 0) {
        snprintf(detail, sizeof detail,
                 "Context setup failed errno=%d (no fallback)", errno);
    } else {
        rc = test->run();
    }
    gl1_test_context_close();
    printf("GL1_RESULT {\"name\":\"%s\",\"status\":\"%s\",\"detail\":\"%s\","
           "\"backend\":\"%s\"}\n",
           name, rc == 0 ? "PASS" : rc == 1 ? "FAIL" : rc == 77 ? "UNSUPPORTED" : "ERROR",
           detail, gl1_test_backend());
    return rc;
}
