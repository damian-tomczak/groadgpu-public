/* SPDX-License-Identifier: GPL-2.0 */
#define _POSIX_C_SOURCE 200809L
#include "groad_tang_present.h"
#include "groad_tang_capture.h"
#include "taau_live.h"
#include "taau_native_live.h"
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { IW = TAAU_INPUT_WIDTH, IH = TAAU_INPUT_HEIGHT,
       OW = TAAU_OUTPUT_WIDTH, OH = TAAU_OUTPUT_HEIGHT, INPUT_STRIDE = IW + 8,
       MAX_EVENTS = 16 };
struct groad_context { bool fenced; };
struct groad_window { unsigned unused; };
struct taau_live { unsigned unused; };
struct groad_tang_capture { uint64_t pending; };
static struct groad_context context;
static struct groad_window window;
static struct taau_live client;
static struct groad_tang_capture capture;
static uint32_t render_pixels[IH][INPUT_STRIDE];
static uint32_t output_pixels[2][OH][OW];
static struct groad_window_dmabuf imported[2];
static pthread_t main_thread;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static atomic_uint checks;
static uint64_t render_id, permitted, fail_id;
static bool acquired[2], busy[2], cpu_reading[2], failure_seen;
static int front_slot;
static uint64_t slot_frame[2], entered[MAX_EVENTS], submitted[MAX_EVENTS], finished[MAX_EVENTS];
static unsigned entered_count, submitted_count, finished_count, active, max_active,
    render_count, client_destroys, cancellations, capture_inputs, capture_outputs,
    capture_aborts, blocked_acquires, poll_calls;
