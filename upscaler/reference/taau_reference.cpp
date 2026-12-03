#include "taau_reference.h"
#include <algorithm>
#include <array>
#include <fstream>
#include <limits>
#include <stdexcept>

namespace taau {
namespace {
[[noreturn]] void fail(const std::string& message) { throw std::runtime_error(message); }
uint16_t u16(const uint8_t* p) { return uint16_t(p[0]) | uint16_t(uint16_t(p[1]) << 8); }
uint32_t u32(const uint8_t* p) {
    return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
}
uint64_t u64(const uint8_t* p) { return uint64_t(u32(p)) | uint64_t(u32(p + 4)) << 32; }
int32_t s32(const uint8_t* p) {
    const uint32_t value = u32(p);
    return value <= INT32_MAX ? int32_t(value) : int32_t(int64_t(value) - (INT64_C(1) << 32));
}
int32_t s16(const uint8_t* p) {
    const uint32_t value = u16(p);
    return value <= INT16_MAX ? int32_t(value) : int32_t(value) - 65536;
}
void put16(uint8_t* p, uint16_t value) { p[0] = uint8_t(value); p[1] = uint8_t(value >> 8); }
void put32(uint8_t* p, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) p[i] = uint8_t(value >> (8 * i));
}
void put64(uint8_t* p, uint64_t value) {
    for (unsigned i = 0; i < 8; ++i) p[i] = uint8_t(value >> (8 * i));
}
void dimensions(uint32_t width, uint32_t height) {
    if (!width || !height || width > TAAU_FRAME_MAX_DIMENSION || height > TAAU_FRAME_MAX_DIMENSION ||
        uint64_t(width) * height > TAAU_FRAME_MAX_PIXELS) fail("invalid dimensions or pixel limit exceeded");
}
uint64_t plane_size(uint32_t stride, uint32_t width, uint32_t height, unsigned bpp, bool present) {
    if (!present) {
        if (stride) fail("absent plane has nonzero stride");
        return 0;
    }
    if (uint64_t(stride) < uint64_t(width) * bpp || stride % bpp) fail("invalid plane stride");
    const uint64_t length = uint64_t(stride) * height;
    if (length > TAAU_FRAME_MAX_BYTES - TAAU_FRAME_HEADER_BYTES) fail("plane exceeds byte limit");
    return length;
}
std::array<uint64_t, 4> lengths(const taau_frame_metadata& m) {
    dimensions(m.input_width, m.input_height);
    dimensions(m.output_width, m.output_height);
    if (m.flags & ~TAAU_FRAME_KNOWN_FLAGS) fail("unknown frame flags");
    if ((m.flags & TAAU_FRAME_MOTION_VALID) && (m.flags & TAAU_FRAME_STATIC_CAMERA_SCENE))
        fail("motion and explicit static mode are mutually exclusive");
    /* Deliberately bounded jitter also catches accidental pixel/Q16 confusion. */
    for (const int32_t j : {m.jitter_x_q16, m.jitter_y_q16,
                            m.previous_jitter_x_q16, m.previous_jitter_y_q16})
        if (j < -65536 || j > 65536) fail("jitter exceeds one input pixel");
    const std::array<uint64_t, 4> sizes{{
        plane_size(m.color_stride, m.input_width, m.input_height, 4, true),
        plane_size(m.depth_stride, m.input_width, m.input_height, 4, m.flags & TAAU_FRAME_DEPTH_VALID),
        plane_size(m.motion_stride, m.input_width, m.input_height, 4, m.flags & TAAU_FRAME_MOTION_VALID),
        plane_size(m.reactive_stride, m.input_width, m.input_height, 1, m.flags & TAAU_FRAME_REACTIVE_VALID)}};
    uint64_t total = TAAU_FRAME_HEADER_BYTES;
    for (const auto size : sizes) total += size;
    if (total > TAAU_FRAME_MAX_BYTES) fail("frame exceeds byte limit");
    return sizes;
}
int64_t floor_div(int64_t a, int64_t b) {
    const int64_t q = a / b;
    return q - (a % b < 0 ? 1 : 0);
}
int64_t input_coordinate(uint32_t out, uint32_t input_size, uint32_t output_size) {
    return int64_t((uint64_t(out) * 2 + 1) * input_size * 32768 / output_size) - 32768;
}
uint32_t nearest_clamped(int64_t q16, uint32_t size) {
    return uint32_t(std::clamp<int64_t>(floor_div(q16 + 32768, 65536), 0, size - 1));
}
uint16_t lerp(uint16_t a, uint16_t b, uint32_t fraction) {
    return uint16_t((uint64_t(a) * (65536 - fraction) + uint64_t(b) * fraction + 32768) >> 16);
}
template<class Fetch>
auto bilinear(int64_t x, int64_t y, uint32_t width, uint32_t height, Fetch fetch) {
    x = std::clamp<int64_t>(x, 0, int64_t(width - 1) * 65536);
    y = std::clamp<int64_t>(y, 0, int64_t(height - 1) * 65536);
    const uint32_t x0 = uint32_t(x / 65536), y0 = uint32_t(y / 65536);
    const uint32_t x1 = std::min(x0 + 1, width - 1), y1 = std::min(y0 + 1, height - 1);
    const uint32_t fx = uint32_t(x % 65536), fy = uint32_t(y % 65536);
    const auto a = fetch(x0, y0), b = fetch(x1, y0), c = fetch(x0, y1), d = fetch(x1, y1);
    auto result = a;
    result.r = lerp(lerp(a.r, b.r, fx), lerp(c.r, d.r, fx), fy);
    result.g = lerp(lerp(a.g, b.g, fx), lerp(c.g, d.g, fx), fy);
    result.b = lerp(lerp(a.b, b.b, fx), lerp(c.b, d.b, fx), fy);
    return result;
}
size_t pixel_offset(const Frame& f, uint32_t x, uint32_t y, uint32_t stride, unsigned bpp,
                    size_t buffer_size) {
    if (x >= f.meta.input_width || y >= f.meta.input_height) fail("pixel coordinate out of bounds");
    const uint64_t offset = uint64_t(y) * stride + uint64_t(x) * bpp;
    if (offset + bpp > buffer_size) fail("pixel plane absent or too short");
    return size_t(offset);
}
void write_bytes(const std::string& path, const std::vector<uint8_t>& bytes) {
    std::ofstream stream(path, std::ios::binary | std::ios::trunc);
    if (!stream) fail("cannot create " + path);
    stream.write(reinterpret_cast<const char*>(bytes.data()), std::streamsize(bytes.size()));
    stream.close();
    if (!stream) fail("cannot finish writing " + path);
}
} // namespace

