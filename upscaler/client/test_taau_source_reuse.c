/* Actual private client with the retained independent DDR protocol peer. */
#ifndef EXPECT_GREEDY_NATIVE_UPLOAD
#define EXPECT_GREEDY_NATIVE_UPLOAD 0
#endif
#include ROW_REUSE_SOURCE
#define main retained_protocol_main
#include "source_reuse_peer.c"
#undef main
#define ROW_MAX_CHUNKS (IW * IH * 4u / 32u)

struct row_peer {
    struct peer base;
    struct taau_live *client;
    unsigned char *caller, *reference, *packed, *previous;
    bool previous_valid, mutate_first_write, mutated;
    unsigned writes_this_frame, fail_write, guard_bytes;
    uint32_t offsets[ROW_MAX_CHUNKS], lengths[ROW_MAX_CHUNKS];
};

static int row_ioctl(void *opaque, int fd, unsigned long operation, void *argument)
{
    struct row_peer *peer = opaque;
    if (operation == TAAU_TRANSPORT_XFER) {
        const struct taau_transport_xfer *transfer = argument;
        if (transfer->direction == TAAU_TRANSPORT_H2C) {
            CHECK(peer->client && !peer->client->source_valid);
            CHECK(peer->writes_this_frame < ROW_MAX_CHUNKS);
            peer->offsets[peer->writes_this_frame] = transfer->ddr_offset;
            peer->lengths[peer->writes_this_frame] = transfer->bytes;
            ++peer->writes_this_frame;
            /* Every row has already been packed, including rows belonging
             * to transfers which have not yet reached this callback. */
            CHECK(!memcmp(peer->client->source, peer->packed,
                          peer->client->regions[6].capacity));
            if (peer->mutate_first_write && !peer->mutated) {
                for (uint32_t y = 0; y < IH; ++y)
                    memset(peer->caller + (size_t)y * peer->base.expected_stride,
                           0x31, (size_t)IW * 4u);
                peer->mutated = true;
            }
        } else if (peer->client) {
            for (unsigned region = 0; region < LIVE_REGION_COUNT; ++region)
                for (unsigned side = 0; side < 2; ++side) {
                    const struct region *span = &peer->client->regions[region];
                    const uint32_t guard = side ? span->base + span->capacity : span->start;
                    if (transfer->ddr_offset >= guard &&
                        (uint64_t)transfer->ddr_offset + transfer->bytes <= guard + LIVE_GUARD_BYTES)
                        peer->guard_bytes += transfer->bytes;
                }
        }
    }
    const int result = peer_ioctl(&peer->base, fd, operation, argument);
    if (!result && operation == TAAU_TRANSPORT_XFER &&
        ((struct taau_transport_xfer *)argument)->direction == TAAU_TRANSPORT_H2C &&
        peer->writes_this_frame == peer->fail_write) {
        errno = EINTR;
        return -1;
    }
    return result;
}

static int row_clock(void *opaque, uint64_t *value)
{
    uint64_t *clock = opaque;
    *value = *clock;
    *clock += 100;
    return 0;
}

static void row_setup(struct row_peer *peer, uint32_t limit, bool page_cuts)
{
    memset(peer, 0, sizeof *peer);
    peer_init(&peer->base, CLEAN, IW, IH, OW, OH);
    peer->base.xfer_limit = limit;
    peer->base.packet_pages = !page_cuts;
    peer->base.sparse_source = true;
    const struct taau_live_io io = {peer, peer_open, peer_close, peer_stat, row_ioctl};
    const int result = page_cuts ?
        taau_live_create_with_io_limit(&peer->client, "/dev/taau-test", IW, IH, OW, OH, &io, limit) :
        taau_live_create_with_packet_io_limit(&peer->client, "/dev/taau-test", IW, IH, OW, OH, &io, limit);
    CHECK(!result && peer->client && !peer->client->source_valid);
    peer->base.source_base = peer->client->regions[6].base;
    peer->caller = source(&peer->base, false);
    const size_t bytes = peer->base.expected_stride * IH;
    peer->reference = malloc(bytes);
    peer->packed = malloc(peer->client->regions[6].capacity);
    peer->previous = malloc(peer->client->regions[6].capacity);
    CHECK(peer->reference && peer->packed && peer->previous);
    peer->base.expected = peer->reference;
}

