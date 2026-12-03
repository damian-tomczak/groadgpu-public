#include "groad_image.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

static uint32_t read_be32(const uint8_t *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint8_t paeth(uint8_t a, uint8_t b, uint8_t c)
{
    int p = (int)a + (int)b - (int)c;
    int pa = abs(p - (int)a);
    int pb = abs(p - (int)b);
    int pc = abs(p - (int)c);

    if (pa <= pb && pa <= pc) {
        return a;
    }
    return pb <= pc ? b : c;
}

static int append_bytes(uint8_t **dst, size_t *size,
                        const uint8_t *src, size_t count)
{
    uint8_t *next;

    if (count > SIZE_MAX - *size) {
        errno = EOVERFLOW;
        return -1;
    }
    next = realloc(*dst, *size + count);
    if (!next) {
        return -1;
    }
    memcpy(next + *size, src, count);
    *dst = next;
    *size += count;
    return 0;
}

static int unfilter_png(uint8_t *pixels, const uint8_t *filtered,
                        size_t width, size_t height, size_t channels)
{
    size_t row_bytes = width * channels;

    for (size_t y = 0; y < height; ++y) {
        const uint8_t *src = filtered + y * (row_bytes + 1u) + 1u;
        uint8_t *dst = pixels + y * row_bytes;
        const uint8_t *prev = y ? dst - row_bytes : NULL;
        uint8_t filter = filtered[y * (row_bytes + 1u)];

        if (filter > 4u) {
            errno = EPROTO;
            return -1;
        }
        for (size_t x = 0; x < row_bytes; ++x) {
            uint8_t left = x >= channels ? dst[x - channels] : 0;
            uint8_t up = prev ? prev[x] : 0;
            uint8_t upper_left = prev && x >= channels ?
                prev[x - channels] : 0;
            uint8_t value = src[x];

            switch (filter) {
            case 1:
                value = (uint8_t)(value + left);
                break;
            case 2:
                value = (uint8_t)(value + up);
                break;
            case 3:
                value = (uint8_t)(value +
                    (uint8_t)(((unsigned)left + (unsigned)up) / 2u));
                break;
            case 4:
                value = (uint8_t)(value + paeth(left, up, upper_left));
                break;
            default:
                break;
            }
            dst[x] = value;
        }
    }
    return 0;
}

int groad_image_load_png(const char *path, struct groad_image *image)
{
    static const uint8_t signature[8] = {
        0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a
    };
    FILE *fp = NULL;
    uint8_t *file_data = NULL;
    uint8_t *idat = NULL;
    uint8_t *filtered = NULL;
    uint8_t *raw = NULL;
    uint8_t *rgba = NULL;
    uint8_t palette[256][4];
    size_t file_size;
    size_t idat_size = 0;
    size_t palette_entries = 0;
    size_t offset = 8;
    uint32_t width = 0;
    uint32_t height = 0;
    uint8_t color_type = 0xff;
    size_t channels;
    size_t row_bytes;
    size_t filtered_size;
    uLongf inflated_size;
    int rc = -1;

    if (!path || !image) {
        errno = EINVAL;
        return -1;
    }
    memset(image, 0, sizeof(*image));
    for (size_t i = 0; i < 256; ++i) {
        palette[i][3] = 255;
    }

    fp = fopen(path, "rb");
    if (!fp) {
        return -1;
    }
    if (fseek(fp, 0, SEEK_END) != 0) {
        goto out;
    }
    long end = ftell(fp);
    if (end < 0 || (unsigned long)end > SIZE_MAX) {
        errno = EOVERFLOW;
        goto out;
    }
    file_size = (size_t)end;
    if (fseek(fp, 0, SEEK_SET) != 0 || file_size < sizeof(signature)) {
        errno = EPROTO;
        goto out;
    }
    file_data = malloc(file_size);
    if (!file_data || fread(file_data, 1, file_size, fp) != file_size) {
        if (!ferror(fp)) {
            errno = EIO;
        }
        goto out;
    }
    if (memcmp(file_data, signature, sizeof(signature)) != 0) {
        errno = EPROTO;
        goto out;
    }

    while (offset + 12u <= file_size) {
        uint32_t length = read_be32(file_data + offset);
        const uint8_t *type = file_data + offset + 4u;
        const uint8_t *data = file_data + offset + 8u;

        if ((size_t)length > file_size - offset - 12u) {
            errno = EPROTO;
            goto out;
        }
        if (memcmp(type, "IHDR", 4) == 0) {
            if (length != 13u) {
                errno = EPROTO;
                goto out;
            }
            width = read_be32(data);
            height = read_be32(data + 4);
            color_type = data[9];
            if (data[8] != 8u || data[10] != 0u || data[11] != 0u ||
                data[12] != 0u || width == 0u || height == 0u ||
                width > 16384u || height > 16384u) {
                errno = ENOTSUP;
                goto out;
            }
        } else if (memcmp(type, "PLTE", 4) == 0) {
            if (length == 0u || length > 768u || (length % 3u) != 0u) {
                errno = EPROTO;
                goto out;
            }
            palette_entries = length / 3u;
            for (size_t i = 0; i < palette_entries; ++i) {
                palette[i][0] = data[i * 3u + 0u];
                palette[i][1] = data[i * 3u + 1u];
                palette[i][2] = data[i * 3u + 2u];
            }
        } else if (memcmp(type, "tRNS", 4) == 0 && color_type == 3u) {
            size_t count = length < 256u ? length : 256u;

            for (size_t i = 0; i < count; ++i) {
                palette[i][3] = data[i];
            }
        } else if (memcmp(type, "IDAT", 4) == 0) {
            if (append_bytes(&idat, &idat_size, data, length) != 0) {
                goto out;
            }
        } else if (memcmp(type, "IEND", 4) == 0) {
            break;
        }
        offset += 12u + (size_t)length;
    }

    if (color_type == 2u) {
        channels = 3u;
    } else if (color_type == 3u && palette_entries != 0u) {
        channels = 1u;
    } else if (color_type == 6u) {
        channels = 4u;
    } else {
        errno = ENOTSUP;
        goto out;
    }
    if ((size_t)width > SIZE_MAX / channels ||
        (size_t)height > SIZE_MAX / ((size_t)width * channels + 1u)) {
        errno = EOVERFLOW;
        goto out;
    }
    row_bytes = (size_t)width * channels;
    filtered_size = (row_bytes + 1u) * (size_t)height;
    filtered = malloc(filtered_size);
    raw = malloc(row_bytes * (size_t)height);
    if ((size_t)height > SIZE_MAX / ((size_t)width * 4u)) {
        errno = EOVERFLOW;
        goto out;
    }
    rgba = malloc((size_t)width * (size_t)height * 4u);
    if (!filtered || !raw || !rgba) {
        goto out;
    }
    inflated_size = (uLongf)filtered_size;
    if (uncompress(filtered, &inflated_size, idat, (uLong)idat_size) != Z_OK ||
        inflated_size != filtered_size ||
        unfilter_png(raw, filtered, width, height, channels) != 0) {
        if (errno == 0) {
            errno = EPROTO;
        }
        goto out;
    }

    for (size_t i = 0; i < (size_t)width * (size_t)height; ++i) {
        if (color_type == 3u) {
            unsigned index = raw[i];

            if (index >= palette_entries) {
                errno = EPROTO;
                goto out;
            }
            memcpy(rgba + i * 4u, palette[index], 4u);
        } else {
            rgba[i * 4u + 0u] = raw[i * channels + 0u];
            rgba[i * 4u + 1u] = raw[i * channels + 1u];
            rgba[i * 4u + 2u] = raw[i * channels + 2u];
            rgba[i * 4u + 3u] = color_type == 6u ?
                raw[i * channels + 3u] : 255u;
        }
    }

    image->width = (int)width;
    image->height = (int)height;
    image->rgba = rgba;
    rgba = NULL;
    rc = 0;

out:
    if (fp) {
        fclose(fp);
    }
    free(file_data);
    free(idat);
    free(filtered);
    free(raw);
    free(rgba);
    return rc;
}

void groad_image_destroy(struct groad_image *image)
{
    if (!image) {
        return;
    }
    free(image->rgba);
    memset(image, 0, sizeof(*image));
}
