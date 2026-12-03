/* SPDX-License-Identifier: GPL-2.0 */
/* Reuse the independent DDR/ordinary-command peer. Its legacy test main is
 * retained for compilation coverage and is never run by this v4 fixture. */
#define main retained_native_peer_main
#include "test_taau_native_live.c"
#undef main
#include "../vendor/gowin_pcie_demo/driver/gowin_frame_dmabuf.h"
#include "../vendor/gowin_pcie_demo/include/gowin_native_dma_uapi.h"
#include <inttypes.h>

enum frame_defect {
    FRAME_OK, FRAME_BEGIN_FAIL, FRAME_END_FAIL, FRAME_BAD_PIXEL_CRC,
    FRAME_STALE_HEADER, FRAME_STALE_FENCE, FRAME_PARTIAL_DMA,
    FRAME_DOORBELL_EINTR, FRAME_DELAY_HEADER, FRAME_DELAY_FENCE,
    FRAME_IDENTICAL_STALE_FENCE, FRAME_EXPORT_FAIL, FRAME_EXPORT_BAD_LAYOUT,
    FRAME_UNSUPPORTED_CAPABILITY, FRAME_PARTIAL_SECOND_DATA,
    FRAME_SECOND_DOORBELL_EINTR, FRAME_RESET_DURING_SECOND_DATA,
    FRAME_BATCH_PARTIAL_SETUP, FRAME_BATCH_UNSUPPORTED,
    FRAME_BATCH_STATUS_ERROR, FRAME_BATCH_STATUS_ALL_ONES,
    FRAME_RAW_PAUSE_EINTR, FRAME_RAW_PAUSE_DEADLINE,
    FRAME_RAW_PAUSE_BACKWARD, FRAME_RAW_PAUSE_CLOCK_FAILURE
};

enum caps_defect { CAPS_OK, CAPS_ERROR, CAPS_BAD_VERSION, CAPS_BAD_RESERVED,
    CAPS_BAD_MAX_BYTES };

static bool batch_mode;

struct frame_model {
    struct model peer;
    struct taau_native_dma_io io;
    enum frame_defect defect;
    enum caps_defect caps_defect;
    unsigned char *frames[2];
    size_t sizes[2];
    uint32_t heights[2], content_y[2], covered;
    uint64_t last_frames[2];
    unsigned frame_closes[2], frame_unmaps[2], exports, begins, ends, end_errors;
    unsigned raw_commands, raw_data, raw_headers, raw_fences, header_waits;
    unsigned range_commands, range_index, range_total, range_mutation;
    unsigned raw_stage, active_slot, delayed_fence_pauses, raw_delivered;
    unsigned raw_pause_calls;
    int64_t raw_ready_delay_ns, raw_transfer_ns, raw_ready_at;
    unsigned ioctl_calls, register_reads, register_writes, batch_submits, batch_flushes, status_pairs;
    uint64_t descriptor_hash, register_hash;
    bool active, injected, reset, clock_failure;
};

static uint64_t frame_dma(unsigned slot)
{
    return UINT64_C(0x200000000) + (uint64_t)slot * UINT64_C(0x800000);
}

static void frame_protection(struct frame_model *m, unsigned slot, size_t offset,
                              size_t bytes, int protection)
{
    const size_t first = offset & ~(size_t)4095u;
    const size_t last = (offset + bytes + 4095u) & ~(size_t)4095u;

    CHECK(last <= m->sizes[slot]);
    CHECK(!mprotect(m->frames[slot] + first, last - first, protection));
}

static int frame_close(void *opaque, int fd)
{
    struct frame_model *m = opaque;

    if (fd == 100 || fd == 101) {
        ++m->frame_closes[(unsigned)(fd - 100)];
        return 0;
    }
    return nclose(&m->peer, fd);
}

static void *frame_map(void *opaque, size_t bytes, int fd)
{
    struct frame_model *m = opaque;

    if (fd == 100 || fd == 101) {
        const unsigned slot = (unsigned)(fd - 100);

        CHECK(bytes == m->sizes[slot]);
        return m->frames[slot];
    }
    return nmap(&m->peer, bytes, fd);
}

static int frame_unmap(void *opaque, void *address, size_t bytes)
{
    struct frame_model *m = opaque;

    for (unsigned slot = 0; slot < 2; ++slot)
        if (address == m->frames[slot]) {
            CHECK(bytes == m->sizes[slot]);
            ++m->frame_unmaps[slot];
            return 0;
        }
    return nunmap(&m->peer, address, bytes);
}