static void row_destroy(struct row_peer *peer)
{
    taau_live_destroy(peer->client);
    free(peer->base.source_allocation);
    free(peer->base.memory);
    free(peer->reference);
    free(peer->packed);
    free(peer->previous);
}

static void pack_reference(struct row_peer *peer)
{
    const struct region *source = &peer->client->regions[6];
    memcpy(peer->reference, peer->caller, peer->base.expected_stride * IH);
    memset(peer->packed, 0, source->capacity);
    for (uint32_t y = 0; y < IH; ++y)
        memcpy(peer->packed + (size_t)y * source->stride,
               peer->reference + (size_t)y * peer->base.expected_stride, (size_t)IW * 4u);
}

static unsigned expected_upload(struct row_peer *peer, uint32_t *offsets,
                                uint32_t *lengths, uint64_t *sent_bytes,
                                unsigned *all_chunks)
{
    const struct region *source = &peer->client->regions[6];
    unsigned sent = 0;
    *sent_bytes = 0;
    *all_chunks = 0;
    if (EXPECT_GREEDY_NATIVE_UPLOAD && peer->previous_valid &&
        peer->base.packet_pages && peer->base.xfer_limit == 3008u) {
        uint32_t dirty[ROW_MAX_CHUNKS];
        unsigned dirty_count = 0;
        /* Independent bytewise oracle first records each changed block.
         * Group indices with a 3008-byte reach, without the production bitmap. */
        for (uint32_t byte = 0; byte < source->capacity; ++byte) {
            if (peer->previous[byte] != peer->packed[byte]) {
                const uint32_t block = byte & ~UINT32_C(31);
                if (!dirty_count || dirty[dirty_count - 1u] != block)
                    dirty[dirty_count++] = block;
            }
        }
        *all_chunks = (source->capacity + 3007u) / 3008u;
        for (unsigned index = 0; index < dirty_count;) {
            const uint32_t begin = dirty[index];
            unsigned next = index + 1u;
            while (next < dirty_count && dirty[next] - begin < 3008u) ++next;
            const uint32_t bytes = dirty[next - 1u] + 32u - begin;
            offsets[sent] = source->base + begin;
            lengths[sent++] = bytes;
            *sent_bytes += bytes;
            index = next;
        }
        return sent;
    }
    for (uint32_t offset = 0; offset < source->capacity;) {
        const uint32_t address = source->base + offset;
        uint32_t bytes = source->capacity - offset;
        if (bytes > peer->base.xfer_limit) bytes = peer->base.xfer_limit;
        if (!peer->base.packet_pages && bytes > 4096u - (address & 4095u))
            bytes = 4096u - (address & 4095u);
        /* The independent oracle compares individual old/new bytes, then
         * rounds its first and last mismatch out to legal 32B boundaries. */
        uint32_t first = 0, end = bytes;
        if (peer->previous_valid) {
            while (first < bytes && peer->previous[offset + first] == peer->packed[offset + first])
                ++first;
            if (first < bytes) {
                while (end > first && peer->previous[offset + end - 1u] == peer->packed[offset + end - 1u])
                    --end;
                first &= ~UINT32_C(31);
                end = (end + 31u) & ~UINT32_C(31);
            } else end = first;
        }
        if (end > first) {
            offsets[sent] = address + first;
            lengths[sent++] = end - first;
            *sent_bytes += end - first;
        }
        ++*all_chunks;
        offset += bytes;
    }
    return sent;
}

