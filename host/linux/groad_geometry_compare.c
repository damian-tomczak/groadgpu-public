#include "mygpu_geometry_trace.h"

#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define FNV64_OFFSET 1469598103934665603ull
#define FNV64_PRIME 1099511628211ull

#define XY_TOLERANCE 1
#define Z_TOLERANCE 4096
#define UV_TOLERANCE 8
#define INV_W_TOLERANCE 4

struct geometry_file {
    struct mygpu_geometry_trace_header header;
    struct mygpu_geometry_triangle *triangles;
    const char *path;
};

struct geometry_delta {
    uint64_t x;
    uint64_t y;
    uint64_t z;
    uint64_t u_over_w;
    uint64_t v_over_w;
    uint64_t inv_w;
};

_Static_assert(sizeof(struct mygpu_geometry_trace_header) == 64,
               "geometry trace header ABI");
_Static_assert(sizeof(struct mygpu_geometry_triangle) == 112,
               "geometry trace record ABI");

static uint64_t hash_bytes(const void *data, size_t size)
{
    const unsigned char *bytes = data;
    uint64_t hash = FNV64_OFFSET;

    for (size_t i = 0; i < size; ++i) {
        hash ^= bytes[i];
        hash *= FNV64_PRIME;
    }
    return hash;
}

static uint64_t abs_delta(int64_t a, int64_t b)
{
    return a >= b ? (uint64_t)(a - b) : (uint64_t)(b - a);
}

static void geometry_file_close(struct geometry_file *file)
{
    free(file->triangles);
    memset(file, 0, sizeof(*file));
}

