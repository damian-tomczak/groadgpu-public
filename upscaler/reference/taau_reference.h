#ifndef GROAD_TAAU_REFERENCE_H
#define GROAD_TAAU_REFERENCE_H

#include "../include/taau_frame.h"
#include <cstdint>
#include <string>
#include <vector>

namespace taau {

struct ColorQ8 { uint16_t r, g, b; };
struct PixelResolveInput {
    ColorQ8 current{}, history{}, neighborhood_min{}, neighborhood_max{};
    int32_t current_depth = 0, previous_depth = 0;
    bool history_valid = false, in_bounds = false;
    uint8_t reactive = 0;
    uint16_t base_weight_q8 = 224;
    uint32_t depth_threshold_q24 = 16384;
};
struct PixelResolveResult { ColorQ8 color{}; uint16_t weight_q8 = 0; bool history_used = false; };
ColorQ8 bilinear_q8(ColorQ8 top_left, ColorQ8 top_right, ColorQ8 bottom_left,
                    ColorQ8 bottom_right, uint16_t fraction_x, uint16_t fraction_y);
PixelResolveResult resolve_pixel(const PixelResolveInput& input);

struct Frame {
    taau_frame_metadata meta{};
    /* Row-major LE bytes, including stride padding. X in XRGB is ignored. */
    std::vector<uint8_t> color, depth, motion, reactive;
};

void validate_frame(const Frame& frame);
Frame make_frame(uint32_t width, uint32_t height, uint32_t output_width,
                 uint32_t output_height, uint32_t flags);
std::vector<uint8_t> encode_frame(const Frame& frame);
Frame decode_frame(const std::vector<uint8_t>& bytes);
Frame read_frame(const std::string& path);
void write_frame(const std::string& path, const Frame& frame);
void set_color(Frame& frame, uint32_t x, uint32_t y, uint32_t xrgb);
void set_depth(Frame& frame, uint32_t x, uint32_t y, int32_t depth_q24);
void set_motion(Frame& frame, uint32_t x, uint32_t y, int16_t x_q4, int16_t y_q4);
void set_reactive(Frame& frame, uint32_t x, uint32_t y, uint8_t value);

struct Options {
    bool temporal = true;
    uint16_t history_weight_q8 = 224; /* 224/256, allowed range 0..256 */
    uint32_t depth_threshold_q24 = 16384; /* absolute window depth: 1/1024 */
};

struct Statistics {
    uint64_t pixels = 0;
    uint64_t history_used = 0;
    uint64_t rejected_bounds = 0;
    uint64_t rejected_depth = 0;
    uint64_t rejected_reactive = 0;
    std::string history_reset;
};

struct Result {
    uint32_t width = 0, height = 0;
    std::vector<uint32_t> xrgb;
    Statistics statistics;
};

/* Integer-only, encoded-LDR reference. No transfer function is assumed. */
class Reference {
public:
    explicit Reference(Options options = {});
    Result process(const Frame& frame);
    void reset();
    // Read-only Q8 history for deterministic full-frame RTL memory fixtures.
    const std::vector<ColorQ8>& history_q8() const { return history_color_; }
private:
    Options options_;
    bool have_history_ = false;
    taau_frame_metadata history_meta_{};
    std::vector<ColorQ8> history_color_;
    std::vector<uint8_t> history_depth_;
};

void write_ppm(const std::string& path, const Result& result);
void write_xrgb(const std::string& path, const Result& result);

} // namespace taau
#endif
