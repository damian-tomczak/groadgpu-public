#include "taau_reference.h"
#include "../include/taau_geometry.h"
#include <algorithm>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <stdexcept>

namespace fs = std::filesystem;
namespace {
uint32_t number(const std::string& text, uint32_t maximum = UINT32_MAX) {
    if (text.empty() || text.find_first_not_of("0123456789") != std::string::npos)
        throw std::runtime_error("invalid integer: " + text);
    const auto n = std::stoull(text);
    if (n > maximum) throw std::runtime_error("integer out of range: " + text);
    return uint32_t(n);
}
void unused_path(const fs::path& path) {
    if (fs::exists(path)) throw std::runtime_error("refusing to overwrite " + path.string());
}
void ensure_directory(const fs::path& path) {
    if (!fs::create_directories(path) && !fs::is_directory(path))
        throw std::runtime_error("cannot create directory " + path.string());
}
std::string quoted(const std::string& text) {
    std::ostringstream result;
    result << '"';
    for (const unsigned char c : text) {
        if (c == '"' || c == '\\') result << '\\' << c;
        else if (c < 32 || c >= 127) result << "\\u00" << std::hex << std::setw(2) << std::setfill('0') << unsigned(c);
        else result << c;
    }
    result << '"';
    return result.str();
}
uint64_t checksum(const std::vector<uint8_t>& bytes) {
    uint64_t h = UINT64_C(14695981039346656037);
    for (auto b : bytes) { h ^= b; h *= UINT64_C(1099511628211); }
    return h;
}
uint64_t packed(taau::ColorQ8 c) { return uint64_t(c.r) << 32 | uint64_t(c.g) << 16 | c.b; }
int32_t signed32(uint32_t n) { return n <= INT32_MAX ? int32_t(n) : int32_t(int64_t(n) - (INT64_C(1) << 32)); }
void vectors(const std::string& prefix, uint32_t count) {
    if (!count || count > 10000000) throw std::runtime_error("vector count must be 1..10000000");
    const auto rp = prefix + ".resolve.txt", bp = prefix + ".bilinear.txt";
    unused_path(rp); unused_path(bp);
    if (!fs::path(prefix).parent_path().empty()) ensure_directory(fs::path(prefix).parent_path());
    std::ofstream resolve(rp), bilinear(bp);
    if (!resolve || !bilinear) throw std::runtime_error("cannot create vector files");
    resolve << std::hex; bilinear << std::hex;
    uint32_t state = 0x75a04e31;
    const auto random = [&]() { state ^= state << 13; state ^= state >> 17; state ^= state << 5; return state; };
    const auto color = [&]() { return taau::ColorQ8{uint16_t(random()), uint16_t(random()), uint16_t(random())}; };
    for (uint32_t i = 0; i < count; ++i) {
        taau::PixelResolveInput in;
        in.current = color(); in.history = color();
        const auto a = color(), b = color();
        in.neighborhood_min = {std::min(a.r, b.r), std::min(a.g, b.g), std::min(a.b, b.b)};
        in.neighborhood_max = {std::max(a.r, b.r), std::max(a.g, b.g), std::max(a.b, b.b)};
        in.current_depth = signed32(random()); in.previous_depth = in.current_depth;
        in.depth_threshold_q24 = random();
        switch (i % 8) {
            case 0: in.current_depth = INT32_MIN; in.previous_depth = INT32_MAX - 1; break;
            case 1: in.current_depth = TAAU_DEPTH_CLEAR; break;
            case 2: in.previous_depth = TAAU_DEPTH_CLEAR; break;
            case 3: in.previous_depth = signed32(random()); break;
            case 4: in.current_depth = 16384; in.previous_depth = 0; in.depth_threshold_q24 = 16384; break;
            case 5: in.current_depth = -16385; in.previous_depth = 0; in.depth_threshold_q24 = 16384; break;
            default: break;
        }
        in.history_valid = (random() % 8) != 0; in.in_bounds = (random() % 8) != 0;
        in.reactive = i % 8 == 6 ? 255 : uint8_t(random());
        in.base_weight_q8 = i % 8 == 7 ? 256 : uint16_t(random() % 257);
        if (i < 16) {
            in.current = {0, 65535, 32768}; in.history = {65535, 0, 65535};
            in.neighborhood_min = {0, 32768, 12345}; in.neighborhood_max = {16384, 65535, 12345};
            in.history_valid = in.in_bounds = true;
            in.current_depth = in.previous_depth = 123;
            in.base_weight_q8 = i < 4 ? 256 : (i < 8 ? 0 : 224);
            in.reactive = uint8_t((i % 4) * 85);
            if (i == 12) { in.current_depth = INT32_MIN; in.previous_depth = INT32_MAX - 1; in.depth_threshold_q24 = UINT32_MAX - 1; }
            if (i == 13) { in.current_depth = INT32_MIN; in.previous_depth = INT32_MAX - 1; in.depth_threshold_q24 = UINT32_MAX - 2; }
            if (i == 14) in.current_depth = TAAU_DEPTH_CLEAR;
            if (i == 15) in.in_bounds = false;
        }
        const auto result = taau::resolve_pixel(in);
        resolve << packed(in.current) << ' ' << packed(in.history) << ' ' << packed(in.neighborhood_min) << ' '
                << packed(in.neighborhood_max) << ' ' << uint32_t(in.current_depth) << ' ' << uint32_t(in.previous_depth)
                << ' ' << in.history_valid << ' ' << in.in_bounds << ' ' << unsigned(in.reactive) << ' '
                << in.base_weight_q8 << ' ' << in.depth_threshold_q24 << ' ' << i << ' ' << packed(result.color)
                << ' ' << result.weight_q8 << ' ' << result.history_used << '\n';
        auto c0 = color(), c1 = color(), c2 = color(), c3 = color();
        uint16_t fx = uint16_t(random()), fy = uint16_t(random());
        if (i < 16) {
            const uint16_t endpoints[4] = {0, 1, 32768, 65535};
            c0 = {0, 65535, 1}; c1 = {65535, 0, 0}; c2 = c1; c3 = c0;
            fx = endpoints[i % 4]; fy = endpoints[i / 4];
        }
        const auto blended = taau::bilinear_q8(c0, c1, c2, c3, fx, fy);
        bilinear << packed(c0) << ' ' << packed(c1) << ' ' << packed(c2) << ' ' << packed(c3) << ' '
                 << fx << ' ' << fy << ' ' << i << ' ' << packed(blended) << '\n';
    }
    resolve.close(); bilinear.close();
    if (!resolve || !bilinear) throw std::runtime_error("failed writing vector files");
    std::cout << "generated " << count << " resolve and " << count << " bilinear vectors\n";
}

void synthetic(const fs::path& directory, uint32_t count) {
    constexpr uint32_t w = TAAU_INPUT_WIDTH, h = TAAU_INPUT_HEIGHT;
    constexpr uint32_t ow = TAAU_OUTPUT_WIDTH, oh = TAAU_OUTPUT_HEIGHT;
    if (!count || count > 10000) throw std::runtime_error("synthetic count must be 1..10000");
    ensure_directory(directory);
    constexpr uint32_t flags = TAAU_FRAME_DEPTH_VALID | TAAU_FRAME_MOTION_VALID | TAAU_FRAME_REACTIVE_VALID;
    for (uint32_t i = 0; i < count; ++i) {
        std::ostringstream name; name << "frame-" << std::setw(6) << std::setfill('0') << i << ".gtau";
        const auto path = directory / name.str(); unused_path(path);
        auto frame = taau::make_frame(w, h, ow, oh, flags | (i ? 0 : TAAU_FRAME_RESET_HISTORY));
        frame.meta.frame_id = i;
        frame.meta.previous_frame_id = i ? i - 1 : TAAU_NO_PREVIOUS_FRAME;
        frame.meta.jitter_x_q16 = i % 2 ? 16384 : -16384;
        frame.meta.jitter_y_q16 = i % 4 < 2 ? -8192 : 8192;
        if (i) {
            frame.meta.previous_jitter_x_q16 = (i - 1) % 2 ? 16384 : -16384;
            frame.meta.previous_jitter_y_q16 = (i - 1) % 4 < 2 ? -8192 : 8192;
        }
        for (uint32_t y = 0; y < h; ++y) for (uint32_t x = 0; x < w; ++x) {
            /* Scene translates left one input pixel/frame. Analytic raster samples include jitter. */
            const int64_t sx = int64_t(x) * 65536 - frame.meta.jitter_x_q16 + int64_t(i) * 65536;
            const int64_t sy = int64_t(y) * 65536 - frame.meta.jitter_y_q16;
            const uint32_t gx = uint32_t(std::max<int64_t>(0, sx) / 65536);
            const uint32_t gy = uint32_t(std::max<int64_t>(0, sy) / 65536);
            const bool object = (gx % std::max(8u, w)) > w / 3 && (gx % std::max(8u, w)) < w / 2 && gy > h / 3 && gy < h * 2 / 3;
            const uint32_t check = ((gx / 8) ^ (gy / 8)) & 1;
            uint32_t c = object ? 0x00f06020 : ((gx * 3 & 255) << 16) | ((gy * 5 & 255) << 8) | (check ? 224 : 32);
            const bool overlay = y < std::max(1u, h / 20) && x < std::max(1u, w / 3);
            if (overlay) c = 0x00ffffff;
            taau::set_color(frame, x, y, c);
            taau::set_depth(frame, x, y, object ? 4194304 : 12582912);
            taau::set_motion(frame, x, y, 16, 0);
            taau::set_reactive(frame, x, y, overlay ? 255 : 0);
        }
        taau::write_frame(path.string(), frame);
    }
    std::cout << "generated " << count << " synthetic frames in " << directory.string() << '\n';
}

int run(int argc, char** argv) {
    taau::Options options;
    fs::path directory;
    std::vector<std::string> inputs;
    for (int i = 2; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--spatial") options.temporal = false;
        else if (arg == "--out-dir" && i + 1 < argc) directory = argv[++i];
        else if (arg == "--history-weight" && i + 1 < argc) options.history_weight_q8 = uint16_t(number(argv[++i], 256));
        else if (arg == "--depth-threshold" && i + 1 < argc) options.depth_threshold_q24 = number(argv[++i]);
        else if (arg.rfind("--", 0) == 0) throw std::runtime_error("unknown/incomplete option " + arg);
        else inputs.push_back(arg);
    }
    if (directory.empty() || inputs.empty()) throw std::runtime_error("run requires --out-dir DIR and ordered input frames");
    ensure_directory(directory);
    const auto manifest_path = directory / "manifest.jsonl"; unused_path(manifest_path);
    std::ofstream manifest(manifest_path);
    if (!manifest) throw std::runtime_error("cannot create manifest");
    taau::Reference reference(options);
    for (size_t i = 0; i < inputs.size(); ++i) {
        std::ostringstream stem; stem << "output-" << std::setw(6) << std::setfill('0') << i;
        const auto ppm_path = directory / (stem.str() + ".ppm"), raw_path = directory / (stem.str() + ".xrgb");
        unused_path(ppm_path); unused_path(raw_path);
        const auto frame = taau::read_frame(inputs[i]);
        if (!taau_geometry_supported(frame.meta.input_width, frame.meta.input_height,
                                     frame.meta.output_width, frame.meta.output_height))
            throw std::runtime_error("only 640x360 -> 1280x720 is supported");
        const auto output = reference.process(frame);
        taau::write_ppm(ppm_path.string(), output); taau::write_xrgb(raw_path.string(), output);
        const auto& s = output.statistics;
        std::ostringstream hash; hash << std::hex << std::setw(16) << std::setfill('0') << checksum(taau::encode_frame(frame));
        manifest << "{\"input\":" << quoted(inputs[i]) << ",\"input_fnv1a64\":" << quoted(hash.str())
                 << ",\"frame_id\":" << frame.meta.frame_id << ",\"previous_frame_id\":" << frame.meta.previous_frame_id
                 << ",\"input_width\":" << frame.meta.input_width << ",\"input_height\":" << frame.meta.input_height
                 << ",\"output_width\":" << output.width << ",\"output_height\":" << output.height
                 << ",\"temporal\":" << (options.temporal ? "true" : "false")
                 << ",\"history_weight_q8\":" << options.history_weight_q8 << ",\"depth_threshold_q24\":" << options.depth_threshold_q24
                 << ",\"color_domain\":\"encoded-LDR\",\"output\":" << quoted(raw_path.filename().string())
                 << ",\"pixels\":" << s.pixels << ",\"history_used\":" << s.history_used
                 << ",\"rejected_bounds\":" << s.rejected_bounds << ",\"rejected_depth\":" << s.rejected_depth
                 << ",\"rejected_reactive\":" << s.rejected_reactive << ",\"history_reset\":" << quoted(s.history_reset) << "}\n";
        manifest.flush();
        if (!manifest) throw std::runtime_error("cannot write manifest");
        std::cout << inputs[i] << ": " << s.pixels << " pixels, " << s.history_used << " history, reset=" << s.history_reset << '\n';
    }
    return 0;
}
std::vector<uint8_t> raw(const std::string& path, size_t size) {
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in || in.tellg() != std::streamoff(size)) throw std::runtime_error("wrong full-frame byte count: " + path);
    std::vector<uint8_t> bytes(size); in.seekg(0);
    in.read(reinterpret_cast<char*>(bytes.data()), std::streamsize(size));
    if (!in) throw std::runtime_error("cannot read " + path);
    return bytes;
}
uint64_t number64(const std::string& text) {
    if (text.empty() || text.find_first_not_of("0123456789") != std::string::npos)
        throw std::runtime_error("invalid unsigned integer: " + text);
    return std::stoull(text);
}
int32_t signed_number(const std::string& text) {
    const bool negative = !text.empty() && text[0] == '-';
    const auto magnitude = number64(negative ? text.substr(1) : text);
    if (magnitude > (negative ? UINT64_C(2147483648) : UINT64_C(2147483647)))
        throw std::runtime_error("signed integer out of range: " + text);
    return int32_t(negative ? -int64_t(magnitude) : int64_t(magnitude));
}
int pack(int argc, char** argv) {
    constexpr uint32_t width = TAAU_INPUT_WIDTH, height = TAAU_INPUT_HEIGHT;
    constexpr uint32_t ow = TAAU_OUTPUT_WIDTH, oh = TAAU_OUTPUT_HEIGHT;
    uint32_t flags = 0;
    uint32_t color_stride = 0, depth_stride = 0, motion_stride = 0, reactive_stride = 0;
    uint64_t id = 0, previous = TAAU_NO_PREVIOUS_FRAME;
    int32_t jx = 0, jy = 0, pjx = 0, pjy = 0;
    std::string color, depth, motion, reactive, output;
    for (int i = 2; i < argc; ++i) {
        const std::string option = argv[i];
        if (option == "--reset") { flags |= TAAU_FRAME_RESET_HISTORY; continue; }
        if (option == "--static") { flags |= TAAU_FRAME_STATIC_CAMERA_SCENE; continue; }
        if (i + 1 == argc) throw std::runtime_error("missing value for " + option);
        const std::string value = argv[++i];
        if (option == "--color") color = value;
        else if (option == "--depth") depth = value;
        else if (option == "--motion") motion = value;
        else if (option == "--reactive") reactive = value;
        else if (option == "--output") output = value;
        else if (option == "--color-stride") color_stride = number(value);
        else if (option == "--depth-stride") depth_stride = number(value);
        else if (option == "--motion-stride") motion_stride = number(value);
        else if (option == "--reactive-stride") reactive_stride = number(value);
        else if (option == "--frame-id") id = number64(value);
        else if (option == "--previous-frame-id") previous = number64(value);
        else if (option == "--jitter-x") jx = signed_number(value);
        else if (option == "--jitter-y") jy = signed_number(value);
        else if (option == "--previous-jitter-x") pjx = signed_number(value);
        else if (option == "--previous-jitter-y") pjy = signed_number(value);
        else throw std::runtime_error("unknown pack option " + option);
    }
    if (color.empty() || output.empty())
        throw std::runtime_error("pack requires --color and --output (640x360 -> 1280x720)");
    unused_path(output);
    if (!depth.empty()) flags |= TAAU_FRAME_DEPTH_VALID;
    if (!motion.empty()) flags |= TAAU_FRAME_MOTION_VALID;
    if (!reactive.empty()) flags |= TAAU_FRAME_REACTIVE_VALID;
    auto frame = taau::make_frame(width, height, ow, oh, flags);
    frame.meta.frame_id = id; frame.meta.previous_frame_id = previous;
    frame.meta.jitter_x_q16 = jx; frame.meta.jitter_y_q16 = jy;
    frame.meta.previous_jitter_x_q16 = pjx; frame.meta.previous_jitter_y_q16 = pjy;
    if (color_stride) frame.meta.color_stride = color_stride;
    if (depth_stride) frame.meta.depth_stride = depth_stride;
    if (motion_stride) frame.meta.motion_stride = motion_stride;
    if (reactive_stride) frame.meta.reactive_stride = reactive_stride;
    const uint64_t total = TAAU_FRAME_HEADER_BYTES + uint64_t(height) *
        (uint64_t(frame.meta.color_stride) + frame.meta.depth_stride + frame.meta.motion_stride + frame.meta.reactive_stride);
    if (total > TAAU_FRAME_MAX_BYTES) throw std::runtime_error("packed frame exceeds byte limit");
    frame.color = raw(color, size_t(height) * frame.meta.color_stride);
    if (!depth.empty()) frame.depth = raw(depth, size_t(height) * frame.meta.depth_stride);
    if (!motion.empty()) frame.motion = raw(motion, size_t(height) * frame.meta.motion_stride);
    if (!reactive.empty()) frame.reactive = raw(reactive, size_t(height) * frame.meta.reactive_stride);
    taau::write_frame(output, frame);
    std::cout << "packed frame " << id << " into " << output << '\n';
    return 0;
}
int compare(uint32_t w, uint32_t h, const std::string& expected, const std::string& actual) {
    if (!w || !h || w > TAAU_FRAME_MAX_DIMENSION || h > TAAU_FRAME_MAX_DIMENSION || uint64_t(w) * h > TAAU_FRAME_MAX_PIXELS)
        throw std::runtime_error("invalid comparison dimensions");
    const auto a = raw(expected, size_t(w) * h * 4), b = raw(actual, size_t(w) * h * 4);
    uint64_t pixels = 0, channels = 0, absolute_error = 0, square_error = 0;
    unsigned maximum_error = 0;
    for (size_t i = 0; i < a.size(); i += 4) {
        bool differs = false;
        for (size_t c = 0; c < 3; ++c) {
            const unsigned difference = unsigned(std::abs(int(a[i + c]) - int(b[i + c])));
            differs |= difference != 0; channels += difference != 0;
            absolute_error += difference; square_error += difference * difference;
            maximum_error = std::max(maximum_error, difference);
        }
        pixels += differs;
    }
    std::cout << "{\"pixels\":" << uint64_t(w) * h << ",\"different_pixels\":" << pixels
              << ",\"different_channels\":" << channels << ",\"max_channel_error\":" << maximum_error
              << ",\"absolute_error_sum\":" << absolute_error << ",\"squared_error_sum\":" << square_error
              << ",\"mean_absolute_error\":" << std::setprecision(12) << double(absolute_error) / (double(w) * h * 3)
              << ",\"mean_squared_error\":" << double(square_error) / (double(w) * h * 3) << "}\n";
    return pixels ? 1 : 0;
}
void usage() {
    std::cerr << "Usage:\n  taau_reference run --out-dir DIR [--spatial] [--history-weight 0..256] [--depth-threshold Q24] FRAME...\n"
              << "  taau_reference synthetic DIR [COUNT]  (640x360 -> 1280x720)\n"
              << "  taau_reference vectors OUTPUT_PREFIX [COUNT]\n"
              << "  taau_reference pack --color FILE --output FILE [--depth FILE] [--motion FILE | --static] [--reactive FILE] [--reset] [metadata options]  (640x360 -> 1280x720)\n"
              << "  taau_reference compare WIDTH HEIGHT EXPECTED.xrgb ACTUAL.xrgb\n";
}
} // namespace
int main(int argc, char** argv) {
    try {
        if (argc < 2) { usage(); return 2; }
        const std::string command = argv[1];
        if (command == "run") return run(argc, argv);
        if (command == "pack") return pack(argc, argv);
        if (command == "vectors" && (argc == 3 || argc == 4)) { vectors(argv[2], argc == 4 ? number(argv[3]) : 10000); return 0; }
        if (command == "synthetic" && (argc == 3 || argc == 4)) {
            synthetic(argv[2], argc == 4 ? number(argv[3]) : 8); return 0;
        }
        if (command == "compare" && argc == 6) return compare(number(argv[2]), number(argv[3]), argv[4], argv[5]);
        usage(); return 2;
    } catch (const std::exception& e) { std::cerr << "taau_reference: " << e.what() << '\n'; return 2; }
}
