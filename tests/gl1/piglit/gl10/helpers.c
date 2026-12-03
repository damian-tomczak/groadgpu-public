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
/* Probe and numeric helpers ported from the pinned Piglit tests/util source. */
#include "piglit-util-gl.h"

typedef union { GLfloat f; GLint i; GLuint ui; } fi_type;
unsigned short
piglit_half_from_float(float val)
{
	const fi_type fi = {val};
	const int flt_m = fi.i & 0x7fffff;
	const int flt_e = (fi.i >> 23) & 0xff;
	const int flt_s = (fi.i >> 31) & 0x1;
	int s, e, m = 0;
	unsigned short result;

	/* sign bit */
	s = flt_s;

	/* handle special cases */
	if ((flt_e == 0) && (flt_m == 0)) {
		/* zero */
		/* m = 0; - already set */
		e = 0;
	}
	else if ((flt_e == 0) && (flt_m != 0)) {
		/* denorm -- denorm float maps to 0 half */
		/* m = 0; - already set */
		e = 0;
	}
	else if ((flt_e == 0xff) && (flt_m == 0)) {
		/* infinity */
		/* m = 0; - already set */
		e = 31;
	}
	else if ((flt_e == 0xff) && (flt_m != 0)) {
		/* NaN */
		m = 1;
		e = 31;
	}
	else {
		/* regular number */
		const int new_exp = flt_e - 127;
		if (new_exp < -24) {
			/* this maps to 0 */
			/* m = 0; - already set */
			e = 0;
		}
		else if (new_exp < -14) {
			/* this maps to a denorm */
			/* 2^-exp_val*/
			unsigned int exp_val = (unsigned int) (-14 - new_exp);

			e = 0;
			switch (exp_val) {
			case 1: m = 512 + (flt_m >> 14); break;
			case 2: m = 256 + (flt_m >> 15); break;
			case 3: m = 128 + (flt_m >> 16); break;
			case 4: m = 64 + (flt_m >> 17); break;
			case 5: m = 32 + (flt_m >> 18); break;
			case 6: m = 16 + (flt_m >> 19); break;
			case 7: m = 8 + (flt_m >> 20); break;
			case 8: m = 4 + (flt_m >> 21); break;
			case 9: m = 2 + (flt_m >> 22); break;
			case 10: m = 1; break;
			}
		}
		else if (new_exp > 15) {
			/* map this value to infinity */
			/* m = 0; - already set */
			e = 31;
		}
		else {
			/* regular */
			e = new_exp + 15;
			m = flt_m >> 13;
		}
	}

	result = (s << 15) | (e << 10) | m;
	return result;
}

float
piglit_float_from_half(unsigned short val)
{
	fi_type infnan;
	fi_type magic;
	fi_type f32;

	infnan.ui = 0x8f << 23;
	infnan.f = 65536.0f;
	magic.ui  = 0xef << 23;

	/* Exponent / Mantissa */
	f32.ui = (val & 0x7fff) << 13;

	/* Adjust */
	f32.f *= magic.f;
	/* XXX: The magic mul relies on denorms being available */

	/* Inf / NaN */
	if (f32.f >= infnan.f)
		f32.ui |= 0xff << 23;

	/* Sign */
	f32.ui |= (uint32_t)(val & 0x8000) << 16;

	return f32.f;
}

void
piglit_set_tolerance_for_bits(int rbits, int gbits, int bbits, int abits)
{
	int bits[4] = {rbits, gbits, bbits, abits};
	int i;

	for (i = 0; i < 4; i++) {
		if (bits[i] == 0) {
			/* With 0 bits of storage, we still want to
			 * validate expected results, (such as
			 * alpha==1.0 when targeting storage with no
			 * alpha bits). */
			piglit_tolerance[i] = 3.0 / (1 << 8);
		} else if (bits[i] == 1) {
			/* Don't try to validate channels when there's only 1
			 * bit of precision.
			 */
			piglit_tolerance[i] = 1.0;
		} else {
			piglit_tolerance[i] = 3.0 / (1 << bits[i]);
		}
	}
}

