#include "taau_reference.h"
#include "../include/taau_geometry.h"
#include <algorithm>
#include <functional>
#include <iostream>
#include <stdexcept>

namespace {
size_t checks = 0;
void check(bool okay, const char* message) { ++checks; if (!okay) throw std::runtime_error(message); }
void rejects(const std::function<void()>& function) {
    bool failed = false;
    try { function(); } catch (const std::runtime_error&) { failed = true; }
    check(failed, "expected input rejection");
}
constexpr uint32_t static_flags = TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_STATIC_CAMERA_SCENE;
uint32_t gray(unsigned c) { return c * 0x010101u; }
taau::Frame frame(uint32_t w = 5, uint32_t h = 3, uint32_t flags = static_flags,
                  uint32_t ow = 0, uint32_t oh = 0) {
    auto f = taau::make_frame(w, h, ow ? ow : w, oh ? oh : h, flags);
    for (uint32_t y = 0; y < h; ++y) for (uint32_t x = 0; x < w; ++x) {
        taau::set_color(f, x, y, gray(x * 40));
        if (flags & TAAU_FRAME_DEPTH_VALID) taau::set_depth(f, x, y, 8388608);
    }
    return f;
}
void next(taau::Frame& f) {
    f.meta.previous_frame_id = f.meta.frame_id++;
    f.meta.previous_jitter_x_q16 = f.meta.jitter_x_q16;
    f.meta.previous_jitter_y_q16 = f.meta.jitter_y_q16;
    f.meta.flags &= ~uint32_t(TAAU_FRAME_RESET_HISTORY);
}
void put32(std::vector<uint8_t>& bytes, size_t at, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) bytes.at(at + i) = uint8_t(value >> (i * 8));
}

void serialization() {
    auto f = frame(3, 2, TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_MOTION_VALID | TAAU_FRAME_REACTIVE_VALID, 7, 5);
    f.meta.frame_id = UINT64_C(0x0102030405060708);
    f.meta.previous_frame_id = f.meta.frame_id - 1;
    f.meta.jitter_x_q16 = -16384;
    taau::set_motion(f, 0, 0, -16, 24);
    taau::set_depth(f, 0, 0, INT32_MIN);
    taau::set_reactive(f, 0, 0, 255);
    const auto bytes = taau::encode_frame(f);
    check(bytes[0] == 'G' && bytes[1] == 'T' && bytes[2] == 'A' && bytes[3] == 'U', "magic endian");
    check(bytes[48] == 8 && bytes[55] == 1, "64-bit little endian");
    check(bytes[64] == 0 && bytes[65] == 0xc0 && bytes[67] == 255, "signed jitter encoding");
    const auto decoded = taau::decode_frame(bytes);
    check(taau::encode_frame(decoded) == bytes, "lossless canonical roundtrip");
    check(decoded.meta.jitter_x_q16 == -16384, "signed jitter roundtrip");
    check(decoded.depth[3] == 128 && decoded.motion[0] == 240 && decoded.motion[1] == 255, "plane endian");
    for (size_t size = 0; size < bytes.size(); ++size) {
        auto truncated = bytes; truncated.resize(size);
        rejects([&] { taau::decode_frame(truncated); });
    }
    for (size_t index : {size_t(0), size_t(4), size_t(6), size_t(44), size_t(152)}) {
        auto bad = bytes; bad[index] ^= 128; rejects([&] { taau::decode_frame(bad); });
    }
    const std::pair<size_t, uint32_t> corruptions[] = {{8, 0x80000000}, {12, 0}, {16, 8193},
        {20, 8193}, {24, 8193}, {28, 1}, {32, 0xffffffff}, {64, 65537},
        {80, 0xffffffff}, {88, 0xffffffff}, {96, 160}, {144, 0}};
    for (const auto& item : corruptions) {
        auto bad = bytes; put32(bad, item.first, item.second);
        rejects([&] { taau::decode_frame(bad); });
    }
    auto trailing = bytes; trailing.push_back(0); rejects([&] { taau::decode_frame(trailing); });
    auto padding = frame(3, 2, 0);
    padding.meta.color_stride = 16; padding.color.assign(32, 0x7f);
    check(taau::encode_frame(taau::decode_frame(taau::encode_frame(padding))) == taau::encode_frame(padding), "padded stride");
    padding.depth.push_back(1); rejects([&] { taau::validate_frame(padding); });
    auto invalid = f; invalid.meta.flags |= TAAU_FRAME_STATIC_CAMERA_SCENE;
    rejects([&] { taau::validate_frame(invalid); });
    rejects([&] { taau::make_frame(UINT32_MAX, 1, 1, 1, 0); });
    rejects([&] { taau::set_color(f, 3, 0, 0); });
    auto absent = frame(1, 1, 0);
    rejects([&] { taau::set_depth(absent, 0, 0, 0); });
    /* Deterministic malformed-header sweep under ASan/UBSan. */
    uint32_t state = 0xc0189281;
    for (unsigned i = 0; i < 2000; ++i) {
        state = state * 1664525u + 1013904223u;
        auto mutated = bytes; mutated[state % TAAU_FRAME_HEADER_BYTES] ^= uint8_t((state >> 24) | 1);
        try { taau::validate_frame(taau::decode_frame(mutated)); } catch (const std::runtime_error&) {}
    }
}

