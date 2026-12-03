/* Fixed scratch-memory transfer probe. No renderer or CPU upscaler. */
extern "C" {
#include "../client/taau_native_memory_probe.h"
}
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <limits>
#include <sstream>
#include <stdexcept>
#include <string>
#include <system_error>
#include <vector>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
static volatile std::sig_atomic_t interrupted = 0;
#ifdef TAAU_MEMORY_PROBE_SOFTWARE_FIXTURE
static constexpr bool software_only = true;
#else
static constexpr bool software_only = false;
#endif

struct Options {
    std::string device;
    fs::path output;
    unsigned iterations = 1;
    uint64_t seed = UINT64_C(0x47524f41444d454d);
};

struct Trial {
    unsigned iteration = 0;
    double setup_ms = 0, read_ms = 0, verification_ms = 0, cleanup_ms = 0;
    bool setup_complete = false, read_attempted = false, read_complete = false;
    bool verification_complete = false, guards_before_ok = false, guards_after_ok = false;
    bool release_attempted = false, release_succeeded = false;
    size_t compared_bytes = 0, mismatch_bytes = 0;
    size_t first_mismatch = std::numeric_limits<size_t>::max();
    taau_native_memory_probe_stats stats{};
};

static double milliseconds(Clock::time_point start)
{
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

static const char *hardware_execution_json(bool attempted, bool opened)
{
    if (software_only || !attempted) return "false";
    return opened ? "true" : "null";
}

static void require(bool value, const char *message)
{
    if (!value) throw std::runtime_error(message);
}

static void checked(int result)
{
    if (result) throw std::system_error(errno ? errno : EIO, std::generic_category());
    if (interrupted) throw std::system_error(EINTR, std::generic_category());
}

static uint64_t number(const std::string &text)
{
    require(!text.empty() && text.front() >= '0' && text.front() <= '9', "invalid unsigned integer");
    char *end = nullptr;
    errno = 0;
    const auto value = std::strtoull(text.c_str(), &end, 0);
    require(!errno && end == text.c_str() + text.size(), "invalid unsigned integer");
    return value;
}

static Options options(int argc, char **argv)
{
    Options value;
    for (int index = 1; index < argc; ++index) {
        const std::string key = argv[index];
        if (key == "--help") {
            std::cout << "Usage: taau_memory_read_probe --device /dev/gowin_pcie_demo --output NEW_DIR "
                         "[--iterations 1..16] [--seed UINT64]\n"
                         "Requires the matching diagnostic image. Wire version "
                      << TAAU_MEMORY_PROBE_WIRE_VERSION << ", OPEN capability "
                      << TAAU_MEMORY_PROBE_OPEN_CAPABILITY << ". "
                         "Writes a seeded 3686400-byte scratch pattern, then times only its full readback. "
                         "No EXEC, renderer, resolution selector or software fallback.\n";
            std::exit(0);
        }
        require(index + 1 < argc, "missing option value");
        const std::string argument = argv[++index];
        if (key == "--device") value.device = argument;
        else if (key == "--output") value.output = argument;
        else if (key == "--seed") value.seed = number(argument);
        else if (key == "--iterations") {
            const uint64_t count = number(argument);
            require(count >= 1 && count <= 16, "iterations must be1..16");
            value.iterations = static_cast<unsigned>(count);
        } else throw std::runtime_error("unknown option");
    }
    require(!value.device.empty() && value.device.front() == '/' && !value.output.empty(),
            "absolute device and new output directory required");
    return value;
}

static std::string quoted(const std::string &text)
{
    std::ostringstream output;
    output << '"';
    for (const unsigned char byte : text) {
        if (byte == '"' || byte == '\\') output << '\\' << static_cast<char>(byte);
        else if (byte < 32 || byte >= 127) output << '?';
        else output << static_cast<char>(byte);
    }
    output << '"';
    return output.str();
}

static void save(const fs::path &path, const std::string &text)
{
    const int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) throw std::system_error(errno, std::generic_category(), "create result");
    size_t offset = 0;
    while (offset < text.size()) {
        const ssize_t count = write(fd, text.data() + offset, text.size() - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            const int error = errno ? errno : EIO;
            close(fd);
            throw std::system_error(error, std::generic_category(), "write result");
        }
        offset += static_cast<size_t>(count);
    }
    if (close(fd)) throw std::system_error(errno, std::generic_category(), "close result");
}

