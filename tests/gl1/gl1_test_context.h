#ifndef GROAD_GL1_TEST_CONTEXT_H
#define GROAD_GL1_TEST_CONTEXT_H
#include <GL/gl.h>
#include <stdbool.h>
/* Test fixture only. submit() is an explicit frame boundary, never an
 * implementation of glFlush/glFinish/glReadPixels. */
int gl1_test_context_open(int width, int height);
int gl1_test_context_submit(void);
void gl1_test_context_close(void);
const char *gl1_test_backend(void);
int gl1_test_write_ppm(const char *path, int width, int height,
                       const unsigned char *bottom_up_rgb);
#endif