void spatial() {
    auto f = frame(2, 2, 0, 5, 5);
    taau::set_color(f, 0, 0, 0xff000000); taau::set_color(f, 1, 0, 0x00640000);
    taau::set_color(f, 0, 1, 0x1300c800); taau::set_color(f, 1, 1, 0xf164c800);
    taau::Options options; options.temporal = false;
    taau::Reference reference(options);
    const auto out = reference.process(f);
    const unsigned red[5] = {0, 10, 50, 90, 100}, green[5] = {0, 20, 100, 180, 200};
    for (unsigned y = 0; y < 5; ++y) for (unsigned x = 0; x < 5; ++x)
        check(out.xrgb[y * 5 + x] == (red[x] << 16 | green[y] << 8), "full spatial pixel-center/alpha oracle");
    check(out.statistics.history_reset == "spatial-only", "spatial reset reason");
    rejects([&] { taau::Reference().process(f); });
    f.meta.flags = TAAU_FRAME_STATIC_CAMERA_SCENE;
    rejects([&] { taau::Reference().process(f); });
    const auto one = reference.process(frame(1, 1, 0, 7, 3));
    check(std::all_of(one.xrgb.begin(), one.xrgb.end(), [](uint32_t c) { return c == 0; }), "one pixel expansion");
}

void static_history_and_blend() {
    auto f = frame(5, 3);
    taau::Reference reference;
    const auto first = reference.process(f);
    check(first.statistics.history_reset == "first-frame", "first-frame reset");
    next(f);
    const auto same = reference.process(f);
    check(same.xrgb == first.xrgb && same.statistics.history_used == 15, "static full-frame identity");
    next(f);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
        taau::set_color(f, x, y, gray(x * 40 + (x == 2 ? 16 : 0)));
    const auto blended = reference.process(f);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) {
        const unsigned expected = x * 40 + (x == 2 ? 2 : 0); // 16 * (1 - 224/256).
        check(blended.xrgb[y * 5 + x] == gray(expected), "full temporal blend oracle");
    }
    next(f); f.meta.flags |= TAAU_FRAME_REACTIVE_VALID; f.meta.reactive_stride = 5; f.reactive.assign(15, 255);
    const auto reactive = reference.process(f);
    check(reactive.statistics.history_used == 0 && reactive.statistics.rejected_reactive == 15, "reactive full rejection");
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
        check(reactive.xrgb[y * 5 + x] == gray(x * 40 + (x == 2 ? 16 : 0)), "reactive current color");
}