static unsigned char pattern(uint64_t seed, unsigned iteration, size_t offset)
{
    uint64_t value = seed ^ (UINT64_C(0x9e3779b97f4a7c15) * (iteration + 1u));
    value ^= UINT64_C(0xd6e8feb86659fd93) * static_cast<uint64_t>(offset + 1u);
    value ^= value >> 32;
    value *= UINT64_C(0xbf58476d1ce4e5b9);
    value ^= value >> 29;
    return static_cast<unsigned char>(value >> 24);
}

static void guards(taau_native_memory_probe *probe, const std::vector<unsigned char> &expected)
{
    unsigned char actual[TAAU_MEMORY_PROBE_GUARD_BYTES];
    for (const uint32_t offset : {0u, TAAU_MEMORY_PROBE_GUARD_BYTES + TAAU_MEMORY_PROBE_DATA_BYTES}) {
        checked(taau_native_memory_probe_read_small(probe, offset, actual, sizeof actual));
        for (size_t byte = 0; byte < sizeof actual; ++byte)
            require(actual[byte] == expected[offset + byte], "scratch guard changed");
    }
}

static void counters(std::ostream &output, const taau_native_memory_probe_stats &value)
{
    output << "{\"range_commands\":" << value.range_commands
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
           << ",\"stream_commands\":" << value.stream_commands
           << ",\"stream_ioctls\":" << value.dma.stream_reads
           << ",\"kernel_fence_polls\":" << value.dma.stream_fence_polls
           << ",\"kernel_stream_wait_ns\":" << value.dma.stream_wait_ns
#else
           << ",\"stream_commands\":0"
#endif
           << ",\"raw_read_commands\":" << value.raw_read_commands
           << ",\"EXEC_commands\":" << value.exec_commands
           << ",\"reply_chunks\":" << value.reply_chunks
           << ",\"output_bytes\":" << value.output_bytes
           << ",\"mailbox_polls\":" << value.mailbox_polls
           << ",\"dma_ioctls\":" << value.dma.ioctls
           << ",\"descriptor_submits\":" << value.dma.descriptor_submits
           << ",\"status_pairs\":" << value.dma.status_pairs
           << ",\"bar_reads\":" << value.dma.bar_reads
           << ",\"bar_writes\":" << value.dma.bar_writes
           << ",\"counter_overflow\":" << (value.dma.overflow ? "true" : "false") << '}';
}

static void command_timing(std::ostream &output, const taau_native_memory_probe_timing &value)
{
    output << "{\"timing_valid\":" << (value.valid ? "true" : "false")
           << ",\"overflow\":" << (value.overflow ? "true" : "false")
           << ",\"commands_total_ns\":" << value.commands_ns
           << ",\"prep_crc_ns\":" << value.prep_crc_ns
           << ",\"h2c_echo_ns\":" << value.h2c_echo_ns
           << ",\"c2h_receive_ns\":" << value.c2h_receive_ns
           << ",\"pause_call_ns\":" << value.pause_ns
           << ",\"validation_and_other_ns\":" << value.validation_and_other_ns
           << ",\"payload_crc_ns\":" << value.payload_crc_ns << '}';
}