ColorQ8 bilinear_q8(ColorQ8 a, ColorQ8 b, ColorQ8 c, ColorQ8 d, uint16_t fx, uint16_t fy) {
    return {lerp(lerp(a.r, b.r, fx), lerp(c.r, d.r, fx), fy),
            lerp(lerp(a.g, b.g, fx), lerp(c.g, d.g, fx), fy),
            lerp(lerp(a.b, b.b, fx), lerp(c.b, d.b, fx), fy)};
}
PixelResolveResult resolve_pixel(const PixelResolveInput& input) {
    if (input.base_weight_q8 > 256) fail("history weight exceeds 256");
    if (input.neighborhood_min.r > input.neighborhood_max.r ||
        input.neighborhood_min.g > input.neighborhood_max.g ||
        input.neighborhood_min.b > input.neighborhood_max.b) fail("inverted neighborhood range");
    PixelResolveResult result{input.current, 0, false};
    const int64_t difference = int64_t(input.current_depth) - input.previous_depth;
    if (!input.history_valid || !input.in_bounds || input.current_depth == TAAU_DEPTH_CLEAR ||
        input.previous_depth == TAAU_DEPTH_CLEAR || difference > int64_t(input.depth_threshold_q24) ||
        difference < -int64_t(input.depth_threshold_q24)) return result;
    result.weight_q8 = uint16_t((input.base_weight_q8 * (255 - input.reactive) + 127) / 255);
    result.history_used = result.weight_q8 != 0;
    const auto blend = [&](uint16_t current, uint16_t old, uint16_t lo, uint16_t hi) {
        return uint16_t((uint32_t(current) * (256 - result.weight_q8) +
                         uint32_t(std::clamp(old, lo, hi)) * result.weight_q8 + 128) >> 8);
    };
    result.color = {blend(input.current.r, input.history.r, input.neighborhood_min.r, input.neighborhood_max.r),
                    blend(input.current.g, input.history.g, input.neighborhood_min.g, input.neighborhood_max.g),
                    blend(input.current.b, input.history.b, input.neighborhood_min.b, input.neighborhood_max.b)};
    return result;
}

