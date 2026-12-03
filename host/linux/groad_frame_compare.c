#define _POSIX_C_SOURCE 200809L

#include <ctype.h>
#include <errno.h>
#include <getopt.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct ppm_image {
    uint8_t *pixels;
    uint32_t width;
    uint32_t height;
};

struct compare_options {
    const char *software_path;
    const char *fpga_path;
    uint64_t pixel_limit;
    uint32_t channel_tolerance;
    uint32_t select_count;
    uint32_t selection_threshold;
    const char *selection_output;
    bool watch_enabled;
    uint32_t watch_x;
    uint32_t watch_y;
    const char *watch_output;
};

struct selected_pixel {
    bool valid;
    uint32_t x;
    uint32_t y;
    uint32_t score;
    uint32_t max_delta;
    uint8_t software[3];
    uint8_t fpga[3];
};

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s [options] SOFTWARE.ppm FPGA.ppm\n"
            "\n"
            "Options:\n"
            "  --pixel-limit N         Allow at most N differing pixels\n"
            "  --channel-tolerance N   Ignore per-channel deltas <= N\n"
            "  --select-count N        Select up to N spatially distributed differing pixels\n"
            "  --selection-threshold N Require max channel delta > N for selection\n"
            "  --selection-output FILE Write selected pixels as x,y lines\n"
            "  --watch-pixel X,Y       Report exact RGB at a presentation-space pixel\n"
            "  --watch-output FILE     Write that observation as TSV (new file only)\n"
            "  -h, --help              Show this help\n",
            argv0);
}

static int parse_u64(const char *text, uint64_t *value)
{
    char *end = NULL;
    unsigned long long parsed;

    errno = 0;
    parsed = strtoull(text, &end, 0);
    if (errno != 0 || !end || end == text || text[0] == '-' ||
        *end != '\0') {
        errno = EINVAL;
        return -1;
    }
    *value = (uint64_t)parsed;
    return 0;
}

static int parse_pixel(const char *text, uint32_t *x, uint32_t *y)
{
    for (unsigned i = 0; i < 2; ++i) {
        char *end;
        unsigned long long value;

        if (!isdigit((unsigned char)*text)) return -1;
        errno = 0;
        value = strtoull(text, &end, 10);
        if (errno || value > UINT32_MAX || *end != (i == 0 ? ',' : '\0')) {
            return -1;
        }
        if (i == 0) {
            *x = (uint32_t)value;
            text = end + 1;
        } else {
            *y = (uint32_t)value;
        }
    }
    return 0;
}

static int parse_options(int argc, char **argv,
                         struct compare_options *options)
{
    static const struct option long_options[] = {
        {"pixel-limit", required_argument, NULL, 1000},
        {"channel-tolerance", required_argument, NULL, 1001},
        {"select-count", required_argument, NULL, 1002},
        {"selection-threshold", required_argument, NULL, 1003},
        {"selection-output", required_argument, NULL, 1004},
        {"watch-pixel", required_argument, NULL, 1005},
        {"watch-output", required_argument, NULL, 1006},
        {"help", no_argument, NULL, 'h'},
        {0, 0, 0, 0},
    };

    for (;;) {
        int option = getopt_long(argc, argv, "h", long_options, NULL);

        if (option == -1) {
            break;
        }
        switch (option) {
        case 1000:
            if (parse_u64(optarg, &options->pixel_limit) != 0) {
                fprintf(stderr, "Invalid pixel limit: %s\n", optarg);
                return -1;
            }
            break;
        case 1001: {
            uint64_t value;

            if (parse_u64(optarg, &value) != 0 || value > UINT8_MAX) {
                fprintf(stderr, "Invalid channel tolerance: %s\n", optarg);
                return -1;
            }
            options->channel_tolerance = (uint32_t)value;
            break;
        }
        case 1002: {
            uint64_t value;

            if (parse_u64(optarg, &value) != 0 || value == 0 ||
                value > 4096u) {
                fprintf(stderr, "Invalid selection count: %s\n", optarg);
                return -1;
            }
            options->select_count = (uint32_t)value;
            break;
        }
        case 1003: {
            uint64_t value;

            if (parse_u64(optarg, &value) != 0 || value > UINT8_MAX) {
                fprintf(stderr, "Invalid selection threshold: %s\n",
                        optarg);
                return -1;
            }
            options->selection_threshold = (uint32_t)value;
            break;
        }
        case 1004:
            options->selection_output = optarg;
            break;
        case 1005:
            if (parse_pixel(optarg, &options->watch_x, &options->watch_y) != 0) {
                fprintf(stderr, "Invalid watched pixel: %s\n", optarg);
                return -1;
            }
            options->watch_enabled = true;
            break;
        case 1006:
            options->watch_output = optarg;
            break;
        case 'h':
            usage(argv[0]);
            exit(0);
        default:
            return -1;
        }
    }
    if (argc - optind != 2) {
        return -1;
    }
    options->software_path = argv[optind];
    options->fpga_path = argv[optind + 1];
    if (options->selection_output && options->select_count == 0) {
        fprintf(stderr,
                "--selection-output requires --select-count\n");
        return -1;
    }
    if (options->watch_output && !options->watch_enabled) {
        fprintf(stderr, "--watch-output requires --watch-pixel\n");
        return -1;
    }
    return 0;
}

