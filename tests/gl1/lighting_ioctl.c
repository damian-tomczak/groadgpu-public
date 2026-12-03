/* Exercise the production serializer + DRM submit path, replacing only the
 * kernel ioctl and the context/device association with deterministic peers. */
#include "groad_gl1_lighting_dispatch.h"
#include "groad_umd.h"
#include "mygpu_drm.h"
#include <drm/groad_drm.h>
#include <assert.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static struct mygpu_drm_device device = { .fd = 7, .ctx_id = 19 };
static unsigned calls;
static int kernel_errno;

int groad_context_light_vertex(struct groad_context *ctx,
                               const uint32_t words[GROAD_LIGHT_PACKET_WORDS], uint32_t *argb)
{
    (void)ctx;
    return mygpu_drm_light_vertex(&device, words, argb);
}

int __wrap_drmIoctl(int fd, unsigned long cmd, void *arg)
{
    struct drm_groad_light_vertex *request = arg;
    assert(fd == device.fd && cmd == DRM_IOCTL_GROAD_LIGHT_VERTEX && request->ctx_id == 19);
    const uint32_t *words = request->words;
    assert(words[GROAD_LIGHT_FLAGS] == ((1u << 1) | GROAD_LIGHT_NORMALIZE | GROAD_LIGHT_BACK_NORMAL));
    assert(words[GROAD_LIGHT_EYE] == (uint32_t)-65536 && words[GROAD_LIGHT_EYE + 1] == 32768);
    assert(words[GROAD_LIGHT_NORMAL + 2] == 65536 && words[GROAD_LIGHT_MAT_DIFFUSE + 3] == 32768);
    const uint32_t *light = words + GROAD_LIGHT_ARRAY + GROAD_LIGHT_STRIDE;
    assert(light[GROAD_LS_POSITION] == 2 * 65536 && light[GROAD_LS_POSITIONAL] == 1);
    assert(light[GROAD_LS_SPOT_COS] == 32768 && light[GROAD_LS_SPOT_AXIS + 2] == (uint32_t)-65536);
    for (unsigned i = 0; i < GROAD_LIGHT_STRIDE; ++i)
        assert(words[GROAD_LIGHT_ARRAY + i] == 0);
    for (unsigned i = GROAD_LIGHT_HEADER_WORDS; i < GROAD_LIGHT_ARRAY; ++i)
        assert(words[i] == 0);
    for (unsigned i = GROAD_LIGHT_RECORD_WORDS; i < GROAD_LIGHT_STRIDE; ++i)
        assert(light[i] == 0);
    ++calls;
    if (kernel_errno) {
        errno = kernel_errno;
        return -1;
    }
    request->rgba = 0x78123456u;
    return 0;
}

int main(void)
{
    struct gl1_lighting_state s = { .normalize = true };
    const GLfloat eye[4] = {-2, 1, 0, 2}, normal[3] = {0, 0, 1};
    GLubyte rgba[4] = {0};
    uint32_t words[GROAD_LIGHT_PACKET_WORDS];
    s.light[1].enabled = true;
    s.light[1].position[0] = 4;
    s.light[1].position[3] = 2;
    s.light[1].spot_cutoff = 60;
    s.light[1].spot_direction[2] = -4;
    s.material[1].diffuse[3] = 0.5f;
    assert(gl1_prepare_lighting(words, &s) == 0);

    assert(gl1_shade_vertex(NULL, words, &s, eye, normal, true, rgba) == -1);
    assert(errno == EOPNOTSUPP && calls == 0);
    device.capabilities = GROAD_CAP_VERTEX_LIGHTING;
    kernel_errno = ETIMEDOUT;
    assert(gl1_shade_vertex(NULL, words, &s, eye, normal, true, rgba) == -1);
    assert(errno == ETIMEDOUT && calls == 1 && memcmp(rgba, (GLubyte[4]){0}, 4) == 0);
    kernel_errno = 0;
    assert(gl1_shade_vertex(NULL, words, &s, eye, normal, true, rgba) == 0);
    assert(calls == 2 && memcmp(rgba, (GLubyte[]){0x12, 0x34, 0x56, 0x78}, 4) == 0);

    assert(gl1_shade_vertex(NULL, words, &s, (GLfloat[]){32768, 0, 0, 1}, normal,
                            true, rgba) == -1 && errno == ERANGE && calls == 2);
    assert(gl1_shade_vertex(NULL, words, &s, eye, (GLfloat[]){NAN, 0, 1},
                            true, rgba) == -1 && errno == ERANGE && calls == 2);
    puts("PASS hardware lighting packet, context ioctl, result channels, capability and fault handling");
}
