#!/usr/bin/env python3
"""Run production KMD command patching against native and legacy target cases.

Only unrelated geometry/texture validation is mocked. No DRM node, FPGA or
kernel module is opened; ASan/UBSan check the extracted C command parser.
"""
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DMA = ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma"


def function(source, name):
    start = re.search(r"^static int " + re.escape(name) + r"\(", source, re.M)
    if not start:
        raise AssertionError(f"Production function missing: {name}")
    opening = source.index("{", start.start())
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start.start():end]


STUBS = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include "groad_raster_caps.h"
typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int32_t s32;
#define ALIGN(value, alignment) (((value) + (alignment) - 1u) & ~((alignment) - 1u))
struct groad_job {
    u8 *command_cpu;
    u32 command_size, width, height, stride, vertex_size, index_size;
    u32 texture_desc_size;
    bool geometry_trace, model_geometry_mode;
};
static u32 get_unaligned_le32(const u8 *p) {
    return (u32)p[0] | (u32)p[1] << 8 | (u32)p[2] << 16 | (u32)p[3] << 24;
}
static u64 get_unaligned_le64(const u8 *p) {
    return (u64)get_unaligned_le32(p) | (u64)get_unaligned_le32(p + 4) << 32;
}
static void put_unaligned_le32(u32 value, u8 *p) {
    for (unsigned i = 0; i < 4; i++) p[i] = value >> (i * 8);
}
static void put_unaligned_le64(u64 value, u8 *p) {
    for (unsigned i = 0; i < 8; i++) p[i] = value >> (i * 8);
}
static int groad_validate_model_draw_data(struct groad_job *job, u32 vertices,
                                         u32 draws, u32 generated, u32 textures) {
    assert(job && vertices == 3 && draws == 1 && generated == 3 && !textures);
    return 0;
}
static int groad_validate_index_data(struct groad_job *job, u32 vertices,
                                    u32 indices, u32 textures) {
    (void)job; (void)vertices; (void)indices; (void)textures;
    assert(!"Native test unexpectedly used legacy screen geometry");
    return -EINVAL;
}
static int groad_validate_and_patch_texture_descriptors(struct groad_job *job,
                                                        u64 texture) {
    assert(job && !job->texture_desc_size && !texture);
    return 0;
}
static u32 groad_bind_texture_cache_epoch(struct groad_job *job, u64 desc,
                                         u64 texture, u32 generation) {
    (void)job; (void)desc; (void)texture; (void)generation;
    assert(!"Native test unexpectedly bound textures");
    return 0;
}
'''

CASES = r'''
static void prepare(struct groad_job *job, u8 *buffer, u32 width, u32 height,
                    u32 stride) {
    static const u32 types[] = {
        GROAD_CMD_SET_FRAMEBUFFER, GROAD_CMD_SET_PRESENT_TARGET,
        GROAD_CMD_BIND_VERTEX_BUFFER, GROAD_CMD_BIND_INDEX_BUFFER,
        GROAD_CMD_DRAW_INDEXED, GROAD_CMD_END,
    };
    memset(buffer, 0, 192);
    *job = (struct groad_job){
        .command_cpu = buffer, .command_size = 192,
        .width = width, .height = height, .stride = stride,
        .vertex_size = 96, .index_size = GROAD_DRAW_ARRAYS_BYTES,
    };
    put_unaligned_le32(GROAD_CMD_MAGIC, buffer);
    put_unaligned_le32(GROAD_CMD_ABI_VERSION, buffer + 4);
    put_unaligned_le32(192, buffer + 8);
    put_unaligned_le32(6, buffer + 12);
    for (unsigned i = 0; i < 6; i++) {
        u8 *command = buffer + 16 + i * 32;
        put_unaligned_le32(types[i], command);
        put_unaligned_le32(i == 5 ? 16 : 32, command + 4);
    }
    put_unaligned_le32(32, buffer + 80 + 16);
    put_unaligned_le32(3, buffer + 80 + 20);
    put_unaligned_le32(GROAD_VERTEX_MODEL_XYZ_Q16_16, buffer + 80 + 24);
    put_unaligned_le32(1, buffer + 112 + 16);
    put_unaligned_le32(GROAD_INDEX_DRAW_ARRAYS_V1, buffer + 112 + 20);
    put_unaligned_le32(3, buffer + 144 + 12);
}
static void check_case(u32 version, u32 width, u32 height, u32 stride,
                       bool half, u32 source_width, u32 source_height,
                       u32 source_stride) {
    u8 guarded[224];
    u8 *buffer = guarded + 16;
    struct groad_job job;
    const u64 target = 0xc1000000ull, vertices = 0xc2000000ull;
    const u64 indices = 0xc3000000ull;
    memset(guarded, 0xa5, sizeof(guarded));
    assert(groad_render_target_valid(version, width, height, stride));
    for (unsigned slot = 0; slot < 2; slot++) {
        u64 framebuffer = production_framebuffer(version, slot);
        prepare(&job, buffer, width, height, stride);
        assert(groad_validate_and_patch_commands(&job, framebuffer, target,
                   vertices, indices, 0, 0, half) == 0);
        assert(job.model_geometry_mode);
        assert(get_unaligned_le64(buffer + 16 + 8) == framebuffer);
        assert(get_unaligned_le32(buffer + 16 + 16) == source_width);
        assert(get_unaligned_le32(buffer + 16 + 20) == source_height);
        assert(get_unaligned_le32(buffer + 16 + 24) == source_stride);
        assert(get_unaligned_le64(buffer + 48 + 8) == target);
        assert(get_unaligned_le32(buffer + 48 + 16) == width);
        assert(get_unaligned_le32(buffer + 48 + 20) == height);
        assert(get_unaligned_le32(buffer + 48 + 24) == stride);
        assert(get_unaligned_le64(buffer + 80 + 8) == vertices);
        assert(get_unaligned_le64(buffer + 112 + 8) == indices);
        for (unsigned i = 0; i < 16; i++) {
            assert(guarded[i] == 0xa5);
            assert(guarded[208 + i] == 0xa5);
        }
        put_unaligned_le32(15, buffer + 176 + 4);
        assert(groad_validate_and_patch_commands(&job, framebuffer, target,
                   vertices, indices, 0, 0, half) == -EINVAL);
    }
}
int main(void) {
    static const u32 cases[][3] = {
        {640, 360, 368}, {800, 450, 464}, {960, 540, 544},
        {1280, 720, 720}, {1600, 900, 912},
    };
    static const u32 versions[] = {
        GROAD_NATIVE_TARGET_STABLE_VERSION, GROAD_NATIVE_TARGET_FURY_VERSION,
    };
    for (unsigned i = 0; i < 2; i++) {
        u32 version = versions[i];
        u64 first = production_framebuffer(version, 0);
        u64 second = production_framebuffer(version, 1);
        assert(first == 0x8f000000ull && second == 0x8f800000ull);
        assert(first + 1600ull * 912ull * 4ull <= second);
        assert(second + 1600ull * 912ull * 4ull <= 0x90400000ull);
        assert(GROAD_MAX_SCANOUT_BYTES >= 1600u * 900u * 4u);
        for (unsigned mode = 0; mode < 5; mode++) {
            check_case(version, cases[mode][0], cases[mode][1], 6400,
                       false, cases[mode][0], cases[mode][2], cases[mode][0] * 4);
        }
    }
    assert(production_framebuffer(0x000f009fu, 1) == 0x8f400000ull);
    check_case(0x000f009fu, 1280, 720, 5120, true, 640, 368, 2560);
    check_case(0x000e0075u, 640, 480, 5120, false, 640, 480, 2560);
    puts("PASS production KMD native/legacy command patching: active/padded heights, source/destination strides, both slots and parser guards");
    return 0;
}
'''


def main():
    source = (DMA / "groad_drm.c").read_text()
    patcher = function(source, "groad_validate_and_patch_commands")
    selection = re.search(r"framebuffer_vram = !vram_slot\s*\?.*?;", source, re.S)
    if not selection:
        raise AssertionError("Production framebuffer selection missing")
    selector = ("static u64 production_framebuffer(u32 version, u32 vram_slot) {\n"
                "u64 framebuffer_vram;\n" + selection.group(0) +
                "\nreturn framebuffer_vram;\n}\n")
    # Retain the driver's definitions, rather than maintaining duplicate ABI
    # numbers in the harness. Their transitive dependencies come from caps.h.
    required = set(re.findall(r"\bGROAD_[A-Z0-9_]+\b", patcher + selector + CASES))
    definitions = dict(re.findall(r"^#define (GROAD_[A-Z0-9_]+) ([^\n]+)$", source, re.M))
    macros = "\n".join(f"#define {name} {definitions[name]}"
                       for name in sorted(required) if name in definitions)
    harness = STUBS + macros + "\n" + patcher + "\n" + selector + CASES
    with tempfile.TemporaryDirectory(prefix="groad-native-commands-") as directory:
        test = Path(directory) / "test.c"
        executable = Path(directory) / "test"
        test.write_text(harness)
        subprocess.run([
            "cc", "-std=gnu11", "-O1", "-Wall", "-Wextra", "-Werror",
            "-fsanitize=address,undefined", "-fno-sanitize-recover=all",
            "-I", str(DMA), str(test), "-o", str(executable),
        ], check=True)
        subprocess.run([str(executable)], check=True)


if __name__ == "__main__":
    main()