static int read_token(FILE *stream, char *token, size_t token_size)
{
    size_t length = 0;
    int ch;

    if (!stream || !token || token_size < 2) {
        errno = EINVAL;
        return -1;
    }
    for (;;) {
        ch = fgetc(stream);
        if (ch == '#') {
            while (ch != '\n' && ch != EOF) {
                ch = fgetc(stream);
            }
            continue;
        }
        if (ch == EOF || !isspace((unsigned char)ch)) {
            break;
        }
    }
    if (ch == EOF) {
        errno = EPROTO;
        return -1;
    }
    while (ch != EOF && !isspace((unsigned char)ch) && ch != '#') {
        if (length + 1 >= token_size) {
            errno = EOVERFLOW;
            return -1;
        }
        token[length++] = (char)ch;
        ch = fgetc(stream);
    }
    if (ch == '#') {
        while (ch != '\n' && ch != EOF) {
            ch = fgetc(stream);
        }
    }
    token[length] = '\0';
    return length ? 0 : -1;
}

static int parse_dimension(const char *token, uint32_t *value)
{
    uint64_t parsed;

    if (parse_u64(token, &parsed) != 0 || parsed == 0 ||
        parsed > UINT32_MAX) {
        errno = EPROTO;
        return -1;
    }
    *value = (uint32_t)parsed;
    return 0;
}

static void ppm_image_destroy(struct ppm_image *image)
{
    if (!image) {
        return;
    }
    free(image->pixels);
    memset(image, 0, sizeof(*image));
}

static int ppm_image_load(struct ppm_image *image, const char *path)
{
    char token[64];
    FILE *stream = NULL;
    size_t pixel_bytes;
    int saved_errno = 0;

    memset(image, 0, sizeof(*image));
    stream = fopen(path, "rb");
    if (!stream) {
        return -1;
    }
    if (read_token(stream, token, sizeof(token)) != 0 ||
        strcmp(token, "P6") != 0 ||
        read_token(stream, token, sizeof(token)) != 0 ||
        parse_dimension(token, &image->width) != 0 ||
        read_token(stream, token, sizeof(token)) != 0 ||
        parse_dimension(token, &image->height) != 0 ||
        read_token(stream, token, sizeof(token)) != 0 ||
        strcmp(token, "255") != 0 ||
        (size_t)image->width > SIZE_MAX / image->height / 3u) {
        saved_errno = EPROTO;
        goto fail;
    }
    pixel_bytes = (size_t)image->width * image->height * 3u;
    image->pixels = malloc(pixel_bytes);
    if (!image->pixels) {
        saved_errno = errno;
        goto fail;
    }
    if (fread(image->pixels, 1, pixel_bytes, stream) != pixel_bytes) {
        saved_errno = ferror(stream) && errno ? errno : EPROTO;
        goto fail;
    }
    if (fclose(stream) != 0) {
        saved_errno = errno;
        stream = NULL;
        goto fail;
    }
    return 0;

fail:
    if (stream) {
        fclose(stream);
    }
    ppm_image_destroy(image);
    errno = saved_errno ? saved_errno : EIO;
    return -1;
}

static uint32_t channel_delta(uint8_t a, uint8_t b)
{
    return a >= b ? (uint32_t)a - b : (uint32_t)b - a;
}

static uint32_t ceil_sqrt_u32(uint32_t value)
{
    uint32_t root = 1;

    while ((uint64_t)root * root < value) {
        root++;
    }
    return root;
}

static int report_watched_pixel(const struct compare_options *options,
                                const struct ppm_image *software,
                                const struct ppm_image *fpga)
{
    size_t offset = ((size_t)options->watch_y * software->width +
                     options->watch_x) * 3u;
    const uint8_t *s = software->pixels + offset;
    const uint8_t *f = fpga->pixels + offset;
    uint32_t max_delta = 0;

    for (unsigned i = 0; i < 3; ++i) {
        uint32_t delta = channel_delta(s[i], f[i]);
        if (delta > max_delta) max_delta = delta;
    }
    printf("WATCH_PIXEL %u,%u software=%02x%02x%02x fpga=%02x%02x%02x "
           "max_delta=%u different=%u tolerance=0 (full-frame result unchanged)\n",
           options->watch_x, options->watch_y, s[0], s[1], s[2],
           f[0], f[1], f[2], max_delta, max_delta != 0);
    if (options->watch_output) {
        FILE *stream = fopen(options->watch_output, "wx");
        int failed;

        if (!stream) return -1;
        failed = fprintf(stream, "x\ty\tsoftware_rgb\tfpga_rgb\tmax_delta\tdifferent\n"
                         "%u\t%u\t%02x%02x%02x\t%02x%02x%02x\t%u\t%u\n",
                         options->watch_x, options->watch_y, s[0], s[1], s[2],
                         f[0], f[1], f[2], max_delta, max_delta != 0) < 0;
        if (fclose(stream) != 0) failed = 1;
        if (failed) return -1;
    }
    return 0;
}