static unsigned row_frame(struct row_peer *peer, uint64_t frame_id)
{
    uint32_t offsets[ROW_MAX_CHUNKS], lengths[ROW_MAX_CHUNKS];
    uint64_t sent_bytes, clock = 100;
    unsigned total;
    pack_reference(peer);
    const unsigned expected = expected_upload(peer, offsets, lengths, &sent_bytes, &total);
    peer->writes_this_frame = peer->guard_bytes = 0;
    peer->mutated = false;
    taau_live_set_profile_clock_for_test(peer->client, row_clock, &clock);
    struct frame_measure profile = {.client = peer->client, .valid = true};
    const size_t output_bytes = (size_t)OW * OH * 4u;
    unsigned char *output = malloc(output_bytes);
    CHECK(output);
    memset(output, 0x6c, output_bytes);
    CHECK(!process_frame(peer->client, peer->caller, peer->base.expected_stride,
                         output, (size_t)OW * 4u, frame_id, &profile, -1));
    CHECK(peer->client->source_valid && !peer->client->fault);
    CHECK(peer->writes_this_frame == expected && peer->guard_bytes == 14u * LIVE_GUARD_BYTES);
    CHECK(profile.source_sent_chunks == expected);
    CHECK(profile.source_reused_chunks == total - expected);
    CHECK(profile.source_sent_bytes == sent_bytes);
    CHECK(profile.source_reused_bytes == peer->client->regions[6].capacity - sent_bytes);
    CHECK(profile.source_sent_chunks + profile.source_reused_chunks == total);
    CHECK(profile.source_sent_bytes + profile.source_reused_bytes == (uint64_t)IW * IH * 4u);
    for (unsigned i = 0; i < expected; ++i) {
        CHECK(peer->offsets[i] == offsets[i]);
        CHECK(peer->lengths[i] == lengths[i]);
    }
    CHECK(!memcmp(peer->client->source, peer->packed, peer->client->regions[6].capacity));
    CHECK(!memcmp(peer->base.memory + peer->base.source_base, peer->packed,
                  peer->client->regions[6].capacity));
    for (uint32_t y = 0; y < OH; ++y)
        for (uint32_t x = 0; x < OW; ++x)
            CHECK(word(output + ((size_t)y * OW + x) * 4u) == output_word(&peer->base, x, y));
    memcpy(peer->previous, peer->packed, peer->client->regions[6].capacity);
    peer->previous_valid = true;
    free(output);
    return expected;
}

static void row_changes(uint32_t limit, bool page_cuts)
{
    struct row_peer peer;
    row_setup(&peer, limit, page_cuts);
    const unsigned full = row_frame(&peer, 1);
    CHECK(full > 0);
    if (limit == 3008u && !page_cuts) CHECK(full == 307u);
    CHECK(row_frame(&peer, 2) == 0);
    /* Changes to caller padding do not dirty visible input rows. */
    for (uint32_t y = 0; y < IH; ++y)
        memset(peer.caller + (size_t)y * peer.base.expected_stride + (size_t)IW * 4u,
               0x07, peer.base.expected_stride - (size_t)IW * 4u);
    CHECK(row_frame(&peer, 3) == 0);
    peer.caller[0] ^= 1u;
    CHECK(row_frame(&peer, 4) > 0);
    peer.caller[0] ^= 1u;
    CHECK(row_frame(&peer, 5) > 0); /* A -> B -> A restores the actual DDR input. */
    peer.caller[peer.base.expected_stride + 448u] ^= 1u;
    CHECK(row_frame(&peer, 6) > 0); /* Pixel at logical3008B chunk boundary. */
    peer.caller[(size_t)(IH - 1u) * peer.base.expected_stride + (size_t)IW * 4u - 1u] ^= 1u;
    CHECK(row_frame(&peer, 7) > 0);
    if (limit == 3008u && !page_cuts)
        CHECK(peer.lengths[peer.writes_this_frame - 1u] == 32u);
    for (uint32_t y = 0; y < IH; ++y)
        for (uint32_t x = 0; x < IW * 4u; ++x)
            peer.caller[(size_t)y * peer.base.expected_stride + x] ^= 0x55u;
    CHECK(row_frame(&peer, 8) == full);
    CHECK(row_frame(&peer, 9) == 0);
    row_destroy(&peer);
}

static void snapshot_before_io(void)
{
    struct row_peer peer;
    row_setup(&peer, 3008u, false);
    peer.mutate_first_write = true;
    CHECK(row_frame(&peer, 1) == 307u);
    CHECK(peer.mutated && memcmp(peer.caller, peer.reference, peer.base.expected_stride * IH));
    peer.mutate_first_write = false;
    CHECK(row_frame(&peer, 2) == 307u);
    row_destroy(&peer);
}