static void prepare_raw_reply(struct frame_model *m, unsigned opcode)
{
    struct model *peer = &m->peer;
    unsigned char original[TAAU_MAILBOX_BYTES];

    memcpy(original, peer->request, sizeof original);
    if (opcode == TAAU_MB_READ_RANGE) {
        const unsigned position = m->range_index * TAAU_MAILBOX_PAYLOAD;
        unsigned bytes = m->range_total - position;

        if (bytes > TAAU_MAILBOX_PAYLOAD) bytes = TAAU_MAILBOX_PAYLOAD;
        taau_mb_put(peer->request, 8, taau_mb_get(original, 8) + position);
        taau_mb_put(peer->request, 10, bytes);
    }
    taau_mb_put(peer->request, 1, TAAU_MAILBOX_VERSION << 16 | TAAU_MB_READ);
    taau_mb_seal(peer->request);
    if (opcode == TAAU_MB_READ_RANGE && m->range_index) {
        CHECK(peer->sequence == wide(peer->request, 4));
        --peer->sequence;
    }
    make_reply(peer);
    memcpy(peer->request, original, sizeof original);
    taau_mb_put(peer->reply, 1, TAAU_MAILBOX_VERSION << 16 | opcode);
    if (opcode == TAAU_MB_READ_RANGE) {
        taau_mb_put(peer->reply, 10, m->range_index);
        taau_mb_put(peer->reply, 11, m->range_total);
        taau_mb_put(peer->reply, 12, taau_mb_get(original, 8));
        taau_mb_put(peer->reply, 13, (m->range_total + TAAU_MAILBOX_PAYLOAD - 1u) /
                                   TAAU_MAILBOX_PAYLOAD);
        if (m->range_index == 1u && m->range_mutation >= 1u && m->range_mutation <= 5u) {
            const unsigned words[] = {10, 11, 12, 13, 8};
            const unsigned word = words[m->range_mutation - 1u];

            taau_mb_put(peer->reply, word, taau_mb_get(peer->reply, word) ^ 1u);
        }
    }
    taau_mb_seal(peer->reply);
    ++m->raw_commands;
    m->raw_stage = 0;
    m->raw_delivered = 0;
    m->header_waits = m->defect == FRAME_DELAY_HEADER ||
        m->defect >= FRAME_RAW_PAUSE_EINTR ? 2u : 0u;
    m->raw_ready_at = peer->now + m->raw_ready_delay_ns;
}

static void prepare_reply(struct frame_model *m)
{
    struct model *peer = &m->peer;
    const unsigned opcode = taau_mb_get(peer->request, 1) & 0xffffu;

    if (opcode == TAAU_MB_RAW_READ || opcode == TAAU_MB_READ_RANGE) {
        if (opcode == TAAU_MB_READ_RANGE) {
            ++m->range_commands;
            m->range_index = 0;
            m->range_total = taau_mb_get(peer->request, 10);
            CHECK(m->range_total >= 32u && m->range_total <= TAAU_MAILBOX_RANGE_BYTES);
            CHECK(!(m->range_total & 31u));
        }
        prepare_raw_reply(m, opcode);
    } else {
        make_reply(peer);
        if (opcode == TAAU_MB_OPEN) {
            taau_mb_put(peer->reply, 10,
                m->defect == FRAME_UNSUPPORTED_CAPABILITY ? 0u :
                TAAU_MAILBOX_VERSION == 5u && m->range_mutation != 9u ? 3u : 1u);
            taau_mb_seal(peer->reply);
        }
    }
}

static void metadata_reply(struct frame_model *m, unsigned char *destination, bool fence)
{
    memcpy(destination, m->peer.reply, 64);
    if ((!fence && m->defect == FRAME_STALE_HEADER) ||
        (fence && (m->defect == FRAME_STALE_FENCE ||
                   m->defect == FRAME_IDENTICAL_STALE_FENCE)))
        taau_mb_put(destination, 4, taau_mb_get(destination, 4) - 1u);
}