unsigned
piglit_num_components(GLenum format)
{
	switch (format) {
	case GL_ALPHA:
	case GL_DEPTH_COMPONENT:
	case GL_INTENSITY:
	case GL_LUMINANCE:
	case GL_RED:
	case GL_GREEN:
	case GL_BLUE:
		return 1;
	case GL_DEPTH_STENCIL:
	case GL_LUMINANCE_ALPHA:
	case GL_RG:
		return 2;
	case GL_RGB:
	case GL_BGR:
		return 3;
	case GL_RGBA:
	case GL_BGRA:
	case GL_ABGR_EXT:
		return 4;
	default:
		printf("Unknown num_components for %s\n",
		       piglit_get_gl_enum_name(format));
		piglit_report_result(PIGLIT_FAIL);
		return 0;
	}
}

static void
print_components_float(const float *pixel, unsigned components)
{
	int p;
	for (p = 0; p < components; ++p)
		printf(" %f", pixel[p]);
}

static void
print_components_ubyte(const GLubyte *pixel, unsigned components)
{
	int p;
	for (p = 0; p < components; ++p)
		printf(" %u", pixel[p]);
}

static void
print_bad_pixel_float(int x, int y, int num_components,
		      const float *expected, const float *observed)
{
	printf("Probe color at (%i,%i)\n", x, y);
	printf("  Expected:");
	print_components_float(expected, num_components);
	printf("\n  Observed:");
	print_components_float(observed, num_components);
	printf("\n");
}

static bool
compare_pixels_ubyte(const GLubyte *color1, const GLubyte *color2,
		     const GLubyte *tolerance, int components)
{
	for (int p = 0; p < components; ++p)
		if (abs((int)color1[p] - (int)color2[p]) > tolerance[p])
			return false;
	return true;
}

static void
array_float_to_ubyte_roundup(int n, const float *f, GLubyte *b)
{
	int i;

	for (i = 0; i < n; i++)
		b[i] = ceil(f[i] * 255);
}

bool
piglit_compare_pixels_float(const float *color1, const float *color2,
		     const float *tolerance, int components)
{
	for (int p = 0; p < components; ++p)
		if (fabsf(color1[p] - color2[p]) > tolerance[p])
			return false;
	return true;
}

int
piglit_compare_pixels(int x, int y, const float *expected, const float *probe,
			 const float *tolerance, int num_components)
{
	if (piglit_compare_pixels_float(probe, expected, tolerance, num_components))
		return 1;

	printf("Probe at (%i,%i)\n", x, y);
	printf("  Expected:");
	print_components_float(expected, num_components);
	printf("\n  Observed:");
	print_components_float(probe, num_components);
	printf("\n");

	return 0;
}

int
piglit_compare_images_color(int x, int y, int w, int h, int num_components,
			    const float *tolerance,
			    const float *expected_image,
			    const float *observed_image)
{
	int i, j;
	for (j = 0; j < h; j++) {
		for (i = 0; i < w; i++) {
			const float *expected =
				&expected_image[((j + y) * w + i + x) *
						num_components];
			const float *probe =
				&observed_image[((j + y) * w + i + x) *
						num_components];

			if (piglit_compare_pixels_float(probe, expected, tolerance,
						 num_components))
				continue;

			printf("Probe at (%i,%i)\n", x+i, y+j);
			printf("  Expected:");
			print_components_float(expected, num_components);
			printf("\n  Observed:");
			print_components_float(probe, num_components);
			printf("\n");

			return 0;
		}
	}

	return 1;
}

int
piglit_compare_image_halves_color(int w, int h, int num_components,
			    const float *tolerance,
			    const float *image)
{
	int i, j, half_width;

	half_width = w/2;
	for (j = 0; j < h; j++) {
		for (i = 0; i < half_width; i++) {
			const float *probe =
				&image[(j*w+i)*num_components];
			const float *expected =
				&image[(j*w+half_width+i)*num_components];
			if (!piglit_compare_pixels(i, j, expected, probe,
						tolerance,
						num_components))
				return 0;
		}
	}

	return 1;
}

static GLfloat *piglit_read_pixels_float(GLint x, GLint y, GLsizei width, GLsizei height,
                                         GLenum format, GLfloat *pixels)
{
    if (!pixels) {
        pixels = calloc((size_t)width * height, piglit_num_components(format) * sizeof(*pixels));
        if (!pixels) {
            perror("allocating Piglit probe");
            exit(2);
        }
    }
    glReadPixels(x, y, width, height, format, GL_FLOAT, pixels);
    return pixels;
}

