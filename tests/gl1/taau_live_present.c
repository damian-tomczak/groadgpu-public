/* SPDX-License-Identifier: GPL-2.0 */
#define _POSIX_C_SOURCE 200809L
#include "groad_gl1_compat.h"
#include "groad_tang_present.h"
#include "taau_live.h"
#include "taau_native_live.h"
#include <GL/gl.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef GROAD_TEST_PROFILE_CLOCK_FAILURE
int clock_gettime(clockid_t clock_id, struct timespec *stamp)
{
    (void)clock_id; (void)stamp;
    errno = ENOSYS;
    return -1;
}
#endif

/* These peers deliberately model sequencing/ownership only. They execute no
 * renderer, DMA or FPGA arithmetic. The actual GL1 adapter and presentation
 * implementation are compiled and linked unchanged against the peers.
 */
enum { IW = TAAU_INPUT_WIDTH, IH = TAAU_INPUT_HEIGHT,
       OW = TAAU_OUTPUT_WIDTH, OH = TAAU_OUTPUT_HEIGHT };
enum failure { GOOD, BEGIN_BAD, BEGIN_SCENE_BAD, END_SCENE_BAD,
               RENDER_BAD, ACQUIRE_BAD, OUTPUT_SHAPE_BAD, TANG_BAD,
               READY_BAD, SUBMIT_BAD, LAYOUT_BAD, EXPORT_BAD, IMPORT_BAD,
               BEGIN_CPU_BAD, END_CPU_BAD, HANDLE_BAD };
struct groad_context { unsigned draws; bool capturing, fenced; };
struct groad_window { unsigned unused; };
struct taau_live { unsigned unused; };
static struct groad_context context;
static struct groad_window window;
static struct taau_live client;
static uint32_t render_pixels[IW * IH];
static uint32_t output_storage[2][OW * (OH + 35)];
static uint32_t *output_pixels = output_storage[0];
static int render_handle, output_handle;
static unsigned checks, client_creates, client_destroys, begins, renders,
    acquires, processes, readies, submits, cancels, finished, build_ends,
    framebuffer_queries;
#ifdef GROAD_TANG_DMABUF
static struct groad_window_dmabuf imported[2];
static unsigned output_slot, direct_processes, cpu_reads, imports;
static bool cpu_reading;
#endif
static enum failure failure;
static bool output_owned, wrong_surface;
static char events[256];
static size_t event_count;
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); abort(); } } while (0)
static void event(char value) { CHECK(event_count + 1 < sizeof events); events[event_count++] = value; events[event_count] = 0; }
static struct groad_framebuffer render_fb(void)
{ return (struct groad_framebuffer){render_pixels, IW * 4u, IW, IH, &render_handle}; }
static struct groad_framebuffer output_fb(void)
{
#ifdef GROAD_TANG_DMABUF
    return (struct groad_framebuffer){output_pixels, OW * 4u, OW, OH,
                                     imported[output_slot].handle};
#else
    return (struct groad_framebuffer){output_pixels, OW * 4u, OW, OH, &output_handle};
#endif
}
static uint32_t actual_pixel(size_t index)
{ return render_pixels[index % (IW * IH)] ^ UINT32_C(0x00876543) ^ (uint32_t)index; }