static int frame_c2h(struct frame_model *m, uint64_t address, size_t bytes)
{
    struct model *peer = &m->peer;
    const uint64_t control = UINT64_C(0x100004400);

    if (address == control) {
        unsigned char *destination = peer->dma[1] + 1024;

        if (peer->pending_h2c) {
            CHECK(bytes == TAAU_MAILBOX_BYTES);
            memcpy(peer->request, peer->dma[0] + 1024, TAAU_MAILBOX_BYTES);
            for (size_t i = 0; i < bytes; ++i)
                destination[i] = (unsigned char)(peer->request[i] ^ 0xffu);
            peer->pending_h2c = false;
            ++peer->echo_submissions;
            prepare_reply(m);
            return 0;
        }
        ++peer->reply_submissions;
        const unsigned opcode = taau_mb_get(peer->request, 1) & 0xffffu;
        if (opcode != TAAU_MB_RAW_READ && opcode != TAAU_MB_READ_RANGE) {
            CHECK(bytes == TAAU_MAILBOX_BYTES);
            memcpy(destination, peer->reply, bytes);
            return 0;
        }
        if (opcode == TAAU_MB_READ_RANGE && m->raw_stage == 3u &&
            (m->range_index + 1u) * TAAU_MAILBOX_PAYLOAD < m->range_total) {
            ++m->range_index;
            prepare_raw_reply(m, opcode);
        }
        CHECK(bytes == 64u);
        if (m->raw_stage == 0) {
            ++m->raw_headers;
            peer->now += m->raw_transfer_ns;
            if (m->header_waits || peer->now < m->raw_ready_at) {
                if (m->header_waits) --m->header_waits;
                for (size_t i = 0; i < bytes; ++i)
                    destination[i] = (unsigned char)(peer->request[i] ^ 0xffu);
            } else {
                metadata_reply(m, destination, false);
                if (m->defect != FRAME_STALE_HEADER)
                    m->raw_stage = 1;
            }
        } else {
            CHECK(m->raw_stage == 2);
            ++m->raw_fences;
            if (m->defect == FRAME_DELAY_FENCE) {
                m->delayed_fence_pauses = 2;
            } else {
                metadata_reply(m, destination, true);
                m->raw_stage = 3;
            }
        }
        return 0;
    }
    CHECK(m->active && m->raw_stage == 1);
    const unsigned slot = m->active_slot;
    const uint64_t first = frame_dma(slot) +
        (uint64_t)m->content_y[slot] * GOWIN_FRAME_STRIDE;
    CHECK(gowin_frame_descriptor_valid(first, m->covered, address, bytes));
    const unsigned raw_bytes = taau_mb_get(peer->reply, 7);
    CHECK(m->raw_delivered < raw_bytes);
    const size_t remaining = raw_bytes - m->raw_delivered;
    const size_t page_left = 4096u - (size_t)(address & 4095u);
    CHECK(bytes == (remaining < page_left ? remaining : page_left));
    const bool second_data = m->raw_delivered != 0;
    ++m->raw_data;
    m->covered += (uint32_t)bytes;
    if ((m->defect == FRAME_DOORBELL_EINTR ||
         (m->defect == FRAME_SECOND_DOORBELL_EINTR && second_data)) && !m->injected) {
        m->injected = true;
        errno = EINTR;
        return -1;
    }
    const size_t offset = (size_t)(address - frame_dma(slot));
    frame_protection(m, slot, offset, bytes, PROT_READ | PROT_WRITE);
    size_t transferred = bytes;
    if ((m->defect == FRAME_PARTIAL_DMA ||
         (m->defect == FRAME_PARTIAL_SECOND_DATA && second_data)) && !m->injected) {
        transferred -= 32;
        m->injected = true;
    }
    if (m->defect != FRAME_IDENTICAL_STALE_FENCE)
        memcpy(m->frames[slot] + offset, peer->reply + 64 + m->raw_delivered, transferred);
    if (m->defect == FRAME_BAD_PIXEL_CRC && !m->injected) {
        m->frames[slot][offset] ^= 1u;
        m->injected = true;
    }
    frame_protection(m, slot, offset, bytes, PROT_READ);
    m->raw_delivered += (unsigned)bytes;
    CHECK(m->raw_delivered <= raw_bytes);
    if (m->raw_delivered == raw_bytes)
        m->raw_stage = 2;
    if (m->defect == FRAME_RESET_DURING_SECOND_DATA && second_data) {
        m->injected = true;
        m->reset = true;
    }
    return 0;
}