void validate_frame(const Frame& f) {
    const auto sizes = lengths(f.meta);
    const std::array<size_t, 4> actual{{f.color.size(), f.depth.size(), f.motion.size(), f.reactive.size()}};
    for (size_t i = 0; i < 4; ++i)
        if (sizes[i] != actual[i]) fail("plane size does not match metadata");
}

Frame make_frame(uint32_t w, uint32_t h, uint32_t ow, uint32_t oh, uint32_t flags) {
    dimensions(w, h);
    Frame f;
    f.meta.flags = flags;
    f.meta.input_width = w; f.meta.input_height = h;
    f.meta.output_width = ow; f.meta.output_height = oh;
    f.meta.color_stride = w * 4;
    f.meta.depth_stride = (flags & TAAU_FRAME_DEPTH_VALID) ? w * 4 : 0;
    f.meta.motion_stride = (flags & TAAU_FRAME_MOTION_VALID) ? w * 4 : 0;
    f.meta.reactive_stride = (flags & TAAU_FRAME_REACTIVE_VALID) ? w : 0;
    f.meta.previous_frame_id = TAAU_NO_PREVIOUS_FRAME;
    const auto sizes = lengths(f.meta);
    f.color.resize(size_t(sizes[0])); f.depth.resize(size_t(sizes[1]));
    f.motion.resize(size_t(sizes[2])); f.reactive.resize(size_t(sizes[3]));
    return f;
}

std::vector<uint8_t> encode_frame(const Frame& f) {
    validate_frame(f);
    const auto& m = f.meta;
    const std::array<const std::vector<uint8_t>*, 4> planes{{&f.color, &f.depth, &f.motion, &f.reactive}};
    uint64_t total = TAAU_FRAME_HEADER_BYTES;
    for (auto plane : planes) total += plane->size();
    std::vector<uint8_t> result(size_t(total), 0);
    auto p = result.data();
    put32(p, TAAU_FRAME_MAGIC); put16(p + 4, TAAU_FRAME_VERSION); put16(p + 6, TAAU_FRAME_HEADER_BYTES);
    put32(p + 8, m.flags);
    put32(p + 12, m.input_width); put32(p + 16, m.input_height);
    put32(p + 20, m.output_width); put32(p + 24, m.output_height);
    put32(p + 28, m.color_stride); put32(p + 32, m.depth_stride);
    put32(p + 36, m.motion_stride); put32(p + 40, m.reactive_stride);
    put64(p + 48, m.frame_id); put64(p + 56, m.previous_frame_id);
    put32(p + 64, uint32_t(m.jitter_x_q16)); put32(p + 68, uint32_t(m.jitter_y_q16));
    put32(p + 72, uint32_t(m.previous_jitter_x_q16)); put32(p + 76, uint32_t(m.previous_jitter_y_q16));
    size_t offset = TAAU_FRAME_HEADER_BYTES;
    for (size_t i = 0; i < planes.size(); ++i) {
        if (!planes[i]->empty()) {
            put64(p + 80 + 16 * i, offset); put64(p + 88 + 16 * i, planes[i]->size());
            std::copy(planes[i]->begin(), planes[i]->end(), result.begin() + offset);
            offset += planes[i]->size();
        }
    }
    put64(p + 144, total);
    return result;
}