void motion_and_jitter() {
    auto f = frame(5, 3, TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_MOTION_VALID);
    taau::Reference reference;
    reference.process(f); next(f);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) {
        taau::set_motion(f, x, y, -16, 0);
        taau::set_color(f, x, y, gray(x ? (x - 1) * 40 + 8 : 0));
    }
    const auto shifted = reference.process(f);
    check(shifted.statistics.rejected_bounds == 3 && shifted.statistics.history_used == 12, "negative motion boundary");
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) {
        // At the far right, clamp raises old 120 to current neighborhood min 88? no change.
        const unsigned expected = x ? (x - 1) * 40 + 1 : 0;
        check(shifted.xrgb[y * 5 + x] == gray(expected), "current-to-previous motion direction");
    }
    next(f);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) taau::set_motion(f, x, y, INT16_MIN, INT16_MAX);
    check(reference.process(f).statistics.rejected_bounds == 15, "extreme signed motion does not wrap");

    // Analytic linear ramp: source raster samples f(x-jitter); de-jittered centers remain 40*x.
    auto jitter = frame(5, 3);
    taau::Reference jitter_reference;
    for (int pass = 0; pass < 2; ++pass) {
        if (pass) next(jitter);
        jitter.meta.jitter_x_q16 = pass ? -16384 : 16384;
        for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
            taau::set_color(jitter, x, y, gray(30 + x * 40 + (pass ? 10 : -10)));
        const auto output = jitter_reference.process(jitter);
        const unsigned expected[2][5] = {{30, 70, 110, 150, 180}, {40, 70, 110, 150, 181}};
        for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
            check(output.xrgb[y * 5 + x] == gray(expected[pass][x]), "full-frame analytic jitter including border clamp");
    }
    // Upscaled motion is multiplied by output/input: -1 input = -2 output pixels here.
    auto upscale = frame(5, 3, TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_MOTION_VALID, 10, 6);
    taau::Reference scaled; scaled.process(upscale); next(upscale);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) taau::set_motion(upscale, x, y, -16, 0);
    check(scaled.process(upscale).statistics.rejected_bounds == 12, "motion scale uses input pixels");
    // Analytic flat surface translates right one input pixel. All output pixels, including
    // the spatial-only newly exposed border and prior edge-clamp support, have a fixed oracle.
    auto translated = frame(5, 3, TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_MOTION_VALID, 10, 6);
    taau::Reference translation_reference;
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
        taau::set_color(translated, x, y, gray(40 + x * 20));
    translation_reference.process(translated); next(translated);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x) {
        taau::set_color(translated, x, y, gray(20 + x * 20));
        taau::set_motion(translated, x, y, -16, 0);
    }
    const auto moved = translation_reference.process(translated);
    const unsigned expected_translation[10] = {20, 25, 39, 45, 55, 65, 75, 85, 95, 100};
    for (uint32_t y = 0; y < 6; ++y) for (uint32_t x = 0; x < 10; ++x)
        check(moved.xrgb[y * 10 + x] == gray(expected_translation[x]), "full-frame translated analytic surface");
}

void depth_and_reset() {
    auto f = frame(); taau::Reference reference; reference.process(f); next(f);
    for (uint32_t y = 0; y < 3; ++y) for (uint32_t x = 0; x < 5; ++x)
        taau::set_depth(f, x, y, x == 0 ? TAAU_DEPTH_CLEAR : (x == 1 ? 8388608 + 16384 : 8388608 + 16385));
    const auto disocclusion = reference.process(f);
    check(disocclusion.statistics.rejected_depth == 12 && disocclusion.statistics.history_used == 3, "clear/depth threshold inclusive");
    next(f); f.meta.flags |= TAAU_FRAME_RESET_HISTORY;
    check(reference.process(f).statistics.history_reset == "producer-reset", "explicit reset");
    next(f); ++f.meta.frame_id;
    check(reference.process(f).statistics.history_reset == "frame-id-gap", "gap reset");
    next(f); ++f.meta.previous_frame_id;
    check(reference.process(f).statistics.history_reset == "frame-id-gap", "wrong previous frame reset");
    next(f); f.meta.previous_jitter_y_q16 = 1;
    check(reference.process(f).statistics.history_reset == "jitter-discontinuity", "jitter metadata reset");
    auto bigger = frame(6, 3); bigger.meta.frame_id = f.meta.frame_id + 1; bigger.meta.previous_frame_id = f.meta.frame_id;
    check(reference.process(bigger).statistics.history_reset == "resolution-change", "resolution reset");
    reference.reset(); check(reference.process(f).statistics.history_reset == "first-frame", "manual reset");
    next(f); auto broken = f; broken.depth.pop_back(); rejects([&] { reference.process(broken); });
    check(reference.process(f).statistics.history_reset.empty(), "invalid frame leaves history intact");
}

