#include "mygpu.h"

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WIDTH 16
#define HEIGHT 16
#define PIXELS (WIDTH * HEIGHT)
#define SENTINEL INT32_C(0x5a6b7c8d)
#define Q24_ONE INT32_C(16777216)

static unsigned checks;
#define CHECK(condition) do { \
    ++checks; \
    if (!(condition)) { \
        fprintf(stderr, "depth export failure line %d: %s (errno=%d)\n", \
                __LINE__, #condition, errno); \
        exit(1); \
    } \
} while (0)

static void rect(struct mygpu_pipeline *p, float bottom, float top,
                 float z_left, float z_right)
{
    mygpu_begin(p, MYGPU_QUADS);
    mygpu_vertex3f(p, -1.0f, bottom, z_left);
    mygpu_vertex3f(p, 1.0f, bottom, z_right);
    mygpu_vertex3f(p, 1.0f, top, z_right);
    mygpu_vertex3f(p, -1.0f, top, z_left);
    mygpu_end(p);
}

static void configure(struct mygpu_pipeline *p)
{
    mygpu_viewport(p, 0, 0, WIDTH, HEIGHT);
    mygpu_matrix_mode(p, MYGPU_MODELVIEW);
    mygpu_load_identity(p);
    mygpu_matrix_mode(p, MYGPU_PROJECTION);
    mygpu_load_identity(p);
    mygpu_disable(p, MYGPU_TEXTURE_2D);
    mygpu_disable(p, MYGPU_ALPHA_TEST);
    mygpu_disable(p, MYGPU_BLEND);
    mygpu_enable(p, MYGPU_DEPTH_TEST);
    mygpu_depth_func(p, MYGPU_LESS);
    mygpu_depth_mask(p, true);
    mygpu_depth_range(p, 0.0, 1.0);
    mygpu_clear(p);
}

static void expect_flat(const struct mygpu_pipeline *p, int32_t value)
{
    int32_t depth[PIXELS];
    CHECK(mygpu_pipeline_copy_depth_q24(p, depth, PIXELS, WIDTH) == 0);
    for (size_t i = 0; i < PIXELS; ++i) CHECK(depth[i] == value);
}

static void check_depth_semantics(struct mygpu_pipeline *p)
{
    int32_t depth[PIXELS];
    configure(p);
    expect_flat(p, INT32_MAX);
    rect(p, -1, 1, 0.5f, 0.5f);
    expect_flat(p, Q24_ONE * 3 / 4);
    rect(p, -1, 1, -0.5f, -0.5f);
    expect_flat(p, Q24_ONE / 4);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, Q24_ONE / 4); /* farther fragments failed depth */

    configure(p);
    mygpu_disable(p, MYGPU_DEPTH_TEST);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, INT32_MAX);
    mygpu_enable(p, MYGPU_DEPTH_TEST);
    mygpu_depth_mask(p, false);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, INT32_MAX);
    mygpu_depth_mask(p, true);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, Q24_ONE / 2);
    mygpu_depth_mask(p, false);
    rect(p, -1, 1, -0.5f, -0.5f);
    expect_flat(p, Q24_ONE / 2);

    configure(p);
    mygpu_depth_func(p, MYGPU_ALWAYS);
    rect(p, -1, 1, -0.5f, -0.5f);
    mygpu_depth_func(p, MYGPU_GREATER);
    rect(p, -1, 1, 0.5f, 0.5f);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, Q24_ONE * 3 / 4);

    configure(p);
    mygpu_depth_range(p, 0.125, 0.875);
    rect(p, -1, 1, -0.5f, -0.5f);
    expect_flat(p, Q24_ONE * 5 / 16);
    configure(p);
    mygpu_depth_range(p, 1.0, 0.0);
    rect(p, -1, 1, -0.5f, -0.5f);
    expect_flat(p, Q24_ONE * 3 / 4);
    rect(p, -1, 1, 0.5f, 0.5f);
    expect_flat(p, Q24_ONE / 4);

    configure(p);
    mygpu_depth_range(p, 1.0, 1.0);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, Q24_ONE); /* valid far depth is not the clear sentinel */
    configure(p);
    mygpu_depth_range(p, 0.0, 0.0);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, 0);
    configure(p);
    mygpu_depth_range(p, 1.0 / 33554432.0, 1.0 / 33554432.0);
    rect(p, -1, 1, 0, 0);
    expect_flat(p, 1); /* exact half Q24 unit rounds away from zero */

    configure(p);
    rect(p, -1, 1, -1, 1);
    CHECK(mygpu_pipeline_copy_depth_q24(p, depth, PIXELS, WIDTH) == 0);
    for (size_t y = 0; y < HEIGHT; ++y)
        for (size_t x = 0; x < WIDTH; ++x)
            CHECK(depth[y * WIDTH + x] == (int32_t)((2 * x + 1) * 524288));

    configure(p);
    rect(p, 0, 1, -0.5f, -0.5f); /* positive clip Y is the top of the image */
    rect(p, -1, 0, 0.5f, 0.5f);
    CHECK(mygpu_pipeline_copy_depth_q24(p, depth, PIXELS, WIDTH) == 0);
    for (size_t y = 0; y < HEIGHT; ++y)
        for (size_t x = 0; x < WIDTH; ++x)
            CHECK(depth[y * WIDTH + x] == (y < HEIGHT / 2 ? Q24_ONE / 4 : Q24_ONE * 3 / 4));
}