Frame decode_frame(const std::vector<uint8_t>& bytes) {
    if (bytes.size() < TAAU_FRAME_HEADER_BYTES || bytes.size() > TAAU_FRAME_MAX_BYTES)
        fail("invalid frame byte count");
    const auto p = bytes.data();
    if (u32(p) != TAAU_FRAME_MAGIC || u16(p + 4) != TAAU_FRAME_VERSION ||
        u16(p + 6) != TAAU_FRAME_HEADER_BYTES) fail("unsupported frame magic/version/header size");
    if (u32(p + 44) || u64(p + 152)) fail("reserved header fields must be zero");
    if (u64(p + 144) != bytes.size()) fail("file byte count mismatch");
    Frame f;
    auto& m = f.meta;
    m.flags = u32(p + 8);
    m.input_width = u32(p + 12); m.input_height = u32(p + 16);
    m.output_width = u32(p + 20); m.output_height = u32(p + 24);
    m.color_stride = u32(p + 28); m.depth_stride = u32(p + 32);
    m.motion_stride = u32(p + 36); m.reactive_stride = u32(p + 40);
    m.frame_id = u64(p + 48); m.previous_frame_id = u64(p + 56);
    m.jitter_x_q16 = s32(p + 64); m.jitter_y_q16 = s32(p + 68);
    m.previous_jitter_x_q16 = s32(p + 72); m.previous_jitter_y_q16 = s32(p + 76);
    const auto sizes = lengths(m);
    const std::array<std::vector<uint8_t>*, 4> planes{{&f.color, &f.depth, &f.motion, &f.reactive}};
    uint64_t offset = TAAU_FRAME_HEADER_BYTES;
    /* Canonical contiguous layout forbids aliasing, overlaps and hidden trailing payloads. */
    for (size_t i = 0; i < planes.size(); ++i) {
        const uint64_t stored_offset = u64(p + 80 + 16 * i), stored_size = u64(p + 88 + 16 * i);
        if (stored_size != sizes[i] || stored_offset != (sizes[i] ? offset : 0))
            fail("noncanonical plane offset or length");
        if (sizes[i] > bytes.size() - std::min<uint64_t>(offset, bytes.size())) fail("truncated plane");
        offset += sizes[i];
    }
    if (offset != bytes.size()) fail("trailing or missing frame bytes");
    offset = TAAU_FRAME_HEADER_BYTES;
    for (size_t i = 0; i < planes.size(); ++i) {
        planes[i]->assign(bytes.begin() + size_t(offset), bytes.begin() + size_t(offset + sizes[i]));
        offset += sizes[i];
    }
    return f;
}

Frame read_frame(const std::string& path) {
    std::ifstream stream(path, std::ios::binary | std::ios::ate);
    if (!stream) fail("cannot open " + path);
    const auto length = stream.tellg();
    if (length < std::streamoff(TAAU_FRAME_HEADER_BYTES) || length > std::streamoff(TAAU_FRAME_MAX_BYTES))
        fail("invalid frame file length: " + path);
    std::vector<uint8_t> bytes(static_cast<size_t>(length));
    stream.seekg(0);
    stream.read(reinterpret_cast<char*>(bytes.data()), std::streamsize(bytes.size()));
    if (!stream || stream.peek() != std::char_traits<char>::eof()) fail("cannot read stable frame: " + path);
    return decode_frame(bytes);
}
void write_frame(const std::string& path, const Frame& f) { write_bytes(path, encode_frame(f)); }
void set_color(Frame& f, uint32_t x, uint32_t y, uint32_t value) {
    put32(f.color.data() + pixel_offset(f, x, y, f.meta.color_stride, 4, f.color.size()), value);
}
void set_depth(Frame& f, uint32_t x, uint32_t y, int32_t value) {
    put32(f.depth.data() + pixel_offset(f, x, y, f.meta.depth_stride, 4, f.depth.size()), uint32_t(value));
}
void set_motion(Frame& f, uint32_t x, uint32_t y, int16_t xq4, int16_t yq4) {
    auto p = f.motion.data() + pixel_offset(f, x, y, f.meta.motion_stride, 4, f.motion.size());
    put16(p, uint16_t(xq4)); put16(p + 2, uint16_t(yq4));
}
void set_reactive(Frame& f, uint32_t x, uint32_t y, uint8_t value) {
    f.reactive[pixel_offset(f, x, y, f.meta.reactive_stride, 1, f.reactive.size())] = value;
}