int main(int argc, char **argv)
{
    Options config;
    try {
        config = options(argc, argv);
        require(fs::create_directory(config.output), "output directory must be new");
        require(chmod(config.output.c_str(), 0700) == 0, "cannot protect output directory");
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 2;
    }
    std::signal(SIGINT, [](int signal) { interrupted = signal; });
    std::signal(SIGTERM, [](int signal) { interrupted = signal; });
    const auto total_start = Clock::now();
    std::vector<int> locks;
    std::vector<Trial> trials;
    taau_native_memory_probe *probe = nullptr;
    bool device_api_attempted = false, opened = false, abort_attempted = false;
    bool close_attempted = false, close_succeeded = false;
    double open_ms = 0, close_ms = 0;
    int first_error = 0, close_error = 0;
    std::string stage = "operation-locks", failure;
    try {
        if (!software_only) {
            for (const char *path : {"/run/lock/tang-dma-check.lock", "/run/groadgpu-release-flash.lock"}) {
                const int fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
                if (fd < 0) throw std::system_error(errno, std::generic_category(), "operation lock");
                locks.push_back(fd);
                struct stat info{};
                require(fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == geteuid() &&
                        !(info.st_mode & 0022), "unsafe operation lock");
                checked(flock(fd, LOCK_EX | LOCK_NB));
            }
        }
        stage = "open-diagnostic-device";
        device_api_attempted = true;
        auto start = Clock::now();
        const int created = taau_native_memory_probe_create(&probe, config.device.c_str());
        open_ms = milliseconds(start);
        opened = created == 0;
        checked(created);
        for (unsigned iteration = 0; iteration < config.iterations; ++iteration) {
            trials.emplace_back();
            auto &trial = trials.back();
            trial.iteration = iteration;
            stage = "seed-write-and-before-guards";
            start = Clock::now();
            std::vector<unsigned char> expected(TAAU_MEMORY_PROBE_WINDOW_BYTES);
            for (size_t byte = 0; byte < expected.size(); ++byte) expected[byte] = pattern(config.seed, iteration, byte);
            checked(taau_native_memory_probe_write(probe, 0, expected.data(), expected.size()));
            guards(probe, expected);
            trial.guards_before_ok = true;
            checked(taau_native_memory_probe_lease(probe, static_cast<uint64_t>(iteration) + 1u));
            trial.setup_ms = milliseconds(start);
            trial.setup_complete = true;
            stage = "timed-read-all";
            trial.read_attempted = true;
            start = Clock::now();
            const int read_result = taau_native_memory_probe_read_all(probe, &trial.stats);
            trial.read_ms = milliseconds(start);
            checked(read_result);
            require(trial.stats.raw_read_commands == 0 && trial.stats.exec_commands == 0 &&
#if defined(TAAU_NATIVE_READ_STREAM) && TAAU_NATIVE_READ_STREAM
                    trial.stats.stream_commands == 1 && trial.stats.range_commands == 0 &&
                    trial.stats.reply_chunks == 1 &&
#else
                    trial.stats.range_commands == 59 &&
                    trial.stats.reply_chunks == 1226 &&
#endif
                    trial.stats.output_bytes == TAAU_MEMORY_PROBE_DATA_BYTES && !trial.stats.dma.overflow,
                    "unexpected read coverage or counters");
            trial.read_complete = true;
            stage = "after-guards-and-full-mapping-verification";
            start = Clock::now();
            guards(probe, expected);
            trial.guards_after_ok = true;
            taau_native_memory_probe_view view{};
            checked(taau_native_memory_probe_mapping(probe, &view));
            require(view.pixels && view.bytes == TAAU_MEMORY_PROBE_DATA_BYTES, "unexpected read-only mapping layout");
            for (size_t byte = 0; byte < view.bytes; ++byte) {
                if (view.pixels[byte] != expected[TAAU_MEMORY_PROBE_GUARD_BYTES + byte]) {
                    if (!trial.mismatch_bytes) trial.first_mismatch = byte;
                    ++trial.mismatch_bytes;
                }
            }
            trial.compared_bytes = view.bytes;
            trial.verification_ms = milliseconds(start);
            trial.verification_complete = true;
            require(!trial.mismatch_bytes, "full scratch-memory comparison failed");
            stage = "release-lease";
            trial.release_attempted = true;
            start = Clock::now();
            const int released = taau_native_memory_probe_release(probe);
            trial.cleanup_ms = milliseconds(start);
            checked(released);
            trial.release_succeeded = true;
        }
    } catch (const std::system_error &error) {
        first_error = error.code().value();
        failure = error.what();
    } catch (const std::exception &error) {
        first_error = EPROTO;
        failure = error.what();
    }
    if (probe && first_error) {
        abort_attempted = true;
        (void)taau_native_memory_probe_abort(probe, first_error);
    }
    if (probe) {
        close_attempted = true;
        const auto start = Clock::now();
        const int closed = taau_native_memory_probe_close(probe);
        close_error = closed ? (errno ? errno : EIO) : 0;
        close_ms = milliseconds(start);
        close_succeeded = closed == 0;
        if (close_error && !first_error) { first_error = close_error; stage = "close-quiesce"; failure = "close/quiesce failed"; }
    }
    for (const int fd : locks) close(fd);
    const bool success = first_error == 0 && close_succeeded && trials.size() == config.iterations;
    std::ostringstream report;
    report << std::boolalpha << "{\"schema\":\"groad-memory-read-probe-v1\",\"result\":"
           << quoted(success ? (software_only ? "software-fixture-complete" : "memory-read-and-compare-pass") : "error")
           << ",\"software_only\":" << software_only << ",\"device_api_attempted\":" << device_api_attempted
           << ",\"hardware_executed\":" << hardware_execution_json(device_api_attempted, opened)
           << ",\"renderer_executed\":false,\"CPU_scaling_executed\":false,\"CPU_writes_to_exported_mapping\":false"
           << ",\"wire_protocol_version\":" << TAAU_MEMORY_PROBE_WIRE_VERSION
           << ",\"required_OPEN_capability\":" << TAAU_MEMORY_PROBE_OPEN_CAPABILITY
           << ",\"scratch_base\":" << TAAU_MEMORY_PROBE_WINDOW_BASE
           << ",\"data_base\":" << TAAU_MEMORY_PROBE_DATA_BASE << ",\"data_bytes\":" << TAAU_MEMORY_PROBE_DATA_BYTES
           << ",\"guard_bytes_each\":64,\"seed\":" << config.seed << ",\"requested_iterations\":" << config.iterations
           << ",\"open_ms\":" << open_ms << ",\"close_ms\":" << close_ms << ",\"total_ms\":" << milliseconds(total_start)
           << ",\"abort_attempted\":" << abort_attempted
           << ",\"close_attempted\":" << close_attempted << ",\"close_succeeded\":" << close_succeeded
           << ",\"errno\":" << first_error << ",\"close_errno\":" << close_error << ",\"failure_stage\":" << quoted(first_error ? stage : "none")
           << ",\"error\":" << quoted(failure)
           << ",\"read_timing_scope\":\"read_all CPU wall including protocol CRC and BEGIN/DATA/FENCE/END; excludes seed/write/guards/mapping verification/lease/release/close\""
           << ",\"command_timing_scope\":" << quoted(TAAU_MEMORY_PROBE_WIRE_VERSION==6u ?
               "READ_STREAM control plus blocking bulk DMA and whole-payload CRC, excluding BEGIN/END; C2H includes kernel completion waiting; residual includes validation" :
               "Existing CPU timings partition READ_RANGE commands only, excluding BEGIN/END; echo is a round trip, C2H includes header/DATA/FENCE and nested DMA waits, pause is mailbox pacing, residual includes validation and payload CRC")
           << ",\"counter_scope\":\"read_all only; software call counts\",\"quiesce_scope\":\"close result; independent kernel/BME observation remains external\",\"iterations\":[";
    for (size_t index = 0; index < trials.size(); ++index) {
        const auto &trial = trials[index];
        if (index) report << ',';
        report << "{\"iteration\":" << trial.iteration << ",\"setup_ms\":";
        if (trial.setup_complete) report << trial.setup_ms; else report << "null";
        report << ",\"read_ms\":";
        if (trial.read_attempted) report << trial.read_ms; else report << "null";
        report << ",\"verification_ms\":";
        if (trial.verification_complete) report << trial.verification_ms; else report << "null";
        report << ",\"cleanup_ms\":" << trial.cleanup_ms << ",\"read_complete\":" << trial.read_complete
               << ",\"compared_bytes\":" << trial.compared_bytes << ",\"mismatch_bytes\":" << trial.mismatch_bytes
               << ",\"first_mismatch_offset\":";
        if (trial.mismatch_bytes) report << trial.first_mismatch; else report << "null";
        report << ",\"guards_before_ok\":" << trial.guards_before_ok << ",\"guards_after_ok\":" << trial.guards_after_ok
               << ",\"release_attempted\":" << trial.release_attempted << ",\"release_succeeded\":" << trial.release_succeeded
               << ",\"read_MiB_per_second\":";
        if (trial.read_complete && trial.read_ms > 0) report << (TAAU_MEMORY_PROBE_DATA_BYTES / 1048576.0) * 1000.0 / trial.read_ms;
        else report << "null";
        report << ",\"counters\":";
        counters(report, trial.stats);
        report << ",\"native_commands_timing\":";
        command_timing(report, trial.stats.timing);
        report << '}';
    }
    report << "]}\n";
    try { save(config.output / "result.json", report.str()); }
    catch (const std::exception &error) { std::cerr << error.what() << '\n'; return 1; }
    std::cout << report.str();
    return success ? 0 : 1;
}