int taau_native_live_create(struct taau_live **out, const char *path,
                     uint32_t iw, uint32_t ih, uint32_t ow, uint32_t oh)
{
    CHECK(!strcmp(path, "/dev/taau-test"));
    CHECK(iw == IW && ih == IH && ow == OW && oh == OH);
    ++client_creates; *out = &client; event('C'); return 0;
}
void taau_live_destroy(struct taau_live *c)
{ if (c) { CHECK(c == &client); ++client_destroys; event('D'); } }
int taau_live_process(struct taau_live *c, const void *src, size_t ss,
                      void *dst, size_t ds, uint64_t id)
{
    CHECK(c == &client && src == render_pixels && dst == output_pixels);
    CHECK(ss == IW * 4u && ds == OW * 4u && id == finished + 1u);
    CHECK(context.fenced && !context.capturing && context.draws == 2);
    CHECK(render_pixels[0] == UINT32_C(0x00123456));
    CHECK(render_pixels[IW * IH - 1] == UINT32_C(0x00fef001)); /* HUD */
    CHECK(output_owned); ++processes; event('T');
    if (failure == TANG_BAD) { errno = ETIMEDOUT; return -1; }
    for (size_t i = 0; i < OW * OH; ++i) output_pixels[i] = actual_pixel(i);
    return 0;
}
#ifdef GROAD_TANG_DMABUF
int taau_native_live_create_present(struct taau_live **out, const char *path,
                                    uint32_t surface_height, uint32_t content_y)
{
    CHECK(surface_height == OH + 35u && content_y == 35u);
    return taau_native_live_create(out, path, IW, IH, OW, OH);
}
int taau_live_present_buffer(struct taau_live *c, unsigned slot,
                             struct taau_present_buffer *out)
{
    CHECK(c == &client && slot < 2u);
    if (failure == EXPORT_BAD && slot == 1u) { errno = EIO; return -1; }
    *out = (struct taau_present_buffer){ .fd = 40 + (int)slot,
        .map = output_storage[slot], .size = sizeof output_storage[slot],
        .width = OW, .height = OH + 35u, .stride = OW * 4u,
        .content_y = 35u, .slot = slot };
    return 0;
}
int groad_window_get_surface_layout(const struct groad_window *w,
                                     struct groad_window_surface_layout *out)
{
    CHECK(w == &window);
    *out = (struct groad_window_surface_layout){OW, OH + 35u, OW, OH, 35u};
    if (failure == LAYOUT_BAD) --out->surface_width;
    return 0;
}
int groad_window_import_dmabufs(struct groad_window *w,
                                const struct groad_window_dmabuf *buffers,
                                unsigned count)
{
    CHECK(w == &window && count == 2u);
    ++imports;
    if (failure == IMPORT_BAD) { errno = ENOTSUP; return -1; }
    memcpy(imported, buffers, sizeof imported);
    for (unsigned i = 0; i < 2u; ++i) {
        CHECK(imported[i].fd == 40 + (int)i && imported[i].map == output_storage[i]);
        CHECK(imported[i].width == OW && imported[i].height == OH + 35u);
        CHECK(imported[i].stride == OW * 4u && imported[i].modifier == 0);
        CHECK(imported[i].handle);
    }
    CHECK(imported[0].handle != imported[1].handle);
    return 0;
}
int taau_live_process_present(struct taau_live *c, const void *src,
                              size_t stride, unsigned slot, uint64_t frame_id)
{
    CHECK(!cpu_reading && slot == output_slot);
    ++direct_processes;
    return taau_live_process(c, src, stride, output_pixels, OW * 4u, frame_id);
}
int groad_window_frame_cpu_access(struct groad_window *w,
                                  const struct groad_framebuffer *fb, bool begin)
{
    CHECK(w == &window && output_owned && fb->handle == imported[output_slot].handle);
    CHECK(cpu_reading != begin);
    if (begin && failure == BEGIN_CPU_BAD) { errno = EIO; return -1; }
    if (!begin && failure == END_CPU_BAD) { errno = EIO; return -1; }
    cpu_reading = begin;
    if (begin) ++cpu_reads;
    return 0;
}
#endif
int groad_window_get_framebuffer_info(const struct groad_window *w,
                                      struct groad_framebuffer *fb)
{
    CHECK(w == &window); ++framebuffer_queries; *fb = output_fb();
    if (wrong_surface) --fb->width;
    return 0;
}
void groad_context_begin_frame(struct groad_context *ctx)
{ CHECK(ctx == &context); ++begins; context.fenced = false; event('B'); }
int groad_context_begin_offscreen_frame(struct groad_context *ctx,
                                        struct groad_framebuffer *fb)
{
    CHECK(ctx == &context); event('O');
    if (failure == BEGIN_BAD) { errno = ENODEV; return -1; }
    *fb = render_fb(); return 0;
}
void groad_context_begin_build(struct groad_context *ctx)
{ CHECK(ctx == &context); event('b'); }
void groad_context_end_build(struct groad_context *ctx)
{ CHECK(ctx == &context); ++build_ends; event('e'); }
int groad_context_begin_scene(struct groad_context *ctx)
{
    CHECK(ctx == &context && !ctx->capturing); event('S');
    if (failure == BEGIN_SCENE_BAD) { errno = EBUSY; return -1; }
    ctx->capturing = true; ctx->draws = 0; return 0;
}
int groad_context_end_scene(struct groad_context *ctx)
{
    CHECK(ctx == &context && ctx->capturing); ctx->capturing = false; event('E');
    if (failure == END_SCENE_BAD) { errno = EIO; return -1; }
    return 0;
}
void groadViewport(struct groad_context *ctx, int x, int y, int w, int h)
{ CHECK(ctx == &context && x == 0 && y == 0 && w == IW && h == IH); }
/* These empty, unlit draws must never touch the lighting path. */
int groad_context_light_vertex(struct groad_context *ctx,
                               const uint32_t words[GROAD_LIGHT_PACKET_WORDS], uint32_t *argb)
{ (void)ctx; (void)words; (void)argb; abort(); }
void groadGetFloatv(const struct groad_context *ctx, enum groad_matrix_name name,
                    float values[16])
{ (void)ctx; (void)name; (void)values; abort(); }
void groadColor4ub(struct groad_context *ctx, uint8_t r, uint8_t g, uint8_t b, uint8_t a)
{ (void)ctx; (void)r; (void)g; (void)b; (void)a; abort(); }
void groadTexCoord2f(struct groad_context *ctx, float s, float t)
{ (void)ctx; (void)s; (void)t; abort(); }
void groadBegin(struct groad_context *ctx, enum groad_primitive primitive)
{ CHECK(ctx == &context && ctx->capturing && primitive == GROAD_TRIANGLES); }
void groadEnd(struct groad_context *ctx)
{ CHECK(ctx == &context && ctx->capturing); ++ctx->draws; event('d'); }
int groad_context_render_captured_scene(struct groad_context *ctx,
                                        const struct groad_framebuffer *fb)
{
    CHECK(ctx == &context && !ctx->capturing && ctx->draws == 2);
    CHECK(fb->handle == &render_handle && fb->pixels == render_pixels);
    ++renders; event('R');
    if (failure == RENDER_BAD) { errno = EIO; return -1; }
    for (size_t i = 0; i < IW * IH; ++i) render_pixels[i] = UINT32_C(0x00123456) + (uint32_t)i;
    render_pixels[IW * IH - 1] = UINT32_C(0x00fef001); /* final HUD draw */
    ctx->fenced = true; event('F'); return 0;
}
int groad_window_begin_frame(struct groad_window *w, struct groad_framebuffer *fb)
{
    CHECK(w == &window && context.fenced && !output_owned); ++acquires; event('A');
    if (failure == ACQUIRE_BAD) { errno = ENOBUFS; return -1; }
    *fb = output_fb(); output_owned = true;
    if (failure == OUTPUT_SHAPE_BAD) --fb->width;
    return 0;
}
#ifdef GROAD_TANG_DMABUF
int groad_window_begin_dma_frame(struct groad_window *w, struct groad_framebuffer *fb)
{
    /* A compositor may release the same host slot twice while the FPGA DDR
     * bank toggles. The presenter must use the acquired handle every time. */
    static const unsigned slots[] = {1, 1, 0, 1};
    output_slot = slots[acquires % 4u];
    output_pixels = output_storage[output_slot] + OW * 35u;
    const int result = groad_window_begin_frame(w, fb);
    if (!result && failure == HANDLE_BAD) fb->handle = &output_handle;
    return result;
}
#endif
int groad_context_frame_ready(struct groad_context *ctx,
                              const struct groad_framebuffer *fb)
{
    CHECK(ctx == &context && fb->handle == output_fb().handle && output_owned);
#ifdef GROAD_TANG_DMABUF
    CHECK(cpu_reading);
#endif
    for (size_t i = 0; i < OW * OH; ++i) CHECK(output_pixels[i] == actual_pixel(i));
    ++readies; event('V');
    if (failure == READY_BAD) { errno = EIO; return -1; }
    return 0;
}
int groad_window_submit_frame(struct groad_window *w,
                              const struct groad_framebuffer *fb)
{
    CHECK(w == &window && fb->handle == output_fb().handle && output_owned);
#ifdef GROAD_TANG_DMABUF
    CHECK(!cpu_reading);
#endif
    ++submits; event('P');
    if (failure == SUBMIT_BAD) { errno = EPIPE; return -1; }
    output_owned = false; return 0;
}
void groad_window_cancel_frame(struct groad_window *w,
                               const struct groad_framebuffer *fb)
{
    CHECK(w == &window && output_owned);
#ifdef GROAD_TANG_DMABUF
    CHECK(fb->handle == output_fb().handle || failure == HANDLE_BAD);
    cpu_reading = false;
#else
    CHECK(fb->handle == output_fb().handle);
#endif
    ++cancels; output_owned = false; event('X');
}
void groad_context_finish_frame(struct groad_context *ctx, unsigned index)
{ CHECK(ctx == &context && index == finished + 1u); ++finished; event('Z'); }
void groad_context_finish_presented_frame(struct groad_context *ctx, unsigned index)
{ (void)ctx; (void)index; CHECK(false); }
uint64_t groad_context_submission_limit(const struct groad_context *ctx)
{ CHECK(ctx == &context); return 0; }
bool groad_context_should_stop(const struct groad_context *ctx)
{ CHECK(ctx == &context); return false; }
void groad_window_set_should_close(struct groad_window *w, bool close)
{ (void)w; (void)close; CHECK(false); }
int groad_context_save_captured_trace(struct groad_context *ctx, const char *path)
{ (void)ctx; (void)path; CHECK(false); return -1; }
int groad_context_captured_draw_count(const struct groad_context *ctx, uint32_t *draws)
{ CHECK(ctx == &context); *draws = ctx->draws; return 0; }
/* Tang always renders on the FPGA. Taking either native-window or CPU
 * presentation here would bypass the tested presenter. */
