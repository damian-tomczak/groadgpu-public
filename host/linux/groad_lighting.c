#include "groad_gl1_compat.h"
#include "groad_umd.h"

#include <GL/gl.h>
#include <stdio.h>
#include <stdlib.h>

enum { FRAME_SIZE = 128 };

static void draw_lighting_smooth(void)
{
    glViewport(0, 0, FRAME_SIZE, FRAME_SIZE);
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

    glLightModelfv(GL_LIGHT_MODEL_AMBIENT, (GLfloat[]){0, 0, 0, 1});
    glEnable(GL_LIGHTING);
    glEnable(GL_LIGHT0);
    glMaterialfv(GL_FRONT_AND_BACK, GL_DIFFUSE, (GLfloat[]){1, 1, 1, 1});

    /* In the lighting.smooth scene the left normals face away from
     * the directional light and the right normals face towards it. */
    glBegin(GL_QUADS);
    glNormal3f(0, 0, -1);
    glVertex2f(-1, -1);
    glNormal3f(0, 0, 1);
    glVertex2f(1, -1);
    glVertex2f(1, 1);
    glNormal3f(0, 0, -1);
    glVertex2f(-1, 1);
    glEnd();
}

int main(void)
{
    const struct groad_window_config config = {
        .title = "GROADGPU | lighting.smooth | KU5P",
        .app_id = "groad-lighting-smooth",
        .width = FRAME_SIZE,
        .height = FRAME_SIZE,
    };
    struct groad_window *window = NULL;
    struct groad_context *ctx = NULL;
    int result = EXIT_FAILURE;

    if (groad_window_create(&window, &config) != 0) {
        perror("create Wayland window");
        return result;
    }
    ctx = groad_create_context(FRAME_SIZE, FRAME_SIZE);
    if (!ctx || groad_context_use_fpga(ctx, "lighting.smooth", false) != 0 ||
        groad_gl1_attach(ctx, window) != 0 ||
        groad_gl1_begin_frame(FRAME_SIZE, FRAME_SIZE) != 0) {
        perror("open KU5P lighting frame");
        goto cleanup;
    }
    draw_lighting_smooth();
    GLenum error = glGetError();
    if (error != GL_NO_ERROR) {
        fprintf(stderr, "lighting.smooth GL error 0x%x\n", error);
        goto cleanup;
    }
    if (groad_gl1_end_frame() != 0 || groad_context_flush(ctx) != 0) {
        perror("present lighting.smooth");
        goto cleanup;
    }
    puts("Presented lighting.smooth from KU5P. Close the window to exit.");
    fflush(stdout);
    while (!groad_window_should_close(window)) {
        if (groad_window_wait_events(window) < 0) {
            perror("wait for Wayland events");
            goto cleanup;
        }
    }
    result = EXIT_SUCCESS;
cleanup:
    groad_gl1_detach();
    if (ctx)
        groad_destroy_context(ctx);
    groad_window_destroy(window);
    return result;
}
