#include "groad_raster_caps.h"

#include <assert.h>
#include <stdio.h>

static void test_native_render_targets(void)
{
    const unsigned versions[] = {
        GROAD_NATIVE_TARGET_STABLE_VERSION,
        GROAD_NATIVE_TARGET_FURY_VERSION,
        GROAD_NATIVE_TARGET_STABLE_VERSION + 1u,
        GROAD_NATIVE_TARGET_FURY_VERSION + 1u,
    };
    const unsigned old_versions[] = {
        0x000e0074u, 0x000e0075u, 0x000e008au,
        GROAD_NATIVE_TARGET_STABLE_VERSION - 1u,
        GROAD_NATIVE_TARGET_FURY_VERSION - 1u,
    };
    const unsigned unknown_versions[] = {0u, 0x001000a0u, 0xffffffffu};
    const unsigned sizes[][2] = {
        {640, 360}, {800, 450}, {960, 540}, {1280, 720}, {1600, 900},
    };

    assert(GROAD_NATIVE_TARGET_STABLE_VERSION == 0x000e0098u);
    assert(GROAD_NATIVE_TARGET_FURY_VERSION == 0x000f00a0u);
    for (unsigned i = 0; i < sizeof(versions) / sizeof(versions[0]); ++i) {
        unsigned version = versions[i];
        assert(groad_has_native_render_target(version));
        for (unsigned mode = 0; mode < sizeof(sizes) / sizeof(sizes[0]); ++mode) {
            unsigned width = sizes[mode][0], height = sizes[mode][1];
            assert(groad_render_target_valid(version, width, height, width * 4u));
            assert(groad_render_target_valid(version, width, height, 6400u));
        }
        /* Pixel-exact heights and 16-pixel width alignment are independent. */
        assert(groad_render_target_valid(version, 656, 361, 2624));
        assert(groad_render_target_valid(version, 1600, 899, 6400));
        assert(groad_render_target_valid(version, 1600, 900, 6400));
        assert(!groad_render_target_valid(version, 1600, 901, 6400));
        assert(!groad_render_target_valid(version, 1600, 912, 6400));
        assert(!groad_render_target_valid(version, 1616, 900, 6464));
        assert(!groad_render_target_valid(version, 1599, 900, 6400));
        assert(!groad_render_target_valid(version, 640, 360, 2559));
        assert(!groad_render_target_valid(version, 640, 360, 2500));
        assert(!groad_render_target_valid(version, 640, 360, 2564));
        assert(!groad_render_target_valid(version, 640, 360, 6464));
        assert(!groad_render_target_valid(version, 0, 360, 2560));
        assert(!groad_render_target_valid(version, 640, 0, 2560));
        assert(!groad_render_target_valid(version, 0xffffffffu, 900, 6400));
        assert(!groad_render_target_valid(version, 1600, 0xffffffffu, 6400));
        assert(!groad_render_target_valid(version, 1600, 900, 0xffffffffu));
    }
    for (unsigned i = 0; i < sizeof(old_versions) / sizeof(old_versions[0]); ++i) {
        unsigned version = old_versions[i];
        assert(!groad_has_native_render_target(version));
        assert(!groad_render_target_valid(version, 1600, 900, 6400));
        assert(!groad_render_target_valid(version, 640, 360, 2560));
        assert(groad_render_target_valid(version, 640, 368, 2560));
    }
    assert(groad_render_target_valid(0x000e0074u, 1024, 512, 4096));
    assert(!groad_render_target_valid(0x000e0074u, 1280, 720, 5120));
    assert(groad_render_target_valid(0x000e0075u, 1280, 720, 5120));
    assert(groad_render_target_valid(0x000e0075u, 656, 368, 2624));
    assert(!groad_render_target_valid(0x000e008au, 656, 368, 2624));
    assert(groad_render_target_valid(0x000e008au, 672, 368, 2688));
    for (unsigned i = 0; i < sizeof(unknown_versions) / sizeof(unknown_versions[0]); ++i) {
        assert(!groad_has_native_render_target(unknown_versions[i]));
        assert(!groad_render_target_valid(unknown_versions[i], 640, 368, 2560));
    }
    puts("PASS native target family boundaries, five modes, exact heights, strides, limits and legacy compatibility");
}