bool groad_context_uses_fpga(const struct groad_context *ctx)
{ CHECK(ctx == &context); return true; }
int groad_context_begin_window_frame(struct groad_context *ctx, struct groad_window *w,
                                     struct groad_framebuffer *fb)
{ (void)ctx; (void)w; (void)fb; abort(); }
int groad_context_present_captured_scene(struct groad_context *ctx, struct groad_window *w,
                                         const struct groad_framebuffer *fb)
{ (void)ctx; (void)w; (void)fb; abort(); }
void groad_context_begin_software_draw(struct groad_context *ctx)
{ (void)ctx; abort(); }
void groad_bind_framebuffer(struct groad_context *ctx, const struct groad_framebuffer *fb)
{ (void)ctx; (void)fb; abort(); }
int groad_context_render_captured_reference(struct groad_context *ctx,
                                            const struct groad_framebuffer *fb)
{ (void)ctx; (void)fb; abort(); }
void groad_context_submit_frame(struct groad_context *ctx, struct groad_window *w)
{ (void)ctx; (void)w; abort(); }
void groad_context_end_software_draw(struct groad_context *ctx)
{ (void)ctx; CHECK(false); }

static void reset(enum failure f)
{
    memset(&context, 0, sizeof context); failure = f; output_owned = false;
    wrong_surface = false;
    client_creates = client_destroys = begins = renders = acquires = processes =
        readies = submits = cancels = finished = build_ends = framebuffer_queries = 0;
    event_count = 0; events[0] = 0;
    memset(render_pixels, 0xd3, sizeof render_pixels);
    memset(output_storage, 0xe7, sizeof output_storage);
    output_pixels = output_storage[0];
#ifdef GROAD_TANG_DMABUF
    memset(imported, 0, sizeof imported);
    output_slot = direct_processes = cpu_reads = imports = 0;
    cpu_reading = false;
#endif
    CHECK(!setenv("GROAD_TANG_DEVICE", "/dev/taau-test", 1));
    CHECK(!unsetenv("GROAD_TANG_OUTPUT_WIDTH"));
    CHECK(!unsetenv("GROAD_TANG_OUTPUT_HEIGHT"));
    CHECK(!unsetenv("GROAD_TAAU_CAPTURE_DIR"));
    CHECK(!unsetenv("GROAD_TANG_CAPTURE_DIR"));
    CHECK(!unsetenv("GROAD_TANG_CAPTURE_FRAMES"));
    CHECK(!unsetenv("GROAD_TANG_CAPTURE_SKIP"));
    CHECK(!groad_gl1_attach_tang(&context, &window, &groad_tang_present_ops));
}
static void fixed_geometry(void)
{
    int width = 0, height = 0;
    struct groad_tang_present *present = NULL;
    const unsigned unsupported[][2] = {
        {0, IH}, {IW, 0}, {IW - 1, IH}, {IW, IH - 1}, {1280, 720}
    };
    reset(GOOD);
    CHECK(!groad_tang_output_size(&width, &height));
    CHECK(width == 1280 && height == 720);
    /* Removed environment knobs cannot select a different output geometry. */
    CHECK(!setenv("GROAD_TANG_OUTPUT_WIDTH", "1600", 1));
    CHECK(!setenv("GROAD_TANG_OUTPUT_HEIGHT", "900", 1));
    CHECK(!groad_tang_output_size(&width, &height));
    CHECK(width == 1280 && height == 720);
    CHECK(!setenv("GROAD_TANG_OUTPUT_WIDTH", "invalid", 1));
    CHECK(!groad_tang_output_size(&width, &height));
    CHECK(width == 1280 && height == 720);
    CHECK(groad_tang_output_size(NULL, &height) == -1 && errno == EINVAL);
    CHECK(groad_tang_output_size(&width, NULL) == -1 && errno == EINVAL);
    for (size_t i = 0; i < sizeof unsupported / sizeof unsupported[0]; ++i) {
        present = (struct groad_tang_present *)(void *)&client;
        CHECK(groad_tang_present_create(&present, &context, &window,
              unsupported[i][0], unsupported[i][1]) == -1 && errno == EINVAL);
        CHECK(!present && !client_creates && !framebuffer_queries);
    }
    wrong_surface = true;
    CHECK(groad_tang_present_create(&present, &context, &window, IW, IH) == -1 && errno == EINVAL);
    CHECK(!present && !client_creates && framebuffer_queries == 1);
    groad_gl1_detach();
}
static void draws(void)
{
    glBegin(GL_TRIANGLES); glEnd(); /* opaque scene */
    CHECK(!groad_gl1_taau_pre_hud());
    glBegin(GL_TRIANGLES); glEnd(); /* actual full-frame HUD draw */
}
static void happy(void)
{
    reset(GOOD);
    for (unsigned i = 0; i < 2; ++i) {
        CHECK(!groad_gl1_begin_frame(IW, IH)); draws();
        CHECK(!groad_gl1_end_frame()); CHECK(!groad_gl1_frame_active());
    }
    CHECK(client_creates == 1 && begins == 2 && renders == 2 && acquires == 2 &&
          processes == 2 && readies == 2 && submits == 2 && !cancels && finished == 2);
    CHECK(!strcmp(events, "CBObSddEeRFATVPZBObSddEeRFATVPZ"));
#ifdef GROAD_TANG_DMABUF
    CHECK(imports == 1u && direct_processes == 2u && cpu_reads == 2u);
#endif
    groad_gl1_detach(); CHECK(client_destroys == 1 && !cancels);
}
static void fails(enum failure f)
{
    reset(f);
    if (f == BEGIN_BAD || f == BEGIN_SCENE_BAD) {
        CHECK(groad_gl1_begin_frame(IW, IH) == -1);
        CHECK(!groad_gl1_frame_active() && !acquires && !renders && !processes);
    } else {
        CHECK(!groad_gl1_begin_frame(IW, IH)); draws();
        CHECK(groad_gl1_end_frame() == -1 && !groad_gl1_frame_active());
        CHECK(!finished);
        const bool acquired = f >= OUTPUT_SHAPE_BAD;
        CHECK(cancels == (unsigned)acquired && !output_owned);
        if (f == RENDER_BAD || f == END_SCENE_BAD) CHECK(!acquires && !processes);
        if (f == TANG_BAD) CHECK(!readies && !submits);
        if (f == READY_BAD) CHECK(!submits);
    }
    groad_gl1_detach(); CHECK(client_destroys == 1 && !output_owned);
}
static void detach_active(void)
{
    reset(GOOD); CHECK(!groad_gl1_begin_frame(IW, IH));
    glBegin(GL_TRIANGLES); glEnd();
    groad_gl1_detach();
    CHECK(!context.capturing && !renders && !acquires && !processes && !cancels);
    CHECK(build_ends == 1 && client_destroys == 1);
}
static void capture_cases(const char *parent)
{
    char directory[4096];
    CHECK(snprintf(directory, sizeof directory, "%s/capture", parent) > 0);
    reset(GOOD);
    CHECK(!setenv("GROAD_TANG_CAPTURE_DIR", directory, 1));
    CHECK(!setenv("GROAD_TANG_CAPTURE_SKIP", "1", 1));
    for (unsigned frame = 0; frame < 3; ++frame) {
        CHECK(!groad_gl1_begin_frame(IW, IH)); draws(); CHECK(!groad_gl1_end_frame());
    }
    groad_gl1_detach(); CHECK(finished == 3 && client_destroys == 1);
    /* Existing capture, even when otherwise empty, is never overwritten. */
    reset(GOOD); CHECK(!setenv("GROAD_TANG_CAPTURE_DIR", directory, 1));
    CHECK(groad_gl1_begin_frame(IW, IH) == -1 && errno == EEXIST);
    CHECK(!client_creates && !renders && !processes && !cancels);
    groad_gl1_detach();
    CHECK(snprintf(directory, sizeof directory, "%s/failure", parent) > 0);
    reset(TANG_BAD); CHECK(!setenv("GROAD_TANG_CAPTURE_DIR", directory, 1));
    CHECK(!groad_gl1_begin_frame(IW, IH)); draws();
    CHECK(groad_gl1_end_frame() == -1 && errno == ETIMEDOUT);
    CHECK(cancels == 1 && !readies && !submits);
    groad_gl1_detach();
    CHECK(!unsetenv("GROAD_TANG_CAPTURE_DIR"));
}
int main(int argc, char **argv)
{
    fixed_geometry(); happy(); detach_active();
    for (enum failure f = BEGIN_BAD; f <= SUBMIT_BAD; f = (enum failure)(f + 1)) fails(f);
#ifdef GROAD_TANG_DMABUF
    for (enum failure f = LAYOUT_BAD; f <= IMPORT_BAD; f = (enum failure)(f + 1)) {
        reset(f);
        CHECK(groad_gl1_begin_frame(IW, IH) == -1);
        CHECK(!renders && !processes && !submits && !cancels);
        CHECK(client_creates == (unsigned)(f != LAYOUT_BAD));
        CHECK(client_destroys == client_creates);
        groad_gl1_detach();
    }
    for (enum failure f = BEGIN_CPU_BAD; f <= HANDLE_BAD; f = (enum failure)(f + 1)) {
        reset(f); CHECK(!groad_gl1_begin_frame(IW, IH)); draws();
        CHECK(groad_gl1_end_frame() == -1 && !submits && cancels == 1u);
        CHECK(!cpu_reading && !output_owned);
        groad_gl1_detach();
    }
#endif
    if (argc > 1) { CHECK(argc == 2); capture_cases(argv[1]); }
    printf("PASS live Tang GL1 presentation: %u checks; actual adapter full scene+HUD, fenced KU5P color before Tang, complete actual-result publication, cancellation and detach ownership. No hardware executed.\n", checks);
    return 0;
}