static int selected_pixel_compare(const void *left, const void *right)
{
    const struct selected_pixel *a = left;
    const struct selected_pixel *b = right;

    if (a->score != b->score) {
        return a->score < b->score ? 1 : -1;
    }
    if (a->y != b->y) {
        return a->y < b->y ? -1 : 1;
    }
    if (a->x != b->x) {
        return a->x < b->x ? -1 : 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct compare_options options = {.selection_threshold = 16u};
    struct ppm_image software;
    struct ppm_image fpga;
    uint64_t total_delta[3] = {0};
    uint32_t maximum_delta[3] = {0};
    uint64_t different_pixels = 0;
    uint32_t min_x = UINT32_MAX;
    uint32_t min_y = UINT32_MAX;
    uint32_t max_x = 0;
    uint32_t max_y = 0;
    uint64_t pixel_count;
    struct selected_pixel *selection_cells = NULL;
    uint32_t selection_columns = 0;
    uint32_t selection_rows = 0;
    uint32_t selection_cell_count = 0;
    uint32_t selected_count = 0;
    int rc;

    if (parse_options(argc, argv, &options) != 0) {
        usage(argv[0]);
        return 2;
    }
    if (ppm_image_load(&software, options.software_path) != 0) {
        fprintf(stderr, "Cannot read %s: %s\n", options.software_path,
                strerror(errno));
        return 2;
    }
    if (ppm_image_load(&fpga, options.fpga_path) != 0) {
        fprintf(stderr, "Cannot read %s: %s\n", options.fpga_path,
                strerror(errno));
        ppm_image_destroy(&software);
        return 2;
    }
    if (software.width != fpga.width || software.height != fpga.height) {
        fprintf(stderr, "Frame size mismatch: software=%ux%u fpga=%ux%u\n",
                software.width, software.height, fpga.width, fpga.height);
        ppm_image_destroy(&fpga);
        ppm_image_destroy(&software);
        return 2;
    }
    if (options.watch_enabled && (options.watch_x >= software.width ||
                                  options.watch_y >= software.height)) {
        fprintf(stderr, "Watched pixel %u,%u is outside %ux%u\n",
                options.watch_x, options.watch_y, software.width, software.height);
        ppm_image_destroy(&fpga);
        ppm_image_destroy(&software);
        return 2;
    }

    pixel_count = (uint64_t)software.width * software.height;
    if (options.select_count != 0) {
        selection_columns = ceil_sqrt_u32(options.select_count);
        selection_rows = (options.select_count + selection_columns - 1u) /
                         selection_columns;
        selection_cell_count = selection_columns * selection_rows;
        selection_cells = calloc(selection_cell_count,
                                 sizeof(*selection_cells));
        if (!selection_cells) {
            fprintf(stderr, "Cannot allocate pixel selection grid\n");
            ppm_image_destroy(&fpga);
            ppm_image_destroy(&software);
            return 2;
        }
    }
    for (uint64_t pixel = 0; pixel < pixel_count; ++pixel) {
        bool differs = false;
        uint32_t score = 0;
        uint32_t pixel_max_delta = 0;

        for (uint32_t channel = 0; channel < 3; ++channel) {
            uint32_t delta = channel_delta(
                software.pixels[pixel * 3u + channel],
                fpga.pixels[pixel * 3u + channel]);

            total_delta[channel] += delta;
            if (delta > maximum_delta[channel]) {
                maximum_delta[channel] = delta;
            }
            score += delta;
            if (delta > pixel_max_delta) {
                pixel_max_delta = delta;
            }
            differs |= delta > options.channel_tolerance;
        }
        if (differs) {
            uint32_t x = (uint32_t)(pixel % software.width);
            uint32_t y = (uint32_t)(pixel / software.width);

            different_pixels++;
            if (x < min_x) min_x = x;
            if (y < min_y) min_y = y;
            if (x > max_x) max_x = x;
            if (y > max_y) max_y = y;

            if (selection_cells &&
                pixel_max_delta > options.selection_threshold) {
                uint32_t cell_x = (uint32_t)(
                    (uint64_t)x * selection_columns / software.width);
                uint32_t cell_y = (uint32_t)(
                    (uint64_t)y * selection_rows / software.height);
                uint32_t cell_index;
                struct selected_pixel *candidate;

                if (cell_x >= selection_columns) {
                    cell_x = selection_columns - 1u;
                }
                if (cell_y >= selection_rows) {
                    cell_y = selection_rows - 1u;
                }
                cell_index = cell_y * selection_columns + cell_x;
                candidate = &selection_cells[cell_index];
                if (!candidate->valid || score > candidate->score) {
                    candidate->valid = true;
                    candidate->x = x;
                    candidate->y = y;
                    candidate->score = score;
                    candidate->max_delta = pixel_max_delta;
                    memcpy(candidate->software,
                           &software.pixels[pixel * 3u], 3u);
                    memcpy(candidate->fpga,
                           &fpga.pixels[pixel * 3u], 3u);
                }
            }
        }
    }

    printf("Frame delta: size=%ux%u different_pixels=%" PRIu64
           "/%" PRIu64 " ratio=%.6f%% pixel_limit=%" PRIu64
           " channel_tolerance=%u\n",
           software.width, software.height, different_pixels, pixel_count,
           pixel_count ? 100.0 * (double)different_pixels /
               (double)pixel_count : 0.0,
           options.pixel_limit, options.channel_tolerance);
    printf("Frame delta RGB: mean_abs=(%.6f,%.6f,%.6f) max=(%u,%u,%u)\n",
           pixel_count ? (double)total_delta[0] / (double)pixel_count : 0.0,
           pixel_count ? (double)total_delta[1] / (double)pixel_count : 0.0,
           pixel_count ? (double)total_delta[2] / (double)pixel_count : 0.0,
           maximum_delta[0], maximum_delta[1], maximum_delta[2]);
    if (different_pixels) {
        printf("Frame delta bbox: x=%u..%u y=%u..%u\n",
               min_x, max_x, min_y, max_y);
    } else {
        printf("Frame delta bbox: none\n");
    }

    if (selection_cells) {
        FILE *selection_stream = NULL;

        for (uint32_t i = 0; i < selection_cell_count; ++i) {
            if (selection_cells[i].valid) {
                selection_cells[selected_count++] = selection_cells[i];
            }
        }
        qsort(selection_cells, selected_count, sizeof(*selection_cells),
              selected_pixel_compare);
        if (selected_count > options.select_count) {
            selected_count = options.select_count;
        }
        if (options.selection_output) {
            selection_stream = fopen(options.selection_output, "w");
            if (!selection_stream) {
                fprintf(stderr, "Cannot write %s: %s\n",
                        options.selection_output, strerror(errno));
                free(selection_cells);
                ppm_image_destroy(&fpga);
                ppm_image_destroy(&software);
                return 2;
            }
        }
        printf("Frame probe selection: selected=%u requested=%u "
               "grid=%ux%u threshold=%u\n",
               selected_count, options.select_count,
               selection_columns, selection_rows,
               options.selection_threshold);
        for (uint32_t i = 0; i < selected_count; ++i) {
            const struct selected_pixel *pixel = &selection_cells[i];

            printf("FRAGMENT_PIXEL %u,%u score=%u max_delta=%u "
                   "software=%02x%02x%02x fpga=%02x%02x%02x\n",
                   pixel->x, pixel->y, pixel->score, pixel->max_delta,
                   pixel->software[0], pixel->software[1],
                   pixel->software[2], pixel->fpga[0], pixel->fpga[1],
                   pixel->fpga[2]);
            if (selection_stream) {
                fprintf(selection_stream, "%u,%u\n", pixel->x, pixel->y);
            }
        }
        if (selection_stream && fclose(selection_stream) != 0) {
            fprintf(stderr, "Cannot finish %s: %s\n",
                    options.selection_output, strerror(errno));
            free(selection_cells);
            ppm_image_destroy(&fpga);
            ppm_image_destroy(&software);
            return 2;
        }
        if (selected_count == 0) {
            printf("No pixels exceeded selection threshold %u; "
                   "full-frame comparison still determines the result.\n",
                   options.selection_threshold);
        }
    }

    if (options.watch_enabled && report_watched_pixel(&options, &software, &fpga) != 0) {
        fprintf(stderr, "Cannot write watched-pixel evidence: %s\n", strerror(errno));
        free(selection_cells);
        ppm_image_destroy(&fpga);
        ppm_image_destroy(&software);
        return 2;
    }
    rc = different_pixels > options.pixel_limit ? 1 : 0;
    printf("%s: frame difference is %s configured limit.\n",
           rc ? "FAIL" : "PASS", rc ? "above" : "within");
    free(selection_cells);
    ppm_image_destroy(&fpga);
    ppm_image_destroy(&software);
    return rc;
}