static int render_handle;
#define CHECK(value) do { atomic_fetch_add_explicit(&checks, 1u, memory_order_relaxed); \
    if (!(value)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #value); abort(); } } while (0)

static void main_only(void) { CHECK(pthread_equal(pthread_self(), main_thread)); }
static void signal_changed(void) { CHECK(!pthread_cond_broadcast(&changed)); }
static void wait_changed(void)
{
    struct timespec until;
    CHECK(!clock_gettime(CLOCK_REALTIME, &until));
    until.tv_sec += 5;
    CHECK(!pthread_cond_timedwait(&changed, &lock, &until));
}
static uint32_t input_word(uint64_t id, size_t index)
{ return UINT32_C(0x00254791) ^ (uint32_t)(id * UINT64_C(0x01357113)) ^ (uint32_t)index; }
static uint32_t output_word(uint64_t id, size_t index)
{ return input_word(id, index % (IW * IH)) ^ UINT32_C(0x00876543) ^ (uint32_t)index; }
static void check_input(const void *pixels, size_t stride, uint64_t id)
{
    CHECK(pixels && pixels != render_pixels && stride >= IW * 4u);
    for (unsigned y = 0; y < IH; ++y) {
        const uint32_t *row = (const uint32_t *)((const unsigned char *)pixels + (size_t)y * stride);
        for (unsigned x = 0; x < IW; ++x)
            CHECK(row[x] == input_word(id, (size_t)y * IW + x));
    }
}
static unsigned frame_slot(const struct groad_framebuffer *fb)
{
    for (unsigned slot = 0; slot < 2u; ++slot)
        if (fb->handle == imported[slot].handle) return slot;
    CHECK(false);
    return 0;
}
static void permit(uint64_t id)
{
    CHECK(!pthread_mutex_lock(&lock));
    permitted = id;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
}
static void wait_entered(unsigned count)
{
    CHECK(!pthread_mutex_lock(&lock));
    while (entered_count < count) wait_changed();
    CHECK(!pthread_mutex_unlock(&lock));
}
static void reset(void)
{
    main_thread = pthread_self();
    memset(&context, 0, sizeof context);
    memset(&capture, 0, sizeof capture);
    memset(acquired, 0, sizeof acquired);
    memset(busy, 0, sizeof busy);
    memset(cpu_reading, 0, sizeof cpu_reading);
    memset(slot_frame, 0, sizeof slot_frame);
    memset(entered, 0, sizeof entered);
    memset(submitted, 0, sizeof submitted);
    memset(finished, 0, sizeof finished);
    memset(imported, 0, sizeof imported);
    memset(render_pixels, 0xd3, sizeof render_pixels);
    memset(output_pixels, 0xe7, sizeof output_pixels);
    render_id = permitted = fail_id = 0;
    failure_seen = false;
    front_slot = -1;
    entered_count = submitted_count = finished_count = active = max_active =
        render_count = client_destroys = cancellations = capture_inputs = capture_outputs =
        capture_aborts = blocked_acquires = poll_calls = 0;
    CHECK(!setenv("GROAD_TANG_DEVICE", "/dev/async-peer", 1));
    CHECK(!setenv("GROAD_TANG_ASYNC", "1", 1));
}

int taau_native_live_create_present(struct taau_live **out, const char *path,
                                    uint32_t height, uint32_t content_y)
{
    main_only();
    CHECK(!strcmp(path, "/dev/async-peer") && height == OH && !content_y);
    *out = &client;
    return 0;
}
int taau_native_live_create(struct taau_live **out, const char *path,
                            uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh)
{ (void)out; (void)path; (void)iw; (void)ih; (void)ow; (void)oh; CHECK(false); return -1; }
int taau_live_present_buffer(struct taau_live *selected, unsigned slot,
                             struct taau_present_buffer *out)
{
    main_only(); CHECK(selected == &client && slot < 2u);
    *out = (struct taau_present_buffer){.fd = 40 + (int)slot,
        .map = output_pixels[slot], .size = sizeof output_pixels[slot],
        .width = OW, .height = OH, .stride = OW * 4u, .slot = slot};
    return 0;
}
int taau_live_process_present(struct taau_live *selected, const void *input,
                              size_t stride, unsigned slot, uint64_t id)
{
    CHECK(!pthread_equal(pthread_self(), main_thread));
    CHECK(selected == &client && slot < 2u);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(!failure_seen && acquired[slot] && !busy[slot] && !cpu_reading[slot]);
    CHECK(active++ == 0u && entered_count < MAX_EVENTS);
    if (active > max_active) max_active = active;
    if (entered_count) CHECK(id > entered[entered_count - 1u]);
    entered[entered_count++] = id;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
    check_input(input, stride, id);
    CHECK(!pthread_mutex_lock(&lock));
    while (permitted < id) wait_changed();
    const bool fail = fail_id == id;
    CHECK(!pthread_mutex_unlock(&lock));
    /* The main thread may have overwritten KU5P's sole render mapping while
     * this worker was blocked. Its full owned snapshot must stay unchanged. */
    check_input(input, stride, id);
    if (!fail)
        for (size_t index = 0; index < (size_t)OW * OH; ++index)
            ((uint32_t *)output_pixels[slot])[index] = output_word(id, index);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(active == 1u && acquired[slot] && !busy[slot]);
    --active;
    if (fail) failure_seen = true;
    else slot_frame[slot] = id;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
    if (fail) { errno = EILSEQ; return -1; }
    return 0;
}
int taau_live_process(struct taau_live *selected, const void *input, size_t ss,
                      void *output, size_t ds, uint64_t id)
{ (void)selected; (void)input; (void)ss; (void)output; (void)ds; (void)id; CHECK(false); return -1; }
void taau_live_destroy(struct taau_live *selected)
{
    main_only(); CHECK(selected == &client);
    CHECK(!pthread_mutex_lock(&lock)); CHECK(!active); ++client_destroys;
    CHECK(!pthread_mutex_unlock(&lock));
}
int groad_window_get_surface_layout(const struct groad_window *selected,
                                     struct groad_window_surface_layout *out)
{ main_only(); CHECK(selected == &window); *out = (struct groad_window_surface_layout){OW, OH, OW, OH, 0}; return 0; }
int groad_window_get_framebuffer_info(const struct groad_window *selected,
                                      struct groad_framebuffer *out)
{ main_only(); CHECK(selected == &window); *out = (struct groad_framebuffer){output_pixels[0], OW * 4u, OW, OH, NULL}; return 0; }
int groad_window_import_dmabufs(struct groad_window *selected,
                                const struct groad_window_dmabuf *buffers, unsigned count)
{
    main_only(); CHECK(selected == &window && count == 2u);
    memcpy(imported, buffers, sizeof imported);
    CHECK(imported[0].handle != imported[1].handle);
    for (unsigned slot = 0; slot < 2u; ++slot)
        CHECK(imported[slot].map == output_pixels[slot] && imported[slot].fd == 40 + (int)slot);
    return 0;
}
int groad_window_begin_dma_frame(struct groad_window *selected, struct groad_framebuffer *out)
{
    main_only(); CHECK(selected == &window);
    CHECK(!pthread_mutex_lock(&lock));
    for (;;) {
        for (unsigned slot = 0; slot < 2u; ++slot) {
            if (!acquired[slot] && !busy[slot]) {
                acquired[slot] = true;
                *out = (struct groad_framebuffer){output_pixels[slot], OW * 4u, OW, OH,
                                                 imported[slot].handle};
                CHECK(!pthread_mutex_unlock(&lock));
                return 0;
            }
        }
        ++blocked_acquires;
        wait_changed();
    }
}
int groad_window_begin_frame(struct groad_window *selected, struct groad_framebuffer *out)
{ (void)selected; (void)out; CHECK(false); return -1; }
int groad_window_poll_events(struct groad_window *selected)
{ main_only(); CHECK(selected == &window); ++poll_calls; return 0; }
int groad_window_frame_cpu_access(struct groad_window *selected,
                                  const struct groad_framebuffer *fb, bool begin)
{
    main_only(); CHECK(selected == &window);
    const unsigned slot = frame_slot(fb);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(acquired[slot] && !busy[slot] && cpu_reading[slot] != begin);
    cpu_reading[slot] = begin;
    CHECK(!pthread_mutex_unlock(&lock));
    return 0;
}
int groad_context_frame_ready(struct groad_context *selected, const struct groad_framebuffer *fb)
{
    main_only(); CHECK(selected == &context);
    const unsigned slot = frame_slot(fb);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(acquired[slot] && !busy[slot] && cpu_reading[slot] && slot_frame[slot]);
    const uint64_t id = slot_frame[slot];
    CHECK(!pthread_mutex_unlock(&lock));
    for (size_t index = 0; index < (size_t)OW * OH; ++index)
        CHECK(((const uint32_t *)output_pixels[slot])[index] == output_word(id, index));
    return 0;
}
int groad_window_submit_frame(struct groad_window *selected, const struct groad_framebuffer *fb)
{
    main_only(); CHECK(selected == &window);
    const unsigned slot = frame_slot(fb);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(acquired[slot] && !busy[slot] && !cpu_reading[slot] && slot_frame[slot]);
    CHECK(submitted_count < MAX_EVENTS);
    if (submitted_count) CHECK(slot_frame[slot] > submitted[submitted_count - 1u]);
    submitted[submitted_count++] = slot_frame[slot];
    /* The compositor retains its current front buffer until a later commit
     * replaces it. Completing DMA alone never releases that slot. */
    if (front_slot >= 0) {
        CHECK((unsigned)front_slot != slot && busy[front_slot] && !acquired[front_slot]);
        busy[front_slot] = false;
    }
    acquired[slot] = false;
    busy[slot] = true;
    front_slot = (int)slot;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
    return 0;
}
void groad_window_cancel_frame(struct groad_window *selected, const struct groad_framebuffer *fb)
{
    main_only(); CHECK(selected == &window);
    const unsigned slot = frame_slot(fb);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(acquired[slot] && !busy[slot] && !active);
    acquired[slot] = cpu_reading[slot] = false;
    ++cancellations;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
}
void groad_context_finish_presented_frame(struct groad_context *selected, unsigned id)
{
    main_only(); CHECK(selected == &context);
    CHECK(!pthread_mutex_lock(&lock));
    CHECK(finished_count < submitted_count && id == finished_count + 1u);
    finished[finished_count++] = id;
    CHECK(!pthread_mutex_unlock(&lock));
}
void groad_context_begin_frame(struct groad_context *selected)
{ main_only(); CHECK(selected == &context); context.fenced = false; }
int groad_context_begin_offscreen_frame(struct groad_context *selected, struct groad_framebuffer *out)
{ main_only(); CHECK(selected == &context); *out = (struct groad_framebuffer){render_pixels, INPUT_STRIDE * 4u, IW, IH, &render_handle}; return 0; }
int groad_context_render_captured_scene(struct groad_context *selected, const struct groad_framebuffer *fb)
{
    main_only(); CHECK(selected == &context && fb->pixels == render_pixels);
    CHECK(!pthread_mutex_lock(&lock));
    ++render_count;
    signal_changed();
    CHECK(!pthread_mutex_unlock(&lock));
    for (unsigned y = 0; y < IH; ++y) {
        for (unsigned x = 0; x < IW; ++x) render_pixels[y][x] = input_word(render_id, (size_t)y * IW + x);
        for (unsigned x = IW; x < INPUT_STRIDE; ++x) render_pixels[y][x] = UINT32_C(0xd3d3d3d3);
    }
    context.fenced = true;
    return 0;
}
int groad_tang_capture_create(struct groad_tang_capture **out)
{ main_only(); *out = &capture; return 0; }
int groad_tang_capture_input(struct groad_tang_capture *selected,
                             const struct groad_framebuffer *fb, uint64_t id)
{ main_only(); CHECK(selected == &capture && !capture.pending); check_input(fb->pixels, fb->stride, id); capture.pending = id; ++capture_inputs; return 0; }
int groad_tang_capture_output(struct groad_tang_capture *selected,
                              const struct groad_framebuffer *fb)
{ main_only(); CHECK(selected == &capture && capture.pending == slot_frame[frame_slot(fb)]); capture.pending = 0; ++capture_outputs; return 0; }
void groad_tang_capture_abort(struct groad_tang_capture *selected, int error)
{ main_only(); CHECK(selected == &capture && error); capture.pending = 0; ++capture_aborts; }
void groad_tang_capture_destroy(struct groad_tang_capture *selected)
{ main_only(); CHECK(selected == &capture); }

static struct groad_tang_present *create_presenter(void)
{
    struct groad_tang_present *present = NULL;
    CHECK(!groad_tang_present_create(&present, &context, &window, IW, IH));
    CHECK(present && groad_tang_present_async_enabled(present));
    return present;
}
static void enqueue(struct groad_tang_present *present, uint64_t id)
{
    struct groad_framebuffer fb;
    render_id = id;
    CHECK(!groad_tang_present_begin(present, &fb));
    CHECK(!groad_tang_present_end(present, &fb, id));
}
struct release_plan { unsigned last_render; uint64_t first_id; };
static void *release_for_renders(void *argument)
{
    const struct release_plan *plan = argument;
    for (unsigned rendered = 2; rendered <= plan->last_render; ++rendered) {
        CHECK(!pthread_mutex_lock(&lock));
        while (render_count < rendered) wait_changed();
        permitted = plan->first_id + rendered - 2u;
        signal_changed();
        CHECK(!pthread_mutex_unlock(&lock));
    }
    return NULL;
}
static void overlap_and_ownership(void)
{
    reset();
    CHECK(!unsetenv("GROAD_TANG_ASYNC")); /* The v6 normal target defaults on. */
    struct groad_tang_present *present = create_presenter();
    enqueue(present, 1);
    wait_entered(1);
    pthread_t controller;
    const struct release_plan plan = {3, 1};
    CHECK(!pthread_create(&controller, NULL, release_for_renders, (void *)&plan));
    enqueue(present, 2);
    wait_entered(2);
    CHECK(render_count == 2u && entered_count == 2u && submitted_count == 1u);
    CHECK(groad_tang_present_pending(present) == 1u && groad_tang_present_completed(present) == 1u);
    memset(render_pixels, 0xee, sizeof render_pixels);
    CHECK(!groad_tang_present_progress(present, false));
    CHECK(submitted_count == 1u);
    enqueue(present, 3);
    wait_entered(3);
    CHECK(!pthread_join(controller, NULL));
    CHECK(render_count == 3u && groad_tang_present_completed(present) == 2u);
    CHECK(groad_tang_present_pending(present) == 1u);
    CHECK(entered_count == 3u && entered[0] == 1u && entered[1] == 2u && entered[2] == 3u);
    memset(render_pixels, 0x33, sizeof render_pixels);
    permit(3);
    CHECK(!groad_tang_present_drain(present));
    CHECK(groad_tang_present_completed(present) == 3u && !groad_tang_present_pending(present));
    CHECK(submitted_count == 3u && finished_count == 3u && max_active == 1u);
    CHECK(!blocked_acquires);
    CHECK(capture_inputs == 3u && capture_outputs == 3u && !capture_aborts && !cancellations);
    for (unsigned i = 0; i < 3u; ++i) CHECK(submitted[i] == i + 1u && finished[i] == i + 1u);
    groad_tang_present_destroy(present);
    CHECK(client_destroys == 1u && !active);
}
static void crc_failure_and_join(void)
{
    reset(); fail_id = 1;
    struct groad_tang_present *present = create_presenter();
    enqueue(present, 1); wait_entered(1);
    pthread_t controller;
    const struct release_plan plan = {2, 1};
    CHECK(!pthread_create(&controller, NULL, release_for_renders, (void *)&plan));
    struct groad_framebuffer fb;
    render_id = 2;
    CHECK(!groad_tang_present_begin(present, &fb));
    CHECK(groad_tang_present_end(present, &fb, 2) == -1 && errno == EILSEQ);
    CHECK(!pthread_join(controller, NULL));
    CHECK(!submitted_count && !finished_count && entered_count == 1u);
    CHECK(!groad_tang_present_completed(present));
    CHECK(groad_tang_present_begin(present, &fb) == -1 && errno == EILSEQ);
    groad_tang_present_destroy(present);
    CHECK(client_destroys == 1u && cancellations == 1u && !active);
    CHECK(capture_inputs == 1u && !capture_outputs && capture_aborts == 1u);
    CHECK(!acquired[0] && !acquired[1] && !busy[0] && !busy[1]);
}
static void *release_all(void *unused)
{ (void)unused; permit(UINT64_MAX); return NULL; }
static void invalid_ids(void)
{
    const uint64_t ids[] = {0, 1, 1};
    for (unsigned test = 0; test < sizeof ids / sizeof ids[0]; ++test) {
        reset();
        struct groad_tang_present *present = create_presenter();
        if (test) { enqueue(present, test == 1u ? 1u : 2u); wait_entered(1); }
        struct groad_framebuffer fb;
        CHECK(!groad_tang_present_begin(present, &fb));
        render_id = ids[test];
        const unsigned before = render_count;
        pthread_t controller;
        if (test) CHECK(!pthread_create(&controller, NULL, release_all, NULL));
        CHECK(groad_tang_present_end(present, &fb, ids[test]) == -1);
        CHECK(errno == EINVAL);
        CHECK(render_count == before);
        if (test) CHECK(!pthread_join(controller, NULL));
        permit(UINT64_MAX);
        groad_tang_present_destroy(present);
        CHECK(client_destroys == 1u && !active);
    }
}
static void wide_frame_ids(void)
{
    reset();
    struct groad_tang_present *present = create_presenter();
    const uint64_t first = (uint64_t)UINT_MAX + 1u;
    permit(UINT64_MAX);
    enqueue(present, first);
    enqueue(present, first + 1u);
    CHECK(!groad_tang_present_drain(present));
    CHECK(submitted_count == 2u && submitted[0] == first && submitted[1] == first + 1u);
    CHECK(finished_count == 2u && finished[0] == 1u && finished[1] == 2u);
    groad_tang_present_destroy(present);
    CHECK(client_destroys == 1u && !active);
}
static void destroy_while_pending(void)
{
    reset();
    struct groad_tang_present *present = create_presenter();
    enqueue(present, 1); wait_entered(1);
    pthread_t controller;
    CHECK(!pthread_create(&controller, NULL, release_all, NULL));
    groad_tang_present_destroy(present);
    CHECK(!pthread_join(controller, NULL));
    CHECK(client_destroys == 1u && !active && !acquired[0] && !acquired[1]);
}
static void explicit_sync_control(void)
{
    reset();
    CHECK(!setenv("GROAD_TANG_ASYNC", "0", 1));
    struct groad_tang_present *present = NULL;
    CHECK(!groad_tang_present_create(&present, &context, &window, IW, IH));
    CHECK(present && !groad_tang_present_async_enabled(present));
    CHECK(!groad_tang_present_pending(present) && !groad_tang_present_completed(present));
    CHECK(!groad_tang_present_drain(present));
    groad_tang_present_destroy(present);
    CHECK(client_destroys == 1u && !entered_count && !submitted_count);
}
int main(void)
{
    overlap_and_ownership();
    crc_failure_and_join();
    invalid_ids();
    wide_frame_ids();
    destroy_while_pending();
    explicit_sync_control();
    printf("{\"result\":\"pass\",\"checks\":%u,\"hardware_executed\":false,"
           "\"scope\":\"actual asynchronous presenter, blocking Tang and compositor ownership peers\"}\n",
           atomic_load_explicit(&checks, memory_order_relaxed));
    return 0;
}