int
piglit_probe_pixel_rgb(int x, int y, const float* expected)
{
	GLfloat probe[3];

	piglit_read_pixels_float(x, y, 1, 1, GL_RGB, probe);

	if (piglit_compare_pixels_float(probe, expected, piglit_tolerance, 3))
		return 1;

	print_bad_pixel_float(x, y, 3, expected, probe);

	return 0;
}

int
piglit_probe_pixel_rgba_silent(int x, int y, const float* expected, float *out_probe)
{
	GLfloat probe[4];

	piglit_read_pixels_float(x, y, 1, 1, GL_RGBA, probe);

	bool pass =
		piglit_compare_pixels_float(probe, expected, piglit_tolerance, 4);

	if (out_probe)
		memcpy(out_probe, probe, sizeof(probe));

	return pass;
}

int
piglit_probe_pixel_rgba(int x, int y, const float* expected)
{
	GLfloat probe[4];

	piglit_read_pixels_float(x, y, 1, 1, GL_RGBA, probe);

	if (piglit_compare_pixels_float(probe, expected, piglit_tolerance, 4))
		return 1;

	print_bad_pixel_float(x, y, 4, expected, probe);

	return 0;
}

static bool
probe_rect_float(int x, int y, int w, int h, int num_components,
		 const float *fexpected, size_t x_pitch, size_t y_pitch,
		 bool silent)
{
	float *pixels = piglit_read_pixels_float(x, y, w, h, GL_RGBA, NULL);

	for (int j = 0; j < h; j++) {
		for (int i = 0; i < w; i++) {
			float *probe = &pixels[(j*w+i)*4];
			const float *pexp = fexpected + i * x_pitch +
							j * y_pitch;

			if (piglit_compare_pixels_float(probe, pexp,
						 piglit_tolerance,
						 num_components))
				continue;

			if (!silent) {
				print_bad_pixel_float(x + i, y + j,
						      num_components,
						      fexpected, probe);
			}
			free(pixels);
			return false;
		}
	}

	free(pixels);
	return true;
}

int
piglit_probe_rect_rgb(int x, int y, int w, int h, const float *expected)
{
	return probe_rect_float(x, y, w, h, 3, expected, 0, 0, false);
}

int
piglit_probe_rect_rgba(int x, int y, int w, int h, const float *expected)
{
	return probe_rect_float(x, y, w, h, 4, expected, 0, 0, false);
}

int
piglit_probe_rect_rgb_silent(int x, int y, int w, int h, const float *expected)
{
	return probe_rect_float(x, y, w, h, 3, expected, 0, 0, true);
}

bool
piglit_probe_rect_two_rgb(int x, int y, int w, int h,
			  const float *expected1, const float *expected2)
{
	/* RGBA readbacks are likely to be faster */
	float *pixels = piglit_read_pixels_float(x, y, w, h, GL_RGBA, NULL);

	for (int j = 0; j < h; j++) {
		for (int i = 0; i < w; i++) {
			float *probe = &pixels[(j * w + i) * 4];

			if (piglit_compare_pixels_float(probe, expected1,
						 piglit_tolerance, 3) ||
			    piglit_compare_pixels_float(probe, expected2,
						 piglit_tolerance, 3))
				continue;

			printf("Probe color at (%i,%i)\n", x + i, y + j);
			printf("  Expected either:");
			print_components_float(expected1, 3);
			printf("\n  or:");
			print_components_float(expected2, 3);
			printf("\n  Observed:");
			print_components_float(probe, 3);
			printf("\n");

			free(pixels);
			return false;
		}
	}

	free(pixels);
	return true;
}

