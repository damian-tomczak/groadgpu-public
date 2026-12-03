#define _GNU_SOURCE
#ifndef PACING_MODEL_SOURCE
#define PACING_MODEL_SOURCE "test_taau_native_dma_ordering.c"
#endif
#ifndef PACING_DMA_SOURCE
#define PACING_DMA_SOURCE "taau_native_dma.c"
#endif
#define main retained_ordering_main
#include PACING_MODEL_SOURCE
#undef main
#undef _POSIX_C_SOURCE
#include PACING_DMA_SOURCE

static const uint32_t two_idle[] = {IDLE, IDLE};

struct clock_case {
    const char *name;
    bool flushed;
    uint32_t cached;
    int64_t start, time, step, deadline, injected;
    unsigned inject_at, read_error_at;
    bool all_ones, pause_error;
    const uint32_t *statuses;
    unsigned status_count, expected_clocks, expected_reads, expected_pauses;
    int error;
};

struct clock_model {
    struct clock_case spec;
    unsigned clocks, reads, pauses, aborts;
    int64_t time;
};

static int64_t clock_now(void *opaque)
{
    struct clock_model *m = opaque;
    ++m->clocks;
    if (m->clocks == m->spec.inject_at)
        return m->spec.injected;
    const int64_t value = m->time;
    if (m->time <= INT64_MAX - m->spec.step)
        m->time += m->spec.step;
    else
        m->time = INT64_MAX;
    return value;
}

static int clock_ioctl(void *opaque, int fd, unsigned long op, void *argument)
{
    (void)fd;
    struct clock_model *m = opaque;
    if (op == GOWIN_ABORT) {
        ++m->aborts;
        return 0;
    }
    CHECK(op == GOWIN_BAR_READ_DWORD);
    struct gowin_iotcl_param *status = argument;
    CHECK(status->bar_offset == 0x114u);
    ++m->reads;
    if (m->reads == m->spec.read_error_at) {
        if (m->spec.all_ones) {
            status->bar_dword = UINT32_MAX;
            return 0;
        }
        errno = ENODEV;
        return -1;
    }
    const unsigned index = m->reads - 1u < m->spec.status_count ?
                           m->reads - 1u : m->spec.status_count - 1u;
    status->bar_dword = m->spec.statuses[index];
    return 0;
}

static int clock_pause(void *opaque)
{
    struct clock_model *m = opaque;
    ++m->pauses;
    if (m->spec.pause_error) {
        errno = EINTR;
        return -1;
    }
    m->time += 20000;
    return 0;
}

static struct clock_case base_clock(const char *name)
{
    const struct clock_case c = {
        .name = name,
        .flushed = true,
        .cached = IDLE,
        .start = 1000,
        .time = 1000,
        .step = 250,
        .deadline = 1000000,
        .statuses = two_idle,
        .status_count = 2,
        .expected_clocks = 9,
        .expected_reads = 2
    };
    return c;
}

static void check_clock(struct clock_case c)
{
    struct clock_model m = {.spec = c, .time = c.time};
    struct taau_native_dma *d = calloc(1, sizeof *d);
    CHECK(d);
    d->fd = -1;
    d->submitted = true;
    d->status[0] = c.cached;
    d->status_observed[0] = true;
    d->io = (struct taau_native_dma_io){
        .opaque = &m,
        .ioctl = clock_ioctl,
        .now_ns = clock_now,
        .pause = clock_pause
    };
    errno = EDOM;
    const int result = await_h2c(d, c.start, c.deadline, c.flushed);
    CHECK(result == (c.error ? -1 : 0));
    CHECK(errno == (c.error ? c.error : EDOM));
    CHECK(m.clocks == c.expected_clocks && m.reads == c.expected_reads &&
          m.pauses == c.expected_pauses);
    CHECK(m.aborts == (c.error ? 1u : 0u));
    if (c.error) {
        const unsigned clocks = m.clocks, reads = m.reads;
        const unsigned char request[32] = {0};
        CHECK(taau_native_dma_echo(d, request, sizeof request) == -1 &&
              errno == c.error);
        CHECK(m.clocks == clocks && m.reads == reads && m.aborts == 1u);
    }
    CHECK(taau_native_dma_close(d) == (c.error ? -1 : 0));
    printf("CLOCK_CASE %s PASS\n", c.name);
}