static int geometry_file_open(struct geometry_file *file, const char *path)
{
    struct stat st;
    FILE *stream = NULL;
    uint64_t payload_size;
    uint64_t expected_size;
    int saved_errno = 0;

    memset(file, 0, sizeof(*file));
    file->path = path;
    if (stat(path, &st) != 0 || st.st_size < 0) {
        return -1;
    }
    stream = fopen(path, "rb");
    if (!stream) {
        return -1;
    }
    if (fread(&file->header, sizeof(file->header), 1, stream) != 1) {
        saved_errno = ferror(stream) && errno ? errno : EPROTO;
        goto fail;
    }
    if (file->header.magic == MYGPU_GEOMETRY_TRACE_MAGIC &&
        file->header.version < MYGPU_GEOMETRY_TRACE_VERSION) {
        fprintf(stderr, "%s: legacy geometry trace has no explicit render "
                "scale; capture it again with the updated UMD.\n", path);
        saved_errno = EPROTONOSUPPORT;
        goto fail;
    }
    if (file->header.magic != MYGPU_GEOMETRY_TRACE_MAGIC ||
        file->header.version != MYGPU_GEOMETRY_TRACE_VERSION ||
        file->header.header_size != sizeof(file->header) ||
        file->header.record_size != sizeof(struct mygpu_geometry_triangle) ||
        !file->header.width || !file->header.height ||
        (file->header.render_scale != 1u &&
         file->header.render_scale != 2u) ||
        file->header.width % file->header.render_scale ||
        file->header.height % file->header.render_scale ||
        file->header.render_width !=
            file->header.width / file->header.render_scale ||
        file->header.render_height !=
            file->header.height / file->header.render_scale ||
        (file->header.backend != MYGPU_GEOMETRY_TRACE_SOFTWARE &&
         file->header.backend != MYGPU_GEOMETRY_TRACE_FPGA)) {
        saved_errno = EPROTO;
        goto fail;
    }
    payload_size = (uint64_t)file->header.triangle_count *
        sizeof(struct mygpu_geometry_triangle);
    expected_size = sizeof(file->header) + payload_size;
    if (expected_size < payload_size ||
        (uint64_t)st.st_size != expected_size ||
        payload_size > SIZE_MAX) {
        saved_errno = EPROTO;
        goto fail;
    }
    if (payload_size) {
        file->triangles = malloc((size_t)payload_size);
        if (!file->triangles) {
            saved_errno = errno;
            goto fail;
        }
        if (fread(file->triangles, (size_t)payload_size, 1, stream) != 1) {
            saved_errno = ferror(stream) && errno ? errno : EPROTO;
            goto fail;
        }
    }
    if (hash_bytes(file->triangles, (size_t)payload_size) !=
        file->header.payload_hash) {
        saved_errno = EBADMSG;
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
    geometry_file_close(file);
    errno = saved_errno ? saved_errno : EIO;
    return -1;
}

static bool vertex_matches(const struct mygpu_geometry_vertex *software,
                           const struct mygpu_geometry_vertex *fpga,
                           uint32_t software_scale, uint32_t fpga_scale,
                           struct geometry_delta *maximum)
{
    uint32_t scale = software_scale > fpga_scale ? software_scale : fpga_scale;
    /* Compare in presentation coordinates, retaining one render-grid LSB. */
    uint64_t x = abs_delta((int64_t)software->x * software_scale,
                           (int64_t)fpga->x * fpga_scale);
    uint64_t y = abs_delta((int64_t)software->y * software_scale,
                           (int64_t)fpga->y * fpga_scale);
    uint64_t z = abs_delta(software->z, fpga->z);
    uint64_t u = abs_delta(software->u_over_w, fpga->u_over_w);
    uint64_t v = abs_delta(software->v_over_w, fpga->v_over_w);
    uint64_t inv_w = abs_delta(software->inv_w, fpga->inv_w);

    if (x > maximum->x) maximum->x = x;
    if (y > maximum->y) maximum->y = y;
    if (z > maximum->z) maximum->z = z;
    if (u > maximum->u_over_w) maximum->u_over_w = u;
    if (v > maximum->v_over_w) maximum->v_over_w = v;
    if (inv_w > maximum->inv_w) maximum->inv_w = inv_w;
    return x <= XY_TOLERANCE * scale && y <= XY_TOLERANCE * scale &&
           z <= Z_TOLERANCE && u <= UV_TOLERANCE &&
           v <= UV_TOLERANCE && inv_w <= INV_W_TOLERANCE &&
           software->color == fpga->color;
}

static void print_triangle(const char *label,
                           const struct mygpu_geometry_triangle *triangle)
{
    printf("%s primitive: pipeline=0x%08x color=0x%08x flags=0x%08x\n",
           label, triangle->primitive.pipeline_state,
           triangle->primitive.color, triangle->primitive.flags);
    for (unsigned i = 0; i < 3; ++i) {
        const struct mygpu_geometry_vertex *v = &triangle->vertices[i];
        struct mygpu_geometry_varying_candidate candidate;

        printf("%s v%u: xy_q12_4=(%d,%d) xy=(%.4f,%.4f) "
               "z=%d u/w=%d v/w=%d 1/w=%d color=0x%08x\n",
               label, i, v->x, v->y,
               (double)v->x / (double)MYGPU_GEOMETRY_SCREEN_SCALE,
               (double)v->y / (double)MYGPU_GEOMETRY_SCREEN_SCALE,
               v->z, v->u_over_w, v->v_over_w, v->inv_w, v->color);
        if (mygpu_geometry_varying_candidate_decode(v, &candidate)) {
            printf("%s v%u: varying candidate available; "
                   "delta=(%" PRId32 ",%" PRId32 ",%" PRId32 ") "
                   "legacy*256+delta=(%" PRId64 ",%" PRId64 ",%" PRId64 ") "
                   "selection=unknown\n", label, i, candidate.u_delta,
                   candidate.v_delta, candidate.inv_w_delta, candidate.u,
                   candidate.v, candidate.inv_w);
        } else {
            printf("%s v%u: varying candidate unavailable\n", label, i);
        }
    }
}

static uint64_t varying_candidate_count(const struct geometry_file *file)
{
    uint64_t count = 0;
    struct mygpu_geometry_varying_candidate candidate;

    for (uint32_t i = 0; i < file->header.triangle_count; ++i) {
        for (unsigned j = 0; j < 3; ++j) {
            count += mygpu_geometry_varying_candidate_decode(
                &file->triangles[i].vertices[j], &candidate);
        }
    }
    return count;
}

int main(int argc, char **argv)
{
    struct geometry_file software;
    struct geometry_file fpga;
    struct geometry_delta maximum = {0};
    uint32_t common_count;
    uint32_t mismatched = 0;
    uint32_t first_mismatch = UINT32_MAX;

    if (argc == 3 && (strcmp(argv[1], "--print-render-scale") == 0 ||
                      strcmp(argv[1], "--print-setup-bytes") == 0)) {
        if (geometry_file_open(&fpga, argv[2]) != 0) {
            fprintf(stderr, "Cannot read geometry trace %s: %s\n",
                    argv[2], strerror(errno));
            return 2;
        }
        if (strcmp(argv[1], "--print-setup-bytes") == 0) {
            /* Current streaming renderer: 256-byte records at 0x91000000,
             * ending before tile lists at 0x95000000. No arbitrary DDR read. */
            uint64_t bytes = (uint64_t)fpga.header.triangle_count * 256u;
            if (fpga.header.backend != MYGPU_GEOMETRY_TRACE_FPGA ||
                bytes > UINT64_C(0x04000000)) {
                fprintf(stderr, "Not an FPGA geometry trace within the setup arena\n");
                geometry_file_close(&fpga);
                return 2;
            }
            printf("%" PRIu64 "\n", bytes);
        } else {
            printf("%u\n", fpga.header.render_scale);
        }
        geometry_file_close(&fpga);
        return 0;
    }
    if (argc != 3) {
        fprintf(stderr, "Usage: %s SOFTWARE.ggeo FPGA.ggeo\n"
                "       %s --print-render-scale TRACE.ggeo\n"
                "       %s --print-setup-bytes FPGA.ggeo\n", argv[0], argv[0], argv[0]);
        return 2;
    }
    if (geometry_file_open(&software, argv[1]) != 0) {
        fprintf(stderr, "Cannot read geometry trace %s: %s\n",
                argv[1], strerror(errno));
        return 2;
    }
    if (geometry_file_open(&fpga, argv[2]) != 0) {
        fprintf(stderr, "Cannot read geometry trace %s: %s\n",
                argv[2], strerror(errno));
        geometry_file_close(&software);
        return 2;
    }

    printf("Geometry trace software: triangles=%u hash=0x%016" PRIx64
           " size=%ux%u\n",
           software.header.triangle_count, software.header.payload_hash,
           software.header.width, software.header.height);
    printf("Geometry trace FPGA:     triangles=%u hash=0x%016" PRIx64
           " size=%ux%u cookie=%" PRIu64 "\n",
           fpga.header.triangle_count, fpga.header.payload_hash,
           fpga.header.width, fpga.header.height, fpga.header.user_cookie);
    printf("Geometry render grids: software=%ux%u scale=%u "
           "fpga=%ux%u scale=%u; XY deltas use presentation Q12.4\n",
           software.header.render_width, software.header.render_height,
           software.header.render_scale,
           fpga.header.render_width, fpga.header.render_height,
           fpga.header.render_scale);
    printf("Varying candidates available: software=%" PRIu64 " fpga=%" PRIu64
           "; comparison uses legacy 32-bit attributes and unchanged "
           "tolerances; candidate availability does not confirm setup "
           "selection.\n", varying_candidate_count(&software),
           varying_candidate_count(&fpga));
    if (software.header.width != fpga.header.width ||
        software.header.height != fpga.header.height) {
        fprintf(stderr, "FAIL: incompatible presentation dimensions\n");
        geometry_file_close(&fpga);
        geometry_file_close(&software);
        return 1;
    }

    common_count = software.header.triangle_count < fpga.header.triangle_count ?
        software.header.triangle_count : fpga.header.triangle_count;
    for (uint32_t i = 0; i < common_count; ++i) {
        const struct mygpu_geometry_triangle *sw = &software.triangles[i];
        const struct mygpu_geometry_triangle *hw = &fpga.triangles[i];
        bool matches =
            sw->primitive.pipeline_state == hw->primitive.pipeline_state &&
            sw->primitive.color == hw->primitive.color &&
            sw->primitive.flags == hw->primitive.flags;

        for (unsigned vertex = 0; vertex < 3; ++vertex) {
            matches &= vertex_matches(&sw->vertices[vertex],
                                      &hw->vertices[vertex],
                                      software.header.render_scale,
                                      fpga.header.render_scale, &maximum);
        }
        if (!matches) {
            mismatched++;
            if (first_mismatch == UINT32_MAX) {
                first_mismatch = i;
            }
        }
    }
    if (software.header.triangle_count != fpga.header.triangle_count) {
        mismatched += software.header.triangle_count > fpga.header.triangle_count ?
            software.header.triangle_count - fpga.header.triangle_count :
            fpga.header.triangle_count - software.header.triangle_count;
        if (first_mismatch == UINT32_MAX) {
            first_mismatch = common_count;
        }
    }

    printf("Geometry delta maxima: x_q12_4=%" PRIu64
           " y_q12_4=%" PRIu64
           " z=%" PRIu64 " u/w=%" PRIu64 " v/w=%" PRIu64
           " 1/w=%" PRIu64 "\n",
           maximum.x, maximum.y, maximum.z, maximum.u_over_w,
           maximum.v_over_w, maximum.inv_w);
    if (mismatched == 0 &&
        software.header.width == fpga.header.width &&
        software.header.height == fpga.header.height) {
        printf("PASS: post-clipping geometry streams match within "
               "render_xy_q12_4=%d z=%d uv=%d inv_w=%d tolerances.\n",
               XY_TOLERANCE, Z_TOLERANCE, UV_TOLERANCE,
               INV_W_TOLERANCE);
        geometry_file_close(&fpga);
        geometry_file_close(&software);
        return 0;
    }

    printf("FAIL: mismatched geometry records=%u first=%u\n",
           mismatched, first_mismatch);
    if (first_mismatch < common_count) {
        print_triangle("software", &software.triangles[first_mismatch]);
        print_triangle("fpga", &fpga.triangles[first_mismatch]);
    } else {
        printf("First mismatch is the end of the shorter stream.\n");
    }
    geometry_file_close(&fpga);
    geometry_file_close(&software);
    return 1;
}