void kernels() {
    taau::PixelResolveInput p;
    p.current = {100, 200, 300}; p.history = {0, 65535, 400};
    p.neighborhood_min = {50, 100, 150}; p.neighborhood_max = {150, 300, 350};
    p.history_valid = p.in_bounds = true; p.base_weight_q8 = 256;
    const auto result = taau::resolve_pixel(p);
    check(result.color.r == 50 && result.color.g == 300 && result.color.b == 350, "clamp channel endpoints");
    p.reactive = 255; check(taau::resolve_pixel(p).weight_q8 == 0, "kernel reactive maximum");
    p.reactive = 0; p.current_depth = INT32_MIN; p.previous_depth = INT32_MAX - 1;
    p.depth_threshold_q24 = UINT32_MAX - 2;
    check(!taau::resolve_pixel(p).history_used, "depth difference widened before subtract");
    p.depth_threshold_q24 = UINT32_MAX - 1;
    check(taau::resolve_pixel(p).history_used, "depth difference unsigned threshold maximum");
    p.previous_depth = TAAU_DEPTH_CLEAR; check(!taau::resolve_pixel(p).history_used, "clear never accepts history");
    p.base_weight_q8 = 257; rejects([&] { taau::resolve_pixel(p); });
    const taau::ColorQ8 a{0, 65535, 0}, b{65535, 0, 65535};
    const auto half = taau::bilinear_q8(a, b, b, a, 32768, 32768);
    check(half.r == 32768 && half.g == 32768 && half.b == 32768, "staged bilinear rounding");
    const auto origin = taau::bilinear_q8(a, b, b, a, 0, 0);
    check(origin.r == a.r && origin.g == a.g && origin.b == a.b, "bilinear origin");
}

void production_dimensions() {
    auto f = taau::make_frame(TAAU_INPUT_WIDTH, TAAU_INPUT_HEIGHT, TAAU_OUTPUT_WIDTH, TAAU_OUTPUT_HEIGHT, static_flags);
    for (uint32_t y = 0; y < 360; ++y) for (uint32_t x = 0; x < 640; ++x) {
        taau::set_color(f, x, y, 0xff254769);
        taau::set_depth(f, x, y, 8388608);
    }
    taau::Reference reference;
    for (unsigned i = 0; i < 2; ++i) {
        if (i) next(f);
        const auto output = reference.process(f);
        check(output.xrgb.size() == 921600, "640x360 to 1280x720 complete output size");
        check(std::all_of(output.xrgb.begin(), output.xrgb.end(), [](uint32_t c) { return c == 0x00254769; }),
              "640x360 to 1280x720 every output pixel");
        if (i) check(output.statistics.history_used == 921600, "full production-size temporal history");
    }
}
} // namespace
int main() {
    try {
        serialization(); spatial(); static_history_and_blend(); motion_and_jitter(); depth_and_reset(); kernels(); production_dimensions();
        std::cout << "PASS: " << checks << " TAAU reference checks and 2000 malformed-header trials\n";
        return 0;
    } catch (const std::exception& e) { std::cerr << "FAIL: " << e.what() << '\n'; return 1; }
}