int
piglit_probe_rect_halves_equal_rgba(int x, int y, int w, int h)
{
	int i, j, p;
	GLfloat probe1[4];
	GLfloat probe2[4];
	GLubyte *pixels = malloc(w*h*4*sizeof(GLubyte));

	glReadPixels(x, y, w, h, GL_RGBA, GL_UNSIGNED_BYTE, pixels);

	for (j = 0; j < h; j++) {
		for (i = 0; i < w / 2; i++) {
			GLubyte *pixel1 = &pixels[4 * (j * w + i)];
			GLubyte *pixel2 = &pixels[4 * (j * w + w / 2 + i)];

			for (p = 0; p < 4; ++p) {
				probe1[p] = pixel1[p] / 255.0f;
				probe2[p] = pixel2[p] / 255.0f;
			}

			if (piglit_compare_pixels_float(probe1, probe2,
						 piglit_tolerance, 4))
				continue;

			printf("Probe color at (%i,%i)\n", x+i, x+j);
			printf("  Left: %f %f %f %f\n",
			       probe1[0], probe1[1], probe1[2], probe1[3]);
			printf("  Right: %f %f %f %f\n",
			       probe2[0], probe2[1], probe2[2], probe2[3]);

			free(pixels);
			return 0;
		}
	}

	free(pixels);
	return 1;
}

void
piglit_compute_probe_tolerance(GLenum format, float *tolerance)
{
	int num_components, component;
	switch (format) {
	case GL_LUMINANCE_ALPHA:
		tolerance[0] = piglit_tolerance[0];
		tolerance[1] = piglit_tolerance[3];
		break;
	case GL_ALPHA:
		tolerance[0] = piglit_tolerance[3];
		break;
	default:
		num_components = piglit_num_components(format);
		for (component = 0; component < num_components; ++component)
			tolerance[component] = piglit_tolerance[component];
		break;
	}
}

int
piglit_probe_image_color(int x, int y, int w, int h, GLenum format,
			 const float *image)
{
	int c = piglit_num_components(format);
	GLfloat *pixels;
	float tolerance[4];
	int result;

	piglit_compute_probe_tolerance(format, tolerance);

	if (format == GL_INTENSITY) {
		/* GL_INTENSITY is not allowed for ReadPixels so
		 * substitute GL_LUMINANCE.
		 */
		format = GL_LUMINANCE;
	}

	pixels = piglit_read_pixels_float(x, y, w, h, format, NULL);

	result = piglit_compare_images_color(0, 0, w, h, c, tolerance, image,
					     pixels);

	free(pixels);
	return result;
}

int
piglit_probe_image_rgba(int x, int y, int w, int h, const float *image)
{
	return piglit_probe_image_color(x, y, w, h, GL_RGBA, image);
}

int
piglit_probe_image_ubyte(int x, int y, int w, int h, GLenum format,
			const GLubyte *image)
{
	const int c = piglit_num_components(format);
	GLubyte *pixels = malloc(w * h * 4 * sizeof(GLubyte));
	int i, j;
	GLubyte tolerance[4];

	array_float_to_ubyte_roundup(4, piglit_tolerance, tolerance);

	glReadPixels(x, y, w, h, format, GL_UNSIGNED_BYTE, pixels);

	for (j = 0; j < h; j++) {
		for (i = 0; i < w; i++) {
			const GLubyte *expected = &image[(j * w + i) * c];
			const GLubyte *probe = &pixels[(j * w + i) * c];

			if (compare_pixels_ubyte(probe, expected, tolerance,
						 c))
				continue;

			printf("Probe at (%i,%i)\n", x + i, y + j);
			printf("  Expected:");
			print_components_ubyte(expected, c);
			printf("\n  Observed:");
			print_components_ubyte(probe, c);
			printf("\n");

			free(pixels);
			return 0;
		}
	}

	free(pixels);
	return 1;
}

int
piglit_probe_rects_equal(int x1, int y1, int x2, int y2,
			int w, int h, GLenum format)
{
	int retval;
	int ncomponents;

	/* Allocate buffer large enough for two rectangles */
	ncomponents = piglit_num_components(format);

	/* Load the pixels into the buffer and compare */
	/* We only need to do one glReadPixels if the images are adjacent */
	if ((x1 + w) == x2 && y1 == y2) {
		float *pixels =
			piglit_read_pixels_float(x1, y1, 2 * w, h, format, NULL);
		retval = piglit_compare_image_halves_color(2*w, h,
						       ncomponents,
						       piglit_tolerance,
						       pixels);
		free(pixels);
	} else {
		float *pixels1 =
			piglit_read_pixels_float(x1, y1, w, h, format, NULL);
		float *pixels2 =
			piglit_read_pixels_float(x2, y2, w, h, format, NULL);
		retval = piglit_compare_images_color(0, 0, w, h,
					       ncomponents,
					       piglit_tolerance,
					       pixels1, pixels2);
		free(pixels1);
		free(pixels2);
	}

	return retval;
}