static void clock_matrix(void)
{
    struct clock_case c = base_clock("exact1000ns");
    check_clock(c);

    c = base_clock("coarse1ns");
    c.step = 1;
    c.expected_clocks = 1005;
    check_clock(c);

    c = base_clock("constant-bounded");
    c.step = 0;
    c.expected_clocks = 4100;
    check_clock(c);

    c = base_clock("coarse1000ns");
    c.step = 1000;
    c.expected_clocks = 6;
    check_clock(c);

    c = base_clock("cachedBUSY-skip");
    c.cached = UINT32_C(0x40000000);
    c.expected_clocks = 4;
    check_clock(c);

    c = base_clock("legacy-skip");
    c.flushed = false;
    c.expected_clocks = 6;
    c.expected_reads = 3;
    check_clock(c);

    c = base_clock("expired-first-sample");
    c.time = c.deadline;
    c.error = ETIMEDOUT;
    c.expected_clocks = 1;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("clip-short-deadline");
    c.deadline = 1750;
    c.error = ETIMEDOUT;
    c.expected_clocks = 4;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("negative-clock");
    c.inject_at = 1;
    c.injected = -1;
    c.error = EIO;
    c.expected_clocks = 1;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("partial-clock-backward");
    c.inject_at = 3;
    c.injected = 1100;
    c.error = EIO;
    c.expected_clocks = 3;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("clock-fail-before-fresh");
    c.inject_at = 6;
    c.injected = -1;
    c.error = EIO;
    c.expected_clocks = 6;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("clock-fail-after-fresh");
    c.inject_at = 7;
    c.injected = -1;
    c.error = EIO;
    c.expected_clocks = 7;
    c.expected_reads = 1;
    check_clock(c);

    c = base_clock("deadline-before-fresh");
    c.deadline = 2200;
    c.error = ETIMEDOUT;
    c.expected_clocks = 6;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("deadline-after-fresh");
    c.deadline = 2400;
    c.error = ETIMEDOUT;
    c.expected_clocks = 7;
    c.expected_reads = 1;
    check_clock(c);

    c = base_clock("INT64-clipped-target");
    c.start = INT64_MAX - 1000000;
    c.time = INT64_MAX - 500;
    c.step = 100;
    c.deadline = INT64_MAX;
    c.error = ETIMEDOUT;
    c.expected_clocks = 6;
    c.expected_reads = 0;
    check_clock(c);

    c = base_clock("INT64-constant-cap");
    c.start = INT64_MAX - 1000000;
    c.time = INT64_MAX - 500;
    c.step = 0;
    c.deadline = INT64_MAX;
    c.expected_clocks = 4100;
    check_clock(c);

    static const uint32_t reset_idle[] = {
        IDLE, UINT32_C(0x40000000), IDLE, IDLE
    };
    c = base_clock("two-new-consecutive-IDLE");
    c.statuses = reset_idle;
    c.status_count = 4;
    c.expected_reads = 4;
    c.expected_clocks = 13;
    check_clock(c);

    static const uint32_t hot[] = {0, 0, 0, 0, 0, IDLE, IDLE};
    c = base_clock("four-hot-then-pause");
    c.statuses = hot;
    c.status_count = 7;
    c.expected_reads = 7;
    c.expected_clocks = 19;
    c.expected_pauses = 1;
    check_clock(c);

    c = base_clock("deferred-pause-EINTR");
    c.statuses = hot;
    c.status_count = 7;
    c.pause_error = true;
    c.error = EINTR;
    c.expected_reads = 5;
    c.expected_clocks = 15;
    c.expected_pauses = 1;
    check_clock(c);

    c = base_clock("MMIO-error-after-pacing");
    c.read_error_at = 1;
    c.error = ENODEV;
    c.expected_clocks = 6;
    c.expected_reads = 1;
    check_clock(c);

    c = base_clock("allones-after-pacing");
    c.read_error_at = 1;
    c.all_ones = true;
    c.error = EIO;
    c.expected_clocks = 6;
    c.expected_reads = 1;
    check_clock(c);
}

struct trace_model {
    struct model model;
    bool cached_busy;
    unsigned clocks, pauses;
    uint64_t io_hash, clock_hash;
};

static void trace_value(uint64_t *hash, uint64_t value)
{
    *hash = (*hash ^ value) * UINT64_C(1099511628211);
}