static void partial_failure_and_new_context(void)
{
    struct row_peer peer;
    row_setup(&peer, 3008u, false);
    CHECK(row_frame(&peer, 1) == 307u);
    peer.caller[0] ^= 1u;
    peer.caller[peer.base.expected_stride + 512u] ^= 1u;
    pack_reference(&peer);
    peer.writes_this_frame = 0;
    peer.fail_write = 2;
    unsigned char *output = malloc((size_t)OW * OH * 4u);
    CHECK(output);
    CHECK(taau_live_process(peer.client, peer.caller, peer.base.expected_stride,
                            output, (size_t)OW * 4u, 2) == -1 && errno == EINTR);
    CHECK(peer.writes_this_frame == 2 && !peer.client->source_valid);
    CHECK(peer.lengths[0] == 32u && peer.lengths[1] == 32u);
    CHECK(peer.base.executes == 1 && peer.base.releases == 1);
    const unsigned calls = peer.base.calls;
    CHECK(taau_live_process(peer.client, peer.caller, peer.base.expected_stride,
                            output, (size_t)OW * 4u, 3) == -1 && errno == EINTR);
    CHECK(peer.base.calls == calls && !peer.client->source_valid);
    free(output);
    row_destroy(&peer);
    row_setup(&peer, 3008u, false);
    CHECK(row_frame(&peer, 1) == 307u);
    row_destroy(&peer);
}

static void late_failures(void)
{
    const enum injection failures[] = {EXEC_EINTR, EXEC_METADATA, DDR_GUARD,
                                      DOWNLOAD_EINTR, RELEASE_EINTR};
    const int errors[] = {EINTR, EPROTO, EILSEQ, EINTR, EINTR};
    for (size_t i = 0; i < sizeof failures / sizeof failures[0]; ++i) {
        struct row_peer peer;
        row_setup(&peer, 3008u, false);
        CHECK(row_frame(&peer, 1) == 307u && peer.client->source_valid);
        peer.writes_this_frame = 0;
        peer.base.injection = failures[i];
        pack_reference(&peer);
        const size_t count = (size_t)OW * OH * 4u;
        unsigned char *output = malloc(count);
        CHECK(output);
        memset(output, 0x73, count);
        CHECK(taau_live_process(peer.client, peer.caller, peer.base.expected_stride,
                                output, (size_t)OW * 4u, 2) == -1);
        CHECK(errno == errors[i] && !peer.client->source_valid && peer.client->fault);
        CHECK(peer.writes_this_frame == 0);
        const unsigned calls = peer.base.calls;
        CHECK(taau_live_process(peer.client, peer.caller, peer.base.expected_stride,
                                output, (size_t)OW * 4u, 3) == -1);
        CHECK(errno == errors[i] && peer.base.calls == calls && !peer.client->source_valid);
        for (size_t byte = 0; byte < count; ++byte) CHECK(output[byte] == 0x73);
        free(output);
        row_destroy(&peer);
    }
}

static void flip_packed_byte(struct row_peer *peer, uint32_t offset)
{
    CHECK(offset < (uint32_t)IW * IH * 4u);
    const uint32_t row = offset / (IW * 4u);
    const uint32_t byte = offset % (IW * 4u);
    peer->caller[(size_t)row * peer->base.expected_stride + byte] ^= 1u;
}

