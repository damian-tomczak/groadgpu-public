/* Exercise the actual UMD completion and benchmark accounting without a GPU. */
#define clock_gettime completion_test_clock
#include "groad_umd.c"
#include <assert.h>
#include <limits.h>

static uint64_t test_time_ns;

int completion_test_clock(clockid_t clock_id, struct timespec *value)
{
    (void)clock_id;
    value->tv_sec = (time_t)(test_time_ns / UINT64_C(1000000000));
    value->tv_nsec = (long)(test_time_ns % UINT64_C(1000000000));
    return 0;
}

int main(void)
{
    struct groad_fps_counter counter = {.mode = "fpga"};
    struct groad_run_profiler profiler = {.mode = "fpga", .collect = true};
    struct groad_frame_profile profile = {0};
    struct groad_run run = {.fps_counter = &counter, .profiler = &profiler,
                            .frame_profile = &profile};
    struct groad_context context = {.run = &run};
    run.debug.profile_mode = GROAD_PROFILE_SUMMARY;
    run.debug.benchmark_skip_frames = 3;
    run.debug.benchmark_frames = 2;
    test_time_ns = UINT64_C(10000000);
    groad_fps_counter_reset(&counter);
    assert(groad_context_submission_limit(&context) == 5);

    /* Producing ahead does not count queued frames or start measurement. */
    for (unsigned produced = 0; produced < 4; ++produced) {
        test_time_ns += UINT64_C(1000000);
        groad_run_begin_frame(&run);
        assert(!run.benchmark_started && !run.benchmark_measured_frames);
        assert(!run.completed_frames);
    }
    for (unsigned completed = 1; completed <= 2; ++completed) {
        groad_context_finish_presented_frame(&context, completed);
        assert(run.completed_frames == completed);
        assert(!run.benchmark_started && !run.benchmark_measured_frames);
    }

    test_time_ns = UINT64_C(90000000);
    groad_context_finish_presented_frame(&context, 3);
    assert(run.benchmark_started && !run.benchmark_measured_frames);
    assert(counter.run_start_ns == test_time_ns);
    test_time_ns = UINT64_C(95000000);
    groad_run_begin_frame(&run);
    assert(counter.run_start_ns == UINT64_C(90000000));

    test_time_ns = UINT64_C(145000000);
    groad_context_finish_presented_frame(&context, 4);
    assert(run.benchmark_measured_frames == 1);
    assert(!groad_context_should_stop(&context));
    test_time_ns = UINT64_C(200000000);
    groad_context_finish_presented_frame(&context, 5);
    assert(run.benchmark_measured_frames == 2);
    assert(groad_context_should_stop(&context));
    assert(context.finished_frames == 5 && context.async_pipeline_used);
    assert(!profiler.totals.frames);
    groad_context_finish(&context, 100);
    assert(context.finished_frames == 5 && context.runtime_finished);

    /* The ordinary synchronous path still accumulates its frame profile. */
    struct groad_run legacy = {.profiler = &profiler, .frame_profile = &profile,
                               .benchmark_started = true};
    struct groad_context legacy_context = {.run = &legacy};
    groad_context_finish_frame(&legacy_context, 1);
    assert(profiler.totals.frames == 1);
    assert(legacy_context.finished_frames == 1);
    assert(!legacy_context.async_pipeline_used);
    assert(groad_context_submission_limit(&legacy_context) == 0);
    run.debug.benchmark_skip_frames = UINT_MAX;
    run.debug.benchmark_frames = UINT_MAX;
    assert(groad_context_submission_limit(&context) == (uint64_t)UINT_MAX * 2);
    groad_context_finish_presented_frame(NULL, 1);
    assert(groad_context_submission_limit(NULL) == 0);
    puts("PASS completion-based FPS, warmup, stop, legacy profiling and limits");
    return 0;
}