static int frame_register_ioctl(void *opaque, int fd, unsigned long opcode, void *argument)
{
    struct frame_model *m = opaque;
    struct model *peer = &m->peer;

    CHECK(fd == 7);
    if (opcode == GOWIN_BAR_READ_DWORD || opcode == GOWIN_BAR_WRITE_DWORD) {
        const struct gowin_iotcl_param *p = argument;
        const uint64_t observation[] = {opcode, p->bar_offset,
            opcode == GOWIN_BAR_WRITE_DWORD ? p->bar_dword : 0u};

        for (unsigned i = 0; i < sizeof observation / sizeof observation[0]; ++i)
            m->register_hash = (m->register_hash ^ observation[i]) * UINT64_C(1099511628211);
    }
    if (opcode == GOWIN_BAR_READ_DWORD)
        ++m->register_reads;
    if (opcode == GOWIN_BAR_WRITE_DWORD)
        ++m->register_writes;
    if (opcode == GOWIN_FRAME_EXPORT) {
        struct gowin_frame_export *p = argument;

        CHECK(p->version == 1 && p->slot < 2u && p->fd == -1);
        CHECK(!m->frames[p->slot] && !peer->submits);
        if (m->defect == FRAME_EXPORT_FAIL && p->slot == 1u) {
            errno = ENOMEM;
            return -1;
        }
        const unsigned slot = p->slot;
        m->sizes[slot] = ((size_t)p->surface_height * 5120u + 4095u) & ~(size_t)4095u;
        m->frames[slot] = mmap(NULL, m->sizes[slot], PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        CHECK(m->frames[slot] != MAP_FAILED);
        memset(m->frames[slot], 0x7a, m->sizes[slot]);
        m->heights[slot] = p->surface_height;
        m->content_y[slot] = p->content_y;
        if (m->defect == FRAME_IDENTICAL_STALE_FENCE)
            for (unsigned y = 0; y < OH; ++y)
                for (unsigned x = 0; x < OW; ++x)
                    taau_mb_put(m->frames[slot] + ((size_t)p->content_y + y) * 5120u + x * 4u,
                                 0, UINT32_C(0x001247ac) + x * 13u + y * 103u + 1u);
        CHECK(!mprotect(m->frames[slot], m->sizes[slot], PROT_READ));
        p->fd = 100 + (int)slot;
        p->stride = m->defect == FRAME_EXPORT_BAD_LAYOUT ? 5152u : 5120u;
        p->size = m->sizes[slot];
        p->dma_address = frame_dma(slot);
        ++m->exports;
        return 0;
    }
    if (opcode == GOWIN_FRAME_BEGIN) {
        const struct gowin_frame_begin *p = argument;

        CHECK(p->version == 1 && p->slot < 2u && p->frame_id);
        CHECK(!m->active && p->frame_id > m->last_frames[p->slot]);
        ++m->begins;
        if (m->defect == FRAME_BEGIN_FAIL) {
            errno = EBUSY;
            return -1;
        }
        m->last_frames[p->slot] = p->frame_id;
        m->active = true;
        m->active_slot = p->slot;
        m->covered = 0;
        return 0;
    }
    if (opcode == GOWIN_FRAME_END) {
        const struct gowin_frame_end *p = argument;

        CHECK(p->version == 1 && p->slot < 2u && !p->reserved);
        if (p->error) {
            ++m->end_errors;
            m->active = false;
            errno = EIO;
            return -1;
        }
        CHECK(m->active && p->slot == m->active_slot);
        CHECK(p->frame_id == m->last_frames[p->slot]);
        CHECK(m->covered == GOWIN_FRAME_CONTENT_BYTES && m->raw_stage == 3);
        m->active = false;
        if (m->defect == FRAME_END_FAIL) {
            errno = EIO;
            return -1;
        }
        ++m->ends;
        return 0;
    }
    if (opcode == GOWIN_ABORT) {
        m->active = false;
        return nioctl(peer, fd, opcode, argument);
    }
    if (opcode == GOWIN_BAR_READ_DWORD && m->reset) {
        struct gowin_iotcl_param *p = argument;

        p->bar_dword = UINT32_MAX;
        return 0;
    }
    if (opcode != GOWIN_BAR_WRITE_DWORD)
        return nioctl(peer, fd, opcode, argument);
    struct gowin_iotcl_param *p = argument;
    if (p->bar_offset < 0x100)
        return 0;
    const unsigned channel = p->bar_offset >= 0x200;
    const unsigned index = (p->bar_offset - (channel ? 0x200u : 0x100u)) / 4u;
    CHECK(index < 4u);
    peer->desc[channel][index] = p->bar_dword;
    if (index != 3u)
        return 0;
    const uint64_t address = (uint64_t)peer->desc[channel][0] |
                             (uint64_t)peer->desc[channel][1] << 32;
    const size_t bytes = (size_t)peer->desc[channel][2] * 4u;
    const uint64_t descriptor[] = {channel, address, bytes, peer->desc[channel][3]};
    for (unsigned i = 0; i < sizeof descriptor / sizeof descriptor[0]; ++i)
        m->descriptor_hash = (m->descriptor_hash ^ descriptor[i]) * UINT64_C(1099511628211);
    if (!channel) {
        CHECK(address == UINT64_C(0x100000400) && bytes == TAAU_MAILBOX_BYTES);
        CHECK(!peer->pending_h2c);
        peer->pending_h2c = true;
        ++peer->submits;
        return 0;
    }
    return frame_c2h(m, address, bytes);
}

static int frame_ioctl(void *opaque, int fd, unsigned long opcode, void *argument)
{
    struct frame_model *m = opaque;

    ++m->ioctl_calls;
    if (opcode == GOWIN_NATIVE_DMA_H2C_STATUS_CAPS ||
        opcode == GOWIN_NATIVE_DMA_C2H_SUBMIT_STATUS_CAPS) {
        for (unsigned i = 0; i < 32u; ++i) CHECK(((const unsigned char *)argument)[i] == 0);
        errno = ENOTTY;
        return -1;
    }
    if (opcode == GOWIN_NATIVE_DMA_CAPS) {
        struct gowin_native_dma_caps *p = argument;

        CHECK(p && !p->version && !p->features && !p->max_bytes && !p->reserved);
        CHECK(!m->peer.submits);
        if (!batch_mode) {
            errno = ENOTTY;
            return -1;
        }
        if (m->caps_defect == CAPS_ERROR) {
            errno = EIO;
            return -1;
        }
        p->version = GOWIN_NATIVE_DMA_VERSION;
        p->features = GOWIN_NATIVE_DMA_F_SUBMIT | GOWIN_NATIVE_DMA_F_STATUS_PAIR;
        p->max_bytes = 3072;
        if (m->caps_defect == CAPS_BAD_VERSION)
            ++p->version;
        if (m->caps_defect == CAPS_BAD_RESERVED)
            p->reserved = 1;
        if (m->caps_defect == CAPS_BAD_MAX_BYTES)
            p->max_bytes = 31;
        return 0;
    }
    if (opcode == GOWIN_NATIVE_DMA_SUBMIT
       ) {
        struct gowin_native_dma_submit *p = argument;

        CHECK(batch_mode && p && p->version == GOWIN_NATIVE_DMA_VERSION);
        CHECK(p->channel <= 1u && p->bytes && !(p->bytes & 31u));
            CHECK(p->bytes <= 3072u);
        CHECK(p->tag >= 16u && p->tag <= 31u && !p->status);
        CHECK(!(p->flags & ~GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH));
        ++m->batch_submits;
        if (m->defect == FRAME_BATCH_UNSUPPORTED && m->active && m->raw_commands) {
            m->injected = true;
            errno = ENOTTY;
            return -1;
        }
        const uint32_t base = p->channel ? 0x200u : 0x100u;
        const uint32_t values[] = {(uint32_t)p->address, (uint32_t)(p->address >> 32),
            p->bytes / 4u, p->tag};
        for (unsigned i = 0; i < 4; ++i) {
            struct gowin_iotcl_param word = {0};

            word.bar_idx = 0;
            word.bar_type = 2;
            word.bar_offset = base + i * 4u;
            word.bar_dword = values[i];
            if (frame_register_ioctl(m, fd, GOWIN_BAR_WRITE_DWORD, &word))
                return -1;
            if (m->defect == FRAME_BATCH_PARTIAL_SETUP && m->active &&
                p->address >= frame_dma(0) && i == 2u && !m->injected) {
                m->injected = true;
                errno = EIO;
                return -1;
            }
        }
        if (p->flags & GOWIN_NATIVE_DMA_SUBMIT_F_FLUSH) {
            struct gowin_iotcl_param status = {0};

            ++m->batch_flushes;
            status.bar_idx = 0;
            status.bar_type = 2;
            status.bar_offset = base + 0x14u;
            if (frame_register_ioctl(m, fd, GOWIN_BAR_READ_DWORD, &status))
                return -1;
            if (status.bar_dword == UINT32_MAX) {
                errno = EIO;
                return -1;
            }
            p->status = status.bar_dword;
        }
        return 0;
    }
    if (opcode == GOWIN_NATIVE_DMA_STATUS_PAIR) {
        struct gowin_native_dma_status *p = argument;

        CHECK(batch_mode && p && p->version == GOWIN_NATIVE_DMA_VERSION);
        CHECK(!p->h2c_status && !p->c2h_status && !p->reserved);
        ++m->status_pairs;
        if (m->active && m->raw_commands && !m->injected &&
            (m->defect == FRAME_BATCH_STATUS_ERROR ||
             m->defect == FRAME_BATCH_STATUS_ALL_ONES)) {
            m->injected = true;
            if (m->defect == FRAME_BATCH_STATUS_ERROR) {
                errno = EIO;
                return -1;
            }
            p->h2c_status = UINT32_MAX;
            return 0;
        }
        for (unsigned channel = 0; channel < 2; ++channel) {
            struct gowin_iotcl_param status = {0};

            status.bar_idx = 0;
            status.bar_type = 2;
            status.bar_offset = channel ? 0x214u : 0x114u;
            if (frame_register_ioctl(m, fd, GOWIN_BAR_READ_DWORD, &status))
                return -1;
            if (status.bar_dword == UINT32_MAX) {
                errno = EIO;
                return -1;
            }
            if (channel)
                p->c2h_status = status.bar_dword;
            else
                p->h2c_status = status.bar_dword;
        }
        return 0;
    }
    return frame_register_ioctl(m, fd, opcode, argument);
}

static int frame_pause(void *opaque)
{
    struct frame_model *m = opaque;

    if (((taau_mb_get(m->peer.request, 1) & 0xffffu) == TAAU_MB_RAW_READ ||
         (taau_mb_get(m->peer.request, 1) & 0xffffu) == TAAU_MB_READ_RANGE) &&
        m->raw_stage == 0) {
        ++m->raw_pause_calls;
        if (!m->injected) {
            if (m->defect == FRAME_RAW_PAUSE_EINTR) {
                m->injected = true;
                errno = EINTR;
                return -1;
            }
            if (m->defect == FRAME_RAW_PAUSE_DEADLINE) {
                m->injected = true;
                m->peer.now += INT64_C(2000000000);
                return 0;
            }
            if (m->defect == FRAME_RAW_PAUSE_BACKWARD) {
                m->injected = true;
                --m->peer.now;
                return 0;
            }
            if (m->defect == FRAME_RAW_PAUSE_CLOCK_FAILURE) {
                m->injected = true;
                m->clock_failure = true;
                return 0;
            }
        }
    }
    if (m->delayed_fence_pauses && !--m->delayed_fence_pauses) {
        memcpy(m->peer.dma[1] + 1024, m->peer.reply, 64);
        m->raw_stage = 3;
    }
    return npause(&m->peer);
}

static int64_t frame_now(void *opaque)
{
    struct frame_model *m = opaque;

    return m->clock_failure ? -1 : nnow(&m->peer);
}

static int frame_create(struct frame_model *m, struct taau_live **out,
                          unsigned height, unsigned content_y)
{
    m->io = (struct taau_native_dma_io){m, nopen, frame_close, nstat,
        frame_ioctl, frame_map, frame_unmap, frame_now, frame_pause};
    return taau_native_live_create_present_with_io(out, "/dev/mailbox-model",
        height, content_y, &m->io, UINT64_C(0x12345678abcdef01));
}

static void frame_model_destroy(struct frame_model *m)
{
    for (unsigned slot = 0; slot < 2u; ++slot)
        if (m->frames[slot])
            CHECK(!munmap(m->frames[slot], m->sizes[slot]));
    free(m);
}

static void verify_surface(const struct frame_model *m, unsigned slot, uint64_t frame_id)
{
    const size_t first = (size_t)m->content_y[slot] * 5120u;
    const size_t end = first + GOWIN_FRAME_CONTENT_BYTES;

    for (size_t offset = 0; offset < first; ++offset)
        CHECK(m->frames[slot][offset] == 0x7a);
    for (unsigned y = 0; y < OH; ++y)
        for (unsigned x = 0; x < OW; ++x)
            CHECK(taau_mb_get(m->frames[slot] + first + (size_t)y * 5120u + x * 4u, 0) ==
                  UINT32_C(0x001247ac) + x * 13u + y * 103u + (uint32_t)frame_id);
    for (size_t offset = end; offset < m->sizes[slot]; ++offset)
        CHECK(m->frames[slot][offset] == 0x7a);
}

struct frame_observation {
    uint64_t descriptor_hash, request_hash, register_hash;
    unsigned ioctl_calls, register_reads, register_writes, submissions;
    unsigned raw_headers, raw_data, raw_fences;
};

static struct frame_observation baseline_success[5];
static unsigned success_case;

static void compare_batch_observations(const struct frame_model *m)
{
    CHECK(success_case < sizeof baseline_success / sizeof baseline_success[0]);
    const struct frame_observation observed = {
        m->descriptor_hash, m->peer.request_hash, m->register_hash, m->ioctl_calls, m->register_reads,
        m->register_writes, m->peer.submits, m->raw_headers, m->raw_data, m->raw_fences
    };
    if (!batch_mode) {
        baseline_success[success_case] = observed;
        CHECK(!m->batch_submits && !m->status_pairs);
    } else {
        const struct frame_observation *baseline = &baseline_success[success_case];

        CHECK(observed.descriptor_hash == baseline->descriptor_hash);
        CHECK(observed.request_hash == baseline->request_hash);
        CHECK(observed.register_hash == baseline->register_hash);
        CHECK(observed.register_reads == baseline->register_reads);
        CHECK(observed.register_writes == baseline->register_writes);
        CHECK(observed.submissions == baseline->submissions);
        CHECK(observed.raw_headers == baseline->raw_headers);
        CHECK(observed.raw_data == baseline->raw_data);
        CHECK(observed.raw_fences == baseline->raw_fences);
        CHECK(m->batch_submits && m->status_pairs);
        CHECK(observed.ioctl_calls < baseline->ioctl_calls / 2u);
        printf("Batched v4 case%u: ioctl calls %u -> %u; identical ordered register, descriptor and request hashes\n",
               success_case, baseline->ioctl_calls, observed.ioctl_calls);
    }
    ++success_case;
}

static void frame_success(enum frame_defect defect, unsigned height, unsigned content_y)
{
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;
    const unsigned slots[] = {0, 0, 1};
    unsigned char *source = calloc(1, IW * IH * 4u);

    CHECK(m && source);
    printf("case defect=%u\n", (unsigned)defect); fflush(stdout);
    m->defect = defect;
    CHECK(!frame_create(m, &client, height, content_y));
    for (unsigned i = 0; i < 3; ++i) {
        struct taau_present_buffer buffer;

        CHECK(!taau_live_present_buffer(client, slots[i], &buffer));
        CHECK(buffer.fd == 100 + (int)slots[i] && buffer.map == m->frames[slots[i]]);
        CHECK(buffer.width == OW && buffer.height == height && buffer.stride == 5120u);
        CHECK(buffer.content_y == content_y);
        CHECK(!taau_live_process_present(client, source, IW * 4u, slots[i], i + 1u));
        verify_surface(m, slots[i], i + 1u);
        CHECK(m->ends == i + 1u && !m->active);
        CHECK(m->raw_commands == (i + 1u) * 1226u);
        CHECK(m->range_commands == (TAAU_MAILBOX_VERSION == 5u ? (i + 1u) * 59u : 0u));
        CHECK(m->raw_fences == m->raw_commands);
        CHECK(m->raw_data == (i + 1u) * (content_y % 4u ? 2107u : 2106u));
    }
    CHECK(m->begins == 3 && !m->end_errors && !m->peer.abort);
    const unsigned submits = m->peer.submits;
    CHECK(taau_live_process_present(client, source, IW * 4u, 0, 3) == -1 && errno == EINVAL);
    CHECK(m->peer.submits == submits);
    taau_live_destroy(client);
    CHECK(m->peer.quiesce == 1 && !m->peer.abort && m->peer.closes == 1);
    for (unsigned slot = 0; slot < 2; ++slot)
        CHECK(m->frame_closes[slot] == 1 && m->frame_unmaps[slot] == 1);
    compare_batch_observations(m);
    free(source);
    frame_model_destroy(m);
}

static void direct_frame_failure(enum frame_defect defect, int expected_error)
{
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;
    unsigned char *source = calloc(1, IW * IH * 4u);

    CHECK(m && source);
    printf("case defect=%u\n", (unsigned)defect); fflush(stdout);
    m->defect = defect;
    CHECK(!frame_create(m, &client, 744, 24));
    if (defect == FRAME_RAW_PAUSE_BACKWARD)
        m->peer.now = INT64_C(1000000);
    CHECK(taau_live_process_present(client, source, IW * 4u, 0, 1) == -1);
    CHECK(errno == expected_error);
    CHECK(!m->ends && m->peer.abort == 1);
    if (defect == FRAME_STALE_HEADER || defect == FRAME_BEGIN_FAIL)
        CHECK(!m->raw_data);
    if (defect >= FRAME_RAW_PAUSE_EINTR) {
        CHECK(m->raw_commands == 1u && m->raw_headers == 1u);
        CHECK(m->raw_pause_calls == 1u && !m->raw_data && !m->raw_fences);
    }
    const unsigned submitted = m->peer.submits, data = m->raw_data;
    CHECK(taau_live_process_present(client, source, IW * 4u, 1, 2) == -1);
    CHECK(m->peer.submits == submitted && m->raw_data == data);
    unsigned char *destination = malloc(OW * OH * 4u);
    CHECK(destination);
    memset(destination, 0x39, OW * OH * 4u);
    CHECK(taau_live_process(client, source, IW * 4u, destination, OW * 4u, 2) == -1);
    for (size_t i = 0; i < OW * OH * 4u; ++i)
        CHECK(destination[i] == 0x39);
    free(destination);
    taau_live_destroy(client);
    CHECK(m->peer.abort == 1 && !m->peer.quiesce && !m->peer.closes);
    for (unsigned slot = 0; slot < 2; ++slot)
        CHECK(m->frame_closes[slot] == 1 && m->frame_unmaps[slot] == 1);
    free(source);
    frame_model_destroy(m);
}

static void export_failure(enum frame_defect defect)
{
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;

    CHECK(m);
    m->defect = defect;
    CHECK(frame_create(m, &client, 744, 24) == -1 && !client);
    CHECK(!m->ends && !m->raw_data);
    for (unsigned slot = 0; slot < 2; ++slot)
        if (m->frames[slot])
            CHECK(m->frame_closes[slot] == 1);
    frame_model_destroy(m);
}

static void capability_failure(enum caps_defect defect, int expected_error)
{
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;

    CHECK(m && batch_mode);
    m->caps_defect = defect;
    CHECK(frame_create(m, &client, 744, 24) == -1 && !client);
    CHECK(errno == expected_error);
    CHECK(!m->register_reads && !m->register_writes && !m->peer.submits);
    CHECK(!m->batch_submits && !m->status_pairs && !m->exports);
    frame_model_destroy(m);
}

static void profiled_counter_deltas(void)
{
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;
    unsigned char *source = calloc(1, IW * IH * 4u);

    CHECK(m && source);
    CHECK(!setenv("GROAD_TANG_PROFILE", "1", 1));
    CHECK(!frame_create(m, &client, 720, 0));
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));
    for (unsigned frame = 1; frame <= 2; ++frame) {
        const unsigned before_ioctls = m->ioctl_calls;
        const unsigned before_submits = m->batch_submits;
        const unsigned before_pairs = m->status_pairs;
        const unsigned before_flushes = m->batch_flushes;
        const unsigned before_reads = m->register_reads;
        const unsigned before_writes = m->register_writes;
        FILE *capture = tmpfile();
        const int saved = dup(STDERR_FILENO);

        CHECK(capture && saved >= 0);
        CHECK(!fflush(stderr));
        CHECK(dup2(fileno(capture), STDERR_FILENO) >= 0);
        const int result = taau_live_process_present(client, source, IW * 4u, 0, frame);
        CHECK(dup2(saved, STDERR_FILENO) >= 0);
        CHECK(!close(saved));
        CHECK(!result);
        CHECK(!fseek(capture, 0, SEEK_END));
        const long bytes = ftell(capture);
        CHECK(bytes > 0 && bytes < 16384);
        char *log = calloc(1, (size_t)bytes + 1u);
        CHECK(log && !fseek(capture, 0, SEEK_SET));
        CHECK(fread(log, 1, (size_t)bytes, capture) == (size_t)bytes);
        CHECK(!fclose(capture));
        const char *counters = strstr(log, "\"dma_io\":{");
        uint64_t ioctls, submits, pairs, reads, writes;

        CHECK(counters && !strstr(counters + 1, "\"dma_io\":{"));
        CHECK(sscanf(counters, "\"dma_io\":{\"ioctls\":%" SCNu64
            ",\"descriptor_submits\":%" SCNu64 ",\"status_pairs\":%" SCNu64
            ",\"legacy_bar_reads\":%" SCNu64 ",\"legacy_bar_writes\":%" SCNu64,
            &ioctls, &submits, &pairs, &reads, &writes) == 5);
        CHECK(ioctls == m->ioctl_calls - before_ioctls);
        CHECK(submits == m->batch_submits - before_submits);
        CHECK(pairs == m->status_pairs - before_pairs);
        CHECK(reads == m->register_reads - before_reads - pairs * 2u -
            (m->batch_flushes - before_flushes));
        CHECK(writes == m->register_writes - before_writes - submits * 4u);
        verify_surface(m, 0, frame);
        free(log);
    }
    taau_live_destroy(client);
    CHECK(!m->peer.abort && m->peer.quiesce == 1);
    free(source);
    frame_model_destroy(m);
}