static void precise_subranges(bool page_cuts)
{
    struct row_peer peer;
    row_setup(&peer, page_cuts ? 1024u : 3008u, page_cuts);
    const unsigned full = row_frame(&peer, 1);
    CHECK(full >= 307u);
    const uint32_t base = peer.client->regions[6].base;
    flip_packed_byte(&peer, 0);
    CHECK(row_frame(&peer, 2) == 1u);
    CHECK(peer.offsets[0] == base && peer.lengths[0] == 32u);
    flip_packed_byte(&peer, 0);
    CHECK(row_frame(&peer, 3) == 1u);
    CHECK(peer.offsets[0] == base && peer.lengths[0] == 32u);
    if (!page_cuts) {
        flip_packed_byte(&peer, 3007u);
        flip_packed_byte(&peer, 3008u);
        CHECK(row_frame(&peer, 4) == (EXPECT_GREEDY_NATIVE_UPLOAD ? 1u : 2u));
        CHECK(peer.offsets[0] == base + 2976u &&
              peer.lengths[0] == (EXPECT_GREEDY_NATIVE_UPLOAD ? 64u : 32u));
        if (!EXPECT_GREEDY_NATIVE_UPLOAD)
            CHECK(peer.offsets[1] == base + 3008u && peer.lengths[1] == 32u);
        flip_packed_byte(&peer, 3007u);
        flip_packed_byte(&peer, 3008u);
        CHECK(row_frame(&peer, 5) == (EXPECT_GREEDY_NATIVE_UPLOAD ? 1u : 2u));
        flip_packed_byte(&peer, 6080u);
        flip_packed_byte(&peer, 7516u);
        CHECK(row_frame(&peer, 6) == 1u);
        CHECK(peer.offsets[0] == base + 6080u && peer.lengths[0] == 1440u);
        flip_packed_byte(&peer, 6080u);
        flip_packed_byte(&peer, 7516u);
        CHECK(row_frame(&peer, 7) == 1u);
    } else {
        const uint32_t boundary = 4096u - (base & 4095u);
        flip_packed_byte(&peer, boundary - 1u);
        flip_packed_byte(&peer, boundary);
        CHECK(row_frame(&peer, 4) == 2u);
        CHECK(peer.offsets[0] == base + boundary - 32u && peer.lengths[0] == 32u);
        CHECK(peer.offsets[1] == base + boundary && peer.lengths[1] == 32u);
        flip_packed_byte(&peer, boundary - 1u);
        flip_packed_byte(&peer, boundary);
        CHECK(row_frame(&peer, 5) == 2u);
        CHECK(row_frame(&peer, 6) == 0u);
        CHECK(row_frame(&peer, 7) == 0u);
    }
    flip_packed_byte(&peer, IW * IH * 4u - 1u);
    CHECK(row_frame(&peer, 8) == 1u);
    CHECK(peer.offsets[0] == base + IW * IH * 4u - 32u && peer.lengths[0] == 32u);
    CHECK(row_frame(&peer, 9) == 0u);
    row_destroy(&peer);
}

static void greedy_boundaries(void)
{
    struct row_peer peer;
    row_setup(&peer, 3008u, false);
    CHECK(row_frame(&peer, 1) == 307u);
    const uint32_t pairs[][2] = {
        {0u, 2976u}, {0u, 3008u}, {32u, 3008u}, {32u, 3040u},
        {3007u, 3008u}, {4095u, 4096u}, {65535u, 65536u},
        {IW * IH * 4u - 3008u, IW * IH * 4u - 1u}
    };
    uint64_t id = 2;
    for (size_t i = 0; i < sizeof pairs / sizeof pairs[0]; ++i) {
        flip_packed_byte(&peer, pairs[i][0]);
        flip_packed_byte(&peer, pairs[i][1]);
        const unsigned count = row_frame(&peer, id++);
        CHECK(count == ((pairs[i][1] & ~UINT32_C(31)) -
                        (pairs[i][0] & ~UINT32_C(31)) < 3008u ? 1u : 2u));
        flip_packed_byte(&peer, pairs[i][0]);
        flip_packed_byte(&peer, pairs[i][1]);
        CHECK(row_frame(&peer, id++) == count);
    }
    CHECK(row_frame(&peer, id) == 0u);
    row_destroy(&peer);
}

int main(void)
{
    CHECK(!unsetenv("GROAD_TANG_PROFILE"));
    CHECK(!unsetenv("GROAD_TANG_HW_PROFILE"));
    CHECK(!retained_protocol_main());
    row_changes(32u, true);
    row_changes(64u, true);
    row_changes(3008u, false);
    row_changes(960u, true);
    row_changes(1024u, true);
    precise_subranges(false);
    precise_subranges(true);
    if (EXPECT_GREEDY_NATIVE_UPLOAD) greedy_boundaries();
    snapshot_before_io();
    partial_failure_and_new_context();
    late_failures();
    printf("{\"result\":\"pass\",\"checks\":%u,\"native_upload_policy\":\"%s\","
           "\"hardware_executed\":false}\n", checks,
           EXPECT_GREEDY_NATIVE_UPLOAD ? "greedy" : "fixed");
    return 0;
}