static int trace_ioctl(void *opaque, int fd, unsigned long op, void *argument)
{
    struct trace_model *m = opaque;
    if (op == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        op == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)argument)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    trace_value(&m->io_hash, op);
    if (op == GOWIN_NATIVE_DMA_STREAM_CAPS) {
        ++m->model.ioctl_calls;
        errno = ENOTTY;
        return -1;
    }
    if (op == GOWIN_NATIVE_DMA_SUBMIT) {
        struct gowin_native_dma_submit *p = argument;
        trace_value(&m->io_hash, p->channel);
        trace_value(&m->io_hash, p->address);
        trace_value(&m->io_hash, p->bytes);
        trace_value(&m->io_hash, p->tag);
        trace_value(&m->io_hash, p->flags);
        const int result = model_ioctl(opaque, fd, op, argument);
        if (!result && !p->channel &&
            (p->flags & GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH) && m->cached_busy)
            p->status = UINT32_C(0x40000000);
        trace_value(&m->io_hash, p->status);
        return result;
    }
    if (op == GOWIN_BAR_READ_DWORD || op == GOWIN_BAR_WRITE_DWORD) {
        struct gowin_iotcl_param *p = argument;
        trace_value(&m->io_hash, p->bar_offset);
        if (op == GOWIN_BAR_WRITE_DWORD)
            trace_value(&m->io_hash, p->bar_dword);
        const int result = model_ioctl(opaque, fd, op, argument);
        if (op == GOWIN_BAR_READ_DWORD)
            trace_value(&m->io_hash, p->bar_dword);
        return result;
    }
    return model_ioctl(opaque, fd, op, argument);
}

static int64_t trace_now(void *opaque)
{
    struct trace_model *m = opaque;
    ++m->clocks;
    const int64_t value = model_now(opaque);
    trace_value(&m->clock_hash, (uint64_t)value);
    return value;
}

static int trace_pause(void *opaque)
{
    struct trace_model *m = opaque;
    ++m->pauses;
    return model_pause(opaque);
}

static void public_traces(void)
{
    for (unsigned kind = 0; kind < 6u; ++kind) {
        struct trace_model m = {
            .model = {
                .batch = kind != 2u,
                .without_submit = kind == 3u,
                .native_max_bytes = kind == 4u ? 32u : 3072u,
                .ordered_flush = true,
                .immediate = true
            },
            .cached_busy = kind == 1u,
            .io_hash = UINT64_C(1469598103934665603),
            .clock_hash = UINT64_C(1469598103934665603)
        };
        m.model.dma[0] = UINT64_C(0x100000000);
        m.model.dma[1] = UINT64_C(0x100004000);
        const struct taau_native_dma_io io = {
            &m, model_open, model_close, model_stat,
            trace_ioctl, model_map, model_unmap, trace_now, trace_pause
        };
        struct taau_native_dma *d = NULL;
        CHECK(!taau_native_dma_open_with_io(&d, "/dev/model-independent-native",
                                            10, &io));
        unsigned char data[3072], output[3072];
        for (unsigned i = 0; i < sizeof data; ++i) {
            data[i] = (unsigned char)(i * 37u + 5u);
            m.model.card[OFFSET + i] = (unsigned char)(data[i] ^ 0xffu);
        }
        if (kind == 5u) {
            CHECK(!taau_native_dma_receive(d, output, sizeof output,
                                          accept_receive, data));
            CHECK(!memcmp(output, data, sizeof data));
        } else
            CHECK(!taau_native_dma_echo(d, data, sizeof data));
        CHECK(!taau_native_dma_close(d));
        printf("TRACE {\"kind\":%u,\"io_hash\":\"%016" PRIx64 "\","
               "\"clock_hash\":\"%016" PRIx64 "\",\"clocks\":%u,\"pauses\":%u,"
               "\"ioctls\":%u,\"bar_reads\":%u,\"h2c\":%u,\"c2h\":%u}\n",
               kind, m.io_hash, m.clock_hash, m.clocks, m.pauses,
               m.model.ioctl_calls, m.model.reads, m.model.doorbells[0],
               m.model.doorbells[1]);
    }
}

int main(int argc, char **argv)
{
    CHECK(!unsetenv("GROAD_TANG_NATIVE_DIAGNOSTICS"));
    if (argc == 2 && !strcmp(argv[1], "--trace"))
        public_traces();
    else {
        CHECK(argc == 1);
        clock_matrix();
        printf("{\"result\":\"pass\",\"checks\":%u,\"clock_cases\":21,"
               "\"hardware_executed\":false}\n", checks);
    }
    return 0;
}
