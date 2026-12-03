/* Test transport. Record production UMD inputs and, on the second pass,
 * feed the simulated KU5P colors back to the ordinary GL1 draw path. */
#include "groad_umd.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

int __wrap_groad_context_light_vertex(struct groad_context *ctx,
                                      const uint32_t words[GROAD_LIGHT_PACKET_WORDS],
                                      uint32_t *argb)
{
    static FILE *packets, *colors;
    (void)ctx;
    if (!packets) {
        packets = fopen(getenv("GL1_RTL_PACKETS"), "wx");
        if (!packets)
            abort();
        if (getenv("GL1_RTL_COLORS")) {
            colors = fopen(getenv("GL1_RTL_COLORS"), "r");
            if (!colors)
                abort();
        }
    }
    for (unsigned i = 0; i < GROAD_LIGHT_PACKET_WORDS; ++i)
        if (fprintf(packets, "%08" PRIx32 "%c", words[i],
                    i + 1 == GROAD_LIGHT_PACKET_WORDS ? '\n' : ' ') < 0)
            abort();
    if (colors) {
        if (fscanf(colors, "%" SCNx32, argb) != 1)
            abort();
    } else {
        *argb = 0;
    }
    return 0;
}
