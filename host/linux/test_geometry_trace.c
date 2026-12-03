#define _POSIX_C_SOURCE 200809L
#include "mygpu_geometry_trace.h"

#include <errno.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static int write_trace(const char *path,
                       enum mygpu_geometry_trace_backend backend,
                       const struct mygpu_geometry_triangle *triangle,
                       unsigned scale)
{
    struct mygpu_geometry_trace_writer *writer;

    if (mygpu_geometry_trace_writer_open_scaled(&writer, path, backend,
                                                640, 480, scale, 7) != 0 ||
        mygpu_geometry_trace_writer_append(writer, triangle) != 0 ||
        mygpu_geometry_trace_writer_close(writer) != 0) {
        return -1;
    }
    return 0;
}

static int corrupt_field(const char *path, long offset, uint32_t value)
{
    FILE *file = fopen(path, "r+b");
    int rc;
    if (!file) return -1;
    rc = fseek(file, offset, SEEK_SET) != 0 ||
        fwrite(&value, sizeof(value), 1, file) != 1;
    return fclose(file) != 0 || rc ? -1 : 0;
}

static int compare_traces_capture(const char *software, const char *fpga,
                                  char *output, size_t output_size)
{
    FILE *capture = output ? tmpfile() : NULL;
    pid_t pid;
    int status;

    if (output && (!capture || !output_size)) {
        if (capture) fclose(capture);
        return -1;
    }
    pid = fork();
    if (pid < 0) {
        if (capture) fclose(capture);
        return -1;
    }
    if (pid == 0) {
        if (capture && dup2(fileno(capture), STDOUT_FILENO) < 0) _exit(126);
        execl("./groad_geometry_compare", "groad_geometry_compare",
              software, fpga, (char *)NULL);
        _exit(127);
    }
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status)) {
        if (capture) fclose(capture);
        return -1;
    }
    if (capture) {
        rewind(capture);
        size_t size = fread(output, 1, output_size - 1, capture);
        output[size] = '\0';
        fclose(capture);
    }
    return WEXITSTATUS(status);
}

static int compare_traces(const char *software, const char *fpga)
{
    return compare_traces_capture(software, fpga, NULL, 0);
}

static int test_candidate_decode(void)
{
    struct mygpu_geometry_vertex vertex = {
        .u_over_w = INT32_MIN, .v_over_w = INT32_MAX, .inv_w = -1,
        /* Literal screen-token words: U=-65536, V=65535, IW=-1. */
        .reserved0 = 0xffff0000u, .reserved1 = 0xf81ffffdu,
    };
    struct mygpu_geometry_varying_candidate candidate;

    if (sizeof(vertex) != 32 ||
        !mygpu_geometry_varying_candidate_decode(&vertex, &candidate) ||
        candidate.u_delta != -65536 || candidate.v_delta != 65535 ||
        candidate.inv_w_delta != -1 ||
        candidate.u != -INT64_C(549755879424) ||
        candidate.v != INT64_C(549755879167) || candidate.inv_w != -257) {
        fprintf(stderr, "signed17 candidate extrema/wide reconstruction failed\n");
        return 1;
    }
    vertex.reserved0 = 0x0000ffffu;
    vertex.reserved1 = 0xf8180002u;
    if (!mygpu_geometry_varying_candidate_decode(&vertex, &candidate) ||
        candidate.u_delta != 65535 || candidate.v_delta != -65536 ||
        candidate.inv_w_delta != 0) {
        fprintf(stderr, "signed17 cross-word field decoding failed\n");
        return 1;
    }
    const uint32_t invalid_high[] = {
        0u, 0xf8280002u, /* Legacy/unknown tag, even with available set. */
        0xf8100002u,    /* Correct tag but availability is clear. */
    };
    for (unsigned i = 0; i < sizeof(invalid_high) / sizeof(invalid_high[0]); ++i) {
        vertex.reserved1 = invalid_high[i];
        if (mygpu_geometry_varying_candidate_decode(&vertex, &candidate) ||
            candidate.u_delta || candidate.v_delta || candidate.inv_w_delta ||
            candidate.u || candidate.v || candidate.inv_w) {
            fprintf(stderr, "unavailable candidate was exposed or retained\n");
            return 1;
        }
    }
    vertex.reserved0 = 0;
    vertex.reserved1 = 0xf8180000u;
    if (!mygpu_geometry_varying_candidate_decode(&vertex, &candidate) ||
        candidate.u_delta || candidate.v_delta || candidate.inv_w_delta) {
        fprintf(stderr, "zero-delta candidate was incorrectly unavailable\n");
        return 1;
    }
    return 0;
}