void
piglit_gen_ortho_projection(double left, double right, double bottom,
			    double top, double near_val, double far_val,
			    GLboolean push)
{
	glMatrixMode(GL_PROJECTION);
	glLoadIdentity();
	if (push)
		glPushMatrix();

	glOrtho(left, right, bottom, top, near_val, far_val);

	glMatrixMode(GL_MODELVIEW);
	if (push)
		glPushMatrix();
	glLoadIdentity();
}

void
piglit_ortho_projection(int w, int h, GLboolean push)
{
        /* Set up projection matrix so we can just draw using window
         * coordinates.
         */
	piglit_gen_ortho_projection(0, w, 0, h, -1, 1, push);
}

void
piglit_frustum_projection(GLboolean push, double l, double r, double b,
			  double t, double n, double f)
{
	glMatrixMode(GL_PROJECTION);
	glLoadIdentity();
	if (push)
		glPushMatrix();

	glFrustum(l, r, b, t, n, f);

	glMatrixMode(GL_MODELVIEW);
	if (push)
		glPushMatrix();
	glLoadIdentity();
}

void
piglit_merge_result(enum piglit_result *all, enum piglit_result subtest)
{
	switch (subtest) {
	case PIGLIT_FAIL:
		*all = PIGLIT_FAIL;
		break;
	case PIGLIT_WARN:
		if (*all == PIGLIT_SKIP || *all == PIGLIT_PASS)
			*all = PIGLIT_WARN;
		break;
	case PIGLIT_PASS:
		if (*all == PIGLIT_SKIP)
			*all = PIGLIT_PASS;
		break;
	case PIGLIT_SKIP:
		break;
	}
}

/* Piglit's rectangle helper submits the same four positions and texture
 * coordinates via arrays. Immediate mode avoids requiring vertex arrays
 * for the harness itself on this fixed-function GL adapter. */
static void rectangle(float x, float y, float w, float h,
                      bool texture, float tx, float ty, float tw, float th)
{
    glBegin(GL_TRIANGLE_STRIP);
    for (int i = 0; i < 4; i++) {
        if (texture) glTexCoord2f(tx + (i & 1) * tw, ty + (i >> 1) * th);
        glVertex3f(x + (i & 1) * w, y + (i >> 1) * h, 0);
    }
    glEnd();
}

void piglit_draw_rect(float x, float y, float w, float h)
{
    rectangle(x, y, w, h, false, 0, 0, 0, 0);
}

void piglit_draw_rect_tex(float x, float y, float w, float h,
                          float tx, float ty, float tw, float th)
{
    rectangle(x, y, w, h, true, tx, ty, tw, th);
}

GLuint piglit_checkerboard_texture(GLuint tex, unsigned level, unsigned width, unsigned height,
                                   unsigned sx, unsigned sy, const float *black, const float *white)
{
    const float border[] = {1, 0, 0, 1};
    float *data = malloc((size_t)width * height * 4 * sizeof(*data));
    if (!data) { perror("checkerboard texture"); exit(2); }
    for (unsigned y = 0; y < height; ++y)
        for (unsigned x = 0; x < width; ++x)
            memcpy(data + ((size_t)y * width + x)*4,
                   ((y / sy) ^ (x / sx)) & 1 ? white : black, 4 * sizeof(*data));
    if (!tex) {
        glGenTextures(1, &tex);
        glBindTexture(GL_TEXTURE_2D, tex);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_BORDER);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_BORDER);
        glTexParameterfv(GL_TEXTURE_2D, GL_TEXTURE_BORDER_COLOR, border);
    } else {
        glBindTexture(GL_TEXTURE_2D, tex);
    }
    glTexImage2D(GL_TEXTURE_2D, level, GL_RGBA, width, height, 0, GL_RGBA, GL_FLOAT, data);
    free(data);
    return tex;
}