int main(void)
{
    const unsigned old[] = {
        0, 0x000e006du, 0x000e0090u, 0x000f0000u, 0x000f0094u,
        0x000f0095u, 0x00100096u, 0xffffffffu,
    };
    const unsigned supported[] = {
        0x000e0091u, 0x000f0096u, 0x000e0092u, 0x000f0097u,
        0x000e0093u, 0x000f0098u, 0x000f0099u, 0x000e0096u, 0x000f009cu,
    };

    for (unsigned i = 0; i < sizeof(old) / sizeof(old[0]); ++i) {
        assert(!groad_has_diagnostic_caps_register(old[i]));
        assert(!groad_fragment_probe_available(old[i], 0xffffffffu));
    }
    for (unsigned i = 0; i < sizeof(supported) / sizeof(supported[0]); ++i) {
        assert(groad_has_diagnostic_caps_register(supported[i]));
        assert(!groad_fragment_probe_available(supported[i], 0));
        assert(!groad_fragment_probe_available(supported[i], 2));
        assert(groad_fragment_probe_available(supported[i], 1));
        assert(groad_fragment_probe_available(supported[i], 3));
    }
    puts("PASS KMD fragment probe requires known ABI and hardware capability");
    assert(!groad_has_clock_info(0x000f009au));
    assert(!groad_has_clock_info(0x000e0094u));
    assert(!groad_has_clock_info(0xffffffffu));
    unsigned info[] = {100000000u, 120000000u, 1, GROAD_CLOCK_INFO_MAGIC};
    assert(groad_clock_info_valid(0x000f009bu, info));
    assert(groad_clock_info_valid(0x000f009cu, info));
    info[0] = 400000000u;
    info[1] = 480000000u;
    assert(groad_clock_info_valid(0x000f009bu, info));
    assert(groad_clock_info_valid(0x000f009cu, info));
    assert(!groad_clock_info_valid(0x000e0095u, info));
    info[0] = 125000000u;
    info[1] = 150000000u;
    info[2] = 0;
    assert(groad_clock_info_valid(0x000e0095u, info));
    assert(groad_clock_info_valid(0x000e0096u, info));
    info[0] = 0;
    assert(!groad_clock_info_valid(0x000e0095u, info));
    info[0] = 125000000u;
    info[3] = 0;
    assert(!groad_clock_info_valid(0x000e0095u, info));
    puts("PASS clock metadata: debug/Fury/standard, old ABI and invalid data");
    const unsigned diagnostics_optional[] = {
        0x000e0097u, 0x000f009du, 0x000f009fu,
    };
    for (unsigned i = 0; i < sizeof(diagnostics_optional) /
                              sizeof(diagnostics_optional[0]); ++i) {
        unsigned version = diagnostics_optional[i];
        assert(groad_has_geometry_trace_caps(version));
        assert(!groad_geometry_trace_available(version, 0));
        assert(!groad_geometry_trace_available(version, 1));
        assert(groad_geometry_trace_available(version, 2));
        assert(groad_geometry_trace_available(version, 3));
        assert(!groad_fragment_probe_available(version, 2));
    }
    assert(groad_geometry_trace_available(0x000e008fu, 0));
    assert(groad_geometry_trace_available(0x000e0096u, 0));
    assert(groad_geometry_trace_available(0x000f009cu, 0));
    assert(!groad_geometry_trace_available(0x000f0093u, 3));
    assert(!groad_geometry_trace_available(0xffffffffu, 3));
    puts("PASS optional RTL geometry/descriptor diagnostics and legacy firmware");
    test_native_render_targets();
    return 0;
}
