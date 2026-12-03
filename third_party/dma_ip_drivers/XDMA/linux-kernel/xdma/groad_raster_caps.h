/* SPDX-License-Identifier: GPL-2.0 */
#ifndef GROAD_RASTER_CAPS_H
#define GROAD_RASTER_CAPS_H

#include <linux/types.h>

#define GROAD_REG_DIAGNOSTIC_CAPS 0x528u
#define GROAD_DIAGNOSTIC_CAP_FRAGMENT_PROBE 1u
#define GROAD_DIAGNOSTIC_CAP_GEOMETRY_TRACE 2u
#define GROAD_DIAGNOSTIC_CAP_PIXEL_INPUTS 4u
#define GROAD_REG_PIXEL_INPUTS 0x5c0u
#define GROAD_REG_CLOCK_INFO 0x080u
#define GROAD_CLOCK_INFO_MAGIC 0x434c4b31u

/* Native targets separate raster resolution from the desktop window size.
 * Older images retain their existing pixel-doubled command contract. */
#define GROAD_NATIVE_TARGET_STABLE_VERSION 0x000e0098u
#define GROAD_NATIVE_TARGET_FURY_VERSION 0x000f00a0u
#define GROAD_NATIVE_TARGET_WIDTH 1600u
#define GROAD_NATIVE_TARGET_HEIGHT 900u

static inline int groad_has_native_render_target(__u32 version)
{
	return ((version >> 16) == 0x000eu &&
		version >= GROAD_NATIVE_TARGET_STABLE_VERSION) ||
		((version >> 16) == 0x000fu &&
		 version >= GROAD_NATIVE_TARGET_FURY_VERSION);
}

static inline int groad_render_target_valid(__u32 version, __u32 width,
					  __u32 height, __u32 stride)
{
	int native = groad_has_native_render_target(version);
	int half = !native &&
		((version >> 16) == 0x000eu || (version >> 16) == 0x000fu) &&
		(version & 0xffffu) >= 0x008au;
	__u32 max_width = native ? GROAD_NATIVE_TARGET_WIDTH :
		(version >= 0x000e0075u ? 1280u : 1024u);
	__u32 max_height = native ? GROAD_NATIVE_TARGET_HEIGHT :
		(version >= 0x000e0075u ? 720u : 512u);

	return ((version >> 16) == 0x000eu || (version >> 16) == 0x000fu) &&
		width && height && width <= max_width && height <= max_height &&
		!(width & (half ? 31u : 15u)) && (native || !(height & 15u)) &&
		stride >= width * 4u && stride <= max_width * 4u &&
		!(stride & 63u);
}

static inline int groad_has_clock_info(__u32 version)
{
	return ((version >> 16) == 0x000fu && version >= 0x000f009bu) ||
		((version >> 16) == 0x000eu && version >= 0x000e0095u);
}

/* CLK1 contains GPU Hz, TMU Hz, architecture (0/1), magic. */
static inline int groad_clock_info_valid(__u32 version, const __u32 *info)
{
	return groad_has_clock_info(version) &&
		info[0] > 0 && info[0] <= 1000000000u &&
		info[1] > 0 && info[1] <= 1000000000u &&
		info[2] == ((version >> 16) == 0x000fu) &&
		info[3] == GROAD_CLOCK_INFO_MAGIC;
}

static inline int groad_has_diagnostic_caps_register(__u32 version)
{
	/* Older no-debug images return zero for the entire probe bank. */
	if ((version >> 16) == 0x000fu)
		return version >= 0x000f0096u;
	if ((version >> 16) == 0x000eu)
		return version >= 0x000e0091u;
	return 0;
}

static inline int groad_fragment_probe_available(__u32 version, __u32 caps)
{
	return groad_has_diagnostic_caps_register(version) &&
		(caps & GROAD_DIAGNOSTIC_CAP_FRAGMENT_PROBE);
}

static inline int groad_has_geometry_trace_caps(__u32 version)
{
	return ((version >> 16) == 0x000fu && version >= 0x000f009du) ||
		((version >> 16) == 0x000eu && version >= 0x000e0097u);
}

static inline int groad_geometry_trace_available(__u32 version, __u32 caps)
{
	if (groad_has_geometry_trace_caps(version))
		return !!(caps & GROAD_DIAGNOSTIC_CAP_GEOMETRY_TRACE);
	/* Earlier firmware had no geometry capability bit. */
	return ((version >> 16) == 0x000fu && version >= 0x000f0094u) ||
		((version >> 16) == 0x000eu && version >= 0x000e008fu);
}

#endif