static void timed_raw_read_readiness(void)
{
    /* Inject a100us readiness delay with1us per fresh header DMA and20us
     * per pacing callback. These clocks count protocol attempts only and
     * make no claim about physical DDR/PCIe latency or FPGA performance.
     */
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;
    unsigned char *source = calloc(1, IW * IH * 4u);

    CHECK(m && source);
    m->raw_ready_delay_ns = 100000;
    m->raw_transfer_ns = 1000;
    m->peer.pause_step_ns = 20000;
    CHECK(!frame_create(m, &client, 720, 0));
    const unsigned h2c_before = m->peer.submits;
    CHECK(!taau_live_process_present(client, source, IW * 4u, 0, 1));
    CHECK(m->raw_commands == 1226u && m->raw_headers == 1226u * 6u);
    CHECK(m->raw_pause_calls == 1226u * 5u);
    CHECK(m->raw_data == 2106u && m->raw_fences == 1226u);
    CHECK(m->peer.submits - h2c_before == (TAAU_MAILBOX_VERSION == 5u ? 382u : 1549u));
    unsigned old_polls = 0;
    int64_t old_time = 0;
    do {
        old_time += 1000;
        ++old_polls;
        if (old_time >= 100000) break;
        if (old_polls > 1u) old_time += 20000;
    } while (old_polls < 30000u);
    CHECK(old_polls == 7u && 6u < old_polls);
    verify_surface(m, 0, 1);
    taau_live_destroy(client);
    CHECK(!m->peer.abort && m->peer.quiesce == 1);
    printf("Timed RAW_READ peer: %u commands, %u fresh header polls; prior one-hot policy %u polls. Software scheduling model only.\n",
           m->raw_commands, m->raw_headers, m->raw_commands * old_polls);
    free(source);
    frame_model_destroy(m);
}

