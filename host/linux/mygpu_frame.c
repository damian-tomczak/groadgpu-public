#include "mygpu.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>

int mygpu_write_ppm_frame(const char *path,
                          const struct mygpu_framebuffer *fb)
{
    FILE *f;

    if (!path || !fb || !fb->pixels || fb->width <= 0 || fb->height <= 0) {
        errno = EINVAL;
        return -1;
    }

    f = fopen(path, "wb");
    if (!f) {
        fprintf(stderr, "Failed to open frame dump %s: %s\n", path,
                strerror(errno));
        return -1;
    }

    if (fprintf(f, "P6\n%d %d\n255\n", fb->width, fb->height) < 0) {
        fprintf(stderr, "Failed to write PPM header %s: %s\n", path,
                strerror(errno));
        fclose(f);
        return -1;
    }

    for (int y = 0; y < fb->height; ++y) {
        const uint32_t *row =
            (const uint32_t *)((const uint8_t *)fb->pixels +
                               (size_t)y * fb->stride);
        for (int x = 0; x < fb->width; ++x) {
            uint32_t pixel = row[x];
            uint8_t rgb[3] = {
                (uint8_t)((pixel >> 16) & 0xffu),
                (uint8_t)((pixel >> 8) & 0xffu),
                (uint8_t)(pixel & 0xffu),
            };

            if (fwrite(rgb, 1, sizeof(rgb), f) != sizeof(rgb)) {
                fprintf(stderr, "Failed to write frame dump %s: %s\n", path,
                        strerror(errno));
                fclose(f);
                return -1;
            }
        }
    }

    if (fclose(f) != 0) {
        fprintf(stderr, "Failed to close frame dump %s: %s\n", path,
                strerror(errno));
        return -1;
    }

    printf("Frame dump saved: %s\n", path);
    fflush(stdout);
    return 0;
}
