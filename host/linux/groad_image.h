#ifndef GROAD_IMAGE_H
#define GROAD_IMAGE_H

#include <stdint.h>

struct groad_image {
    int width;
    int height;
    uint8_t *rgba;
};

int groad_image_load_png(const char *path, struct groad_image *image);
void groad_image_destroy(struct groad_image *image);

#endif