int main(void)
{
    struct mygpu_geometry_triangle triangle = {
        .vertices = {
            {.x = 10, .y = 20, .z = 1000, .inv_w = 65536,
             .color = 0xff102030},
            {.x = 30, .y = 40, .z = 2000, .u_over_w = 32768,
             .inv_w = 65536, .color = 0xff405060},
            {.x = 50, .y = 60, .z = 3000, .v_over_w = 32768,
             .inv_w = 65536, .color = 0xff708090},
        },
        .primitive = {
            .pipeline_state = 0x12345678,
            .color = 0xff102030,
            .flags = 1,
        },
    };
    char software[128];
    char fpga[128];
    char output[8192];
    int rc;

    if (test_candidate_decode()) return 1;
    snprintf(software, sizeof(software), "/tmp/groad-geometry-sw-%ld.ggeo",
             (long)getpid());
    snprintf(fpga, sizeof(fpga), "/tmp/groad-geometry-fpga-%ld.ggeo",
             (long)getpid());
    if (write_trace(software, MYGPU_GEOMETRY_TRACE_SOFTWARE,
                    &triangle, 1) != 0 ||
        write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 1) != 0) {
        perror("write geometry trace");
        return 1;
    }
    rc = compare_traces(software, fpga);
    if (rc != 0) {
        fprintf(stderr, "identical geometry traces returned %d\n", rc);
        return 1;
    }

    triangle.vertices[0].reserved0 = 0xffff0000u;
    triangle.vertices[0].reserved1 = 0xf81ffffdu;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 1) != 0 ||
        compare_traces_capture(software, fpga, output, sizeof(output)) != 0 ||
        !strstr(output, "Varying candidates available: software=0 fpga=1") ||
        !strstr(output, "comparison uses legacy 32-bit attributes") ||
        !strstr(output, "candidate availability does not confirm setup selection")) {
        fprintf(stderr, "optional candidate changed legacy comparison or was hidden\n");
        return 1;
    }
    triangle.vertices[0].x += 2;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 1) != 0 ||
        compare_traces_capture(software, fpga, output, sizeof(output)) != 1 ||
        !strstr(output, "software v0: varying candidate unavailable") ||
        !strstr(output, "fpga v0: varying candidate available; delta=(-65536,65535,-1)") ||
        !strstr(output, "legacy*256+delta=(-65536,65535,16777215) selection=unknown")) {
        fprintf(stderr, "candidate mismatch diagnostic failed\n");
        return 1;
    }
    triangle.vertices[0].x -= 2;
    triangle.vertices[0].reserved0 = 0;
    triangle.vertices[0].reserved1 = 0;

    for (unsigned i = 0; i < 3; ++i) {
        triangle.vertices[i].x /= 2;
        triangle.vertices[i].y /= 2;
    }
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        compare_traces(software, fpga) != 0) {
        fprintf(stderr, "equivalent 1x/2x geometry did not match\n");
        return 1;
    }
    if (write_trace(software, MYGPU_GEOMETRY_TRACE_SOFTWARE,
                    &triangle, 2) != 0 ||
        compare_traces(software, fpga) != 0) {
        fprintf(stderr, "identical 2x geometry did not match\n");
        return 1;
    }
    triangle.vertices[1].x += 2;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0) {
        perror("rewrite geometry trace");
        return 1;
    }
    rc = compare_traces(software, fpga);
    if (rc != 1) {
        fprintf(stderr, "different geometry traces returned %d\n", rc);
        return 1;
    }
    triangle.vertices[1].x -= 2;
    triangle.primitive.flags ^= 1u;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        compare_traces(software, fpga) != 1) {
        fprintf(stderr, "primitive mismatch hidden by scaling\n");
        return 1;
    }
    triangle.primitive.flags ^= 1u;
    triangle.vertices[0].color ^= 1u;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        compare_traces(software, fpga) != 1) {
        fprintf(stderr, "color mismatch hidden by scaling\n");
        return 1;
    }
    triangle.vertices[0].color ^= 1u;
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        corrupt_field(fpga, offsetof(struct mygpu_geometry_trace_header,
                                     render_scale), 0) != 0 ||
        compare_traces(software, fpga) != 2) {
        fprintf(stderr, "missing scale was not rejected\n");
        return 1;
    }
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        corrupt_field(fpga, offsetof(struct mygpu_geometry_trace_header,
                                     render_width), 640) != 0 ||
        compare_traces(software, fpga) != 2) {
        fprintf(stderr, "inconsistent render dimensions were not rejected\n");
        return 1;
    }
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        corrupt_field(fpga, offsetof(struct mygpu_geometry_trace_header,
                                     version), (64u << 16) | 2u) != 0 ||
        compare_traces(software, fpga) != 2) {
        fprintf(stderr, "ambiguous legacy trace was not rejected\n");
        return 1;
    }
    if (write_trace(fpga, MYGPU_GEOMETRY_TRACE_FPGA, &triangle, 2) != 0 ||
        corrupt_field(fpga, 64, 123456u) != 0 ||
        compare_traces(software, fpga) != 2) {
        fprintf(stderr, "corrupted payload was not rejected\n");
        return 1;
    }
    unlink(fpga);
    unlink(software);
    puts("PASS geometry trace scaling, mismatch detection, candidate metadata and validation");
    return 0;
}