static void check_stride_and_errors(struct mygpu_pipeline *p,
                                   struct mygpu_framebuffer *fb)
{
    enum { STRIDE=WIDTH+3, STORAGE=STRIDE*HEIGHT+6 };
    int32_t storage[STORAGE], before[STORAGE];
    uint32_t color_before[PIXELS];
    int32_t *dst=storage+3;
    size_t minimum=(HEIGHT-1)*STRIDE+WIDTH;
    struct mygpu_pipeline *empty=mygpu_pipeline_create(WIDTH, HEIGHT);
    CHECK(empty != NULL);
    for (size_t i=0; i<STORAGE; ++i) storage[i]=SENTINEL;
    memcpy(before, storage, sizeof(storage));
    memcpy(color_before, fb->pixels, sizeof(color_before));

#define REJECT(call, expected_errno) do { \
    errno=0; CHECK((call) == -1); CHECK(errno == (expected_errno)); \
    CHECK(memcmp(storage, before, sizeof(storage)) == 0); \
} while (0)
    REJECT(mygpu_pipeline_copy_depth_q24(NULL,dst,minimum,STRIDE), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,NULL,minimum,STRIDE), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,WIDTH-1), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum-1,STRIDE), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,0,STRIDE), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,SIZE_MAX,STRIDE), EOVERFLOW);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,SIZE_MAX/sizeof(*dst)), EOVERFLOW);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,SIZE_MAX), EOVERFLOW);
    REJECT(mygpu_pipeline_copy_depth_q24(p,(int32_t *)((uint8_t *)dst+1),minimum,STRIDE), EINVAL);
    REJECT(mygpu_pipeline_copy_depth_q24(p,(int32_t *)(UINTPTR_MAX & ~(uintptr_t)3),minimum,STRIDE), EOVERFLOW);
    REJECT(mygpu_pipeline_copy_depth_q24(empty,dst,minimum,STRIDE), ENODATA);
    mygpu_begin(p,MYGPU_TRIANGLES);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,STRIDE), EBUSY);
    mygpu_end(p);
    struct mygpu_framebuffer invalid=*fb;
    invalid.height=0;mygpu_pipeline_bind_framebuffer(p,&invalid);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,STRIDE), EINVAL);
    mygpu_pipeline_bind_framebuffer(p,fb);
    invalid=*fb;invalid.stride=0;mygpu_pipeline_bind_framebuffer(p,&invalid);
    REJECT(mygpu_pipeline_copy_depth_q24(p,dst,minimum,STRIDE), EINVAL);
    mygpu_pipeline_bind_framebuffer(p,fb);
#undef REJECT
    CHECK(mygpu_pipeline_copy_depth_q24(p,dst,minimum,STRIDE) == 0);
    for (size_t i=0; i<STORAGE; ++i) {
        bool pixel=i>=3 && i<3+minimum && (i-3)%STRIDE<WIDTH;
        int32_t value=pixel ? ((i-3)/STRIDE<HEIGHT/2 ? Q24_ONE/4 : Q24_ONE*3/4) : SENTINEL;
        CHECK(storage[i] == value);
    }
    CHECK(memcmp(fb->pixels,color_before,sizeof(color_before)) == 0);
    /* Changing the exported copy must not mutate the pipeline's stored depth. */
    memset(storage,0,sizeof(storage));
    CHECK(mygpu_pipeline_copy_depth_q24(p,dst,minimum,STRIDE) == 0);
    CHECK(dst[0] == Q24_ONE/4 && dst[(HEIGHT-1)*STRIDE] == Q24_ONE*3/4);
    mygpu_pipeline_destroy(empty);
}

static void check_replay_and_scale_contract(struct mygpu_pipeline *p)
{
    struct mygpu_hw_scene scene;
    int32_t depth[PIXELS];
    configure(p);
    rect(p,-1,1,0.5f,0.5f);
    mygpu_hw_scene_init(&scene);
    CHECK(mygpu_pipeline_begin_scene_capture(p,&scene) == 0);
    errno=0;
    CHECK(mygpu_pipeline_copy_depth_q24(p,depth,PIXELS,WIDTH) == -1 && errno == EBUSY);
    rect(p,-1,1,-0.5f,-0.5f);
    CHECK(mygpu_pipeline_end_scene_capture(p) == 0);
    CHECK(mygpu_pipeline_render_scene_scaled(p,&scene,2) == 0);
    expect_flat(p,Q24_ONE*3/4); /* scale 2 restored the old full-size depth */
    CHECK(mygpu_pipeline_render_scene(p,&scene) == 0);
    expect_flat(p,Q24_ONE/4);
    mygpu_clear_buffers(p,false,true);
    expect_flat(p,INT32_MAX);
    CHECK(mygpu_pipeline_render_scene_scaled(p,&scene,1) == 0);
    expect_flat(p,Q24_ONE/4);
    mygpu_hw_scene_destroy(&scene);
}

int main(void)
{
    uint32_t pixels[PIXELS];
    struct mygpu_framebuffer fb={.pixels=pixels,.stride=WIDTH*4,.width=WIDTH,.height=HEIGHT};
    struct mygpu_pipeline *p=mygpu_pipeline_create(WIDTH,HEIGHT);
    CHECK(p != NULL);
    mygpu_pipeline_bind_framebuffer(p,&fb);
    check_depth_semantics(p);
    check_stride_and_errors(p,&fb);
    check_replay_and_scale_contract(p);
    mygpu_pipeline_destroy(p);
    printf("PASS software depth export: %u checks; complete depth images, range/mask/occlusion, stride/bounds and replay scale contract\n",checks);
    return 0;
}