static void range_metadata_failures(void)
{
    if (TAAU_MAILBOX_VERSION != 5u) return;
    for (unsigned mutation = 1; mutation <= 5; ++mutation) {
        struct frame_model *m = calloc(1, sizeof(*m));
        struct taau_live *client = NULL;
        unsigned char *source = calloc(1, IW * IH * 4u);

        CHECK(m && source);
        m->range_mutation = mutation;
        CHECK(!frame_create(m, &client, 720, 0));
        CHECK(taau_live_process_present(client, source, IW * 4u, 0, 1) == -1 && errno == EPROTO);
        CHECK(m->range_commands == 1u && m->raw_commands == 2u);
        CHECK(m->raw_data == 1u && m->raw_fences == 1u && m->covered == 3008u);
        CHECK(!m->ends && m->peer.abort == 1u);
        const unsigned submissions = m->peer.submits;
        CHECK(taau_live_process_present(client, source, IW * 4u, 1, 2) == -1);
        CHECK(m->peer.submits == submissions && m->raw_data == 1u);
        taau_live_destroy(client);
        CHECK(m->peer.abort == 1u && !m->peer.quiesce);
        free(source);
        frame_model_destroy(m);
    }
    struct frame_model *m = calloc(1, sizeof(*m));
    struct taau_live *client = NULL;

    CHECK(m);
    m->range_mutation = 9;
    CHECK(frame_create(m, &client, 720, 0) == -1 && !client && errno == EPROTO);
    CHECK(m->peer.submits == 1u && !m->peer.writes && !m->range_commands);
    frame_model_destroy(m);
}