Reference::Reference(Options options) : options_(options) {
    if (options_.history_weight_q8 > 256) fail("history weight exceeds 256");
}
void Reference::reset() { have_history_ = false; history_color_.clear(); history_depth_.clear(); }

Result Reference::process(const Frame& f) {
    validate_frame(f);
    const auto& m = f.meta;
    if (options_.temporal && !(m.flags & (TAAU_FRAME_MOTION_VALID | TAAU_FRAME_STATIC_CAMERA_SCENE)))
        fail("temporal processing requires motion or explicit static camera/scene metadata");
    if (options_.temporal && !(m.flags & TAAU_FRAME_DEPTH_VALID))
        fail("temporal processing requires depth");
    Result output;
    output.width = m.output_width; output.height = m.output_height;
    output.statistics.pixels = uint64_t(output.width) * output.height;
    auto& reason = output.statistics.history_reset;
    if (!options_.temporal) reason = "spatial-only";
    else if (m.flags & TAAU_FRAME_RESET_HISTORY) reason = "producer-reset";
    else if (!have_history_) reason = "first-frame";
    else if (m.input_width != history_meta_.input_width || m.input_height != history_meta_.input_height ||
             m.output_width != history_meta_.output_width || m.output_height != history_meta_.output_height)
        reason = "resolution-change";
    else if (m.previous_frame_id != history_meta_.frame_id || history_meta_.frame_id == UINT64_MAX ||
             m.frame_id != history_meta_.frame_id + 1) reason = "frame-id-gap";
    else if (m.previous_jitter_x_q16 != history_meta_.jitter_x_q16 ||
             m.previous_jitter_y_q16 != history_meta_.jitter_y_q16) reason = "jitter-discontinuity";
    const bool use_history = reason.empty();
    output.xrgb.resize(size_t(output.statistics.pixels));
    std::vector<ColorQ8> next_history(size_t(output.statistics.pixels));
    const auto source = [&](uint32_t x, uint32_t y) {
        const uint32_t c = u32(f.color.data() + size_t(y) * m.color_stride + size_t(x) * 4);
        return ColorQ8{uint16_t(((c >> 16) & 255) << 8), uint16_t(((c >> 8) & 255) << 8), uint16_t((c & 255) << 8)};
    };
    for (uint32_t y = 0; y < output.height; ++y) {
        const int64_t base_y = input_coordinate(y, m.input_height, output.height);
        const int64_t current_y = base_y + m.jitter_y_q16;
        const uint32_t iy = nearest_clamped(current_y, m.input_height);
        for (uint32_t x = 0; x < output.width; ++x) {
            const int64_t base_x = input_coordinate(x, m.input_width, output.width);
            const int64_t current_x = base_x + m.jitter_x_q16;
            const uint32_t ix = nearest_clamped(current_x, m.input_width);
            ColorQ8 color = bilinear(current_x, current_y, m.input_width, m.input_height, source);
            if (use_history) {
                int32_t mx = 0, my = 0;
                if (m.flags & TAAU_FRAME_MOTION_VALID) {
                    const auto motion = f.motion.data() + size_t(iy) * m.motion_stride + size_t(ix) * 4;
                    mx = s16(motion); my = s16(motion + 2);
                }
                const int64_t previous_x = int64_t(x) * 65536 + floor_div(int64_t(mx) * 4096 * output.width, m.input_width);
                const int64_t previous_y = int64_t(y) * 65536 + floor_div(int64_t(my) * 4096 * output.height, m.input_height);
                const int64_t depth_x = base_x + int64_t(mx) * 4096 + m.previous_jitter_x_q16;
                const int64_t depth_y = base_y + int64_t(my) * 4096 + m.previous_jitter_y_q16;
                const bool in_bounds = previous_x >= 0 && previous_y >= 0 &&
                    previous_x <= int64_t(output.width - 1) * 65536 && previous_y <= int64_t(output.height - 1) * 65536 &&
                    depth_x >= -32768 && depth_y >= -32768 &&
                    depth_x < int64_t(m.input_width) * 65536 - 32768 && depth_y < int64_t(m.input_height) * 65536 - 32768;
                if (!in_bounds) ++output.statistics.rejected_bounds;
                else {
                    const int32_t current_depth = s32(f.depth.data() + size_t(iy) * m.depth_stride + size_t(ix) * 4);
                    const uint32_t px = nearest_clamped(depth_x, m.input_width), py = nearest_clamped(depth_y, m.input_height);
                    const int32_t previous_depth = s32(history_depth_.data() + size_t(py) * history_meta_.depth_stride + size_t(px) * 4);
                    const int64_t difference = int64_t(current_depth) - previous_depth;
                    if (current_depth == TAAU_DEPTH_CLEAR || previous_depth == TAAU_DEPTH_CLEAR ||
                        difference > int64_t(options_.depth_threshold_q24) || difference < -int64_t(options_.depth_threshold_q24))
                        ++output.statistics.rejected_depth;
                    else {
                        const uint32_t reactive = (m.flags & TAAU_FRAME_REACTIVE_VALID) ?
                            f.reactive[size_t(iy) * m.reactive_stride + ix] : 0;
                        const uint32_t weight = (options_.history_weight_q8 * (255 - reactive) + 127) / 255;
                        if (!weight) ++output.statistics.rejected_reactive;
                        else {
                            ColorQ8 low{65280, 65280, 65280}, high{0, 0, 0};
                            for (uint32_t ny = iy ? iy - 1 : 0; ny <= std::min(iy + 1, m.input_height - 1); ++ny)
                                for (uint32_t nx = ix ? ix - 1 : 0; nx <= std::min(ix + 1, m.input_width - 1); ++nx) {
                                    const auto c = source(nx, ny);
                                    low.r = std::min(low.r, c.r); low.g = std::min(low.g, c.g); low.b = std::min(low.b, c.b);
                                    high.r = std::max(high.r, c.r); high.g = std::max(high.g, c.g); high.b = std::max(high.b, c.b);
                                }
                            auto history = bilinear(previous_x, previous_y, output.width, output.height,
                                [&](uint32_t hx, uint32_t hy) { return history_color_[size_t(hy) * output.width + hx]; });
                            color = resolve_pixel({color, history, low, high, current_depth, previous_depth,
                                                   true, true, uint8_t(reactive), options_.history_weight_q8,
                                                   options_.depth_threshold_q24}).color;
                            ++output.statistics.history_used;
                        }
                    }
                }
            }
            const size_t index = size_t(y) * output.width + x;
            next_history[index] = color;
            output.xrgb[index] = (uint32_t((color.r + 128) >> 8) << 16) |
                                (uint32_t((color.g + 128) >> 8) << 8) | uint32_t((color.b + 128) >> 8);
        }
    }
    /* Commit history only after all allocations and processing succeed. */
    auto next_depth = f.depth;
    history_color_.swap(next_history); history_depth_.swap(next_depth);
    history_meta_ = m; have_history_ = true;
    return output;
}

void write_ppm(const std::string& path, const Result& result) {
    dimensions(result.width, result.height);
    if (result.xrgb.size() != size_t(result.width) * result.height) fail("invalid output pixel count");
    const auto header = "P6\n" + std::to_string(result.width) + " " + std::to_string(result.height) + "\n255\n";
    std::vector<uint8_t> bytes(header.begin(), header.end());
    bytes.reserve(bytes.size() + result.xrgb.size() * 3);
    for (const auto c : result.xrgb) { bytes.push_back(uint8_t(c >> 16)); bytes.push_back(uint8_t(c >> 8)); bytes.push_back(uint8_t(c)); }
    write_bytes(path, bytes);
}
void write_xrgb(const std::string& path, const Result& result) {
    dimensions(result.width, result.height);
    if (result.xrgb.size() != size_t(result.width) * result.height) fail("invalid output pixel count");
    std::vector<uint8_t> bytes(result.xrgb.size() * 4);
    for (size_t i = 0; i < result.xrgb.size(); ++i) put32(bytes.data() + i * 4, result.xrgb[i] & 0xffffff);
    write_bytes(path, bytes);
}
} // namespace taau