int main(void)
{
    for (unsigned mode = 0; mode < 2; ++mode) {
        batch_mode = mode != 0;
        success_case = 0;
        frame_success(FRAME_OK, 720, 0);
        frame_success(FRAME_OK, 768, 48);
        frame_success(FRAME_OK, 721, 1);
        frame_success(FRAME_DELAY_HEADER, 744, 24);
        frame_success(FRAME_DELAY_FENCE, 744, 24);
        direct_frame_failure(FRAME_BEGIN_FAIL, EBUSY);
        direct_frame_failure(FRAME_END_FAIL, EIO);
        direct_frame_failure(FRAME_BAD_PIXEL_CRC, EILSEQ);
        direct_frame_failure(FRAME_STALE_HEADER, EPROTO);
        direct_frame_failure(FRAME_STALE_FENCE, ETIMEDOUT);
        direct_frame_failure(FRAME_IDENTICAL_STALE_FENCE, ETIMEDOUT);
        direct_frame_failure(FRAME_PARTIAL_DMA, EILSEQ);
        direct_frame_failure(FRAME_DOORBELL_EINTR, EINTR);
        direct_frame_failure(FRAME_PARTIAL_SECOND_DATA, EILSEQ);
        direct_frame_failure(FRAME_SECOND_DOORBELL_EINTR, EINTR);
        direct_frame_failure(FRAME_RESET_DURING_SECOND_DATA, EIO);
        export_failure(FRAME_EXPORT_FAIL);
        export_failure(FRAME_EXPORT_BAD_LAYOUT);
        export_failure(FRAME_UNSUPPORTED_CAPABILITY);
        profiled_counter_deltas();
        timed_raw_read_readiness();
        direct_frame_failure(FRAME_RAW_PAUSE_EINTR, EINTR);
        direct_frame_failure(FRAME_RAW_PAUSE_DEADLINE, ETIMEDOUT);
        direct_frame_failure(FRAME_RAW_PAUSE_BACKWARD, EIO);
        direct_frame_failure(FRAME_RAW_PAUSE_CLOCK_FAILURE, EIO);
        range_metadata_failures();
    }
    capability_failure(CAPS_ERROR, EIO);
    capability_failure(CAPS_BAD_VERSION, EPROTO);
    capability_failure(CAPS_BAD_RESERVED, EPROTO);
    capability_failure(CAPS_BAD_MAX_BYTES, EPROTO);
    direct_frame_failure(FRAME_BATCH_PARTIAL_SETUP, EIO);
    direct_frame_failure(FRAME_BATCH_UNSUPPORTED, ENOTTY);
    direct_frame_failure(FRAME_BATCH_STATUS_ERROR, EIO);
    direct_frame_failure(FRAME_BATCH_STATUS_ALL_ONES, EIO);
    printf("DMA-BUF v%u semantic peer PASS, checks=%u; frame maps stayed CPU-read-only\n",
           TAAU_MAILBOX_VERSION, checks);
    return 0;
}
