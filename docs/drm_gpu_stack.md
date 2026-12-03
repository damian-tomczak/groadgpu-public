# GROAD DRM GPU stack

## Scope

This is the first complete GPU-like render/present vertical slice for the KU5P
design. Applications use a render-only DRM device, GEM buffer objects, command
submission, fences, PRIME DMA-BUF export, and Wayland presentation. Raw XDMA
character devices are not part of the application ABI.

It is intentionally a render driver, not a display driver. The laptop/desktop
GPU remains the KMS device and Wayland compositor; GROAD supplies rendered
DMA-BUFs.

## Layers

```text
Quake, lighting demo or Piglit case
  -> libgroadgl1.so.1 (OpenGL 1.x adapter)
  -> libgroadumd.so.1 (GROAD fixed-pipeline API)
  -> include/uapi/drm/groad_drm.h
  -> /dev/dri/renderD*
  -> groad_drm.c in groadgpu_ku5p.ko
  -> dedicated user BAR AXI-Lite interconnect
       -> board diagnostics (BAR offset 0x00000)
       -> raster doorbell/status (BAR offset 0x10000)
  -> KMD VRAM manager + XDMA H2C0 copy engine
  -> command/vertex/index/texture resources in local DDR4 VRAM
  -> FPGA command processor, geometry front-end and tiled rasterizer
  -> private local DDR4 framebuffer -> local scanout VRAM allocation
  -> KMD-owned XDMA C2H0 transfer -> host GEM memory
  -> PRIME DMA-BUF -> Wayland
```

## Userspace ABI

The UAPI exposes:

- `GET_PARAM` for UAPI version, raster ABI, capabilities, dimensions, and VRAM
  capacity;
- `GEM_CREATE` and `GEM_INFO` for role-specific BO allocation and mmap;
- `GEM_CPU_PREP` and `GEM_CPU_FINI` for CPU/GPU ownership transitions and
  residency invalidation;
- PRIME handle-to-fd export through standard DRM ioctls;
- per-file contexts with `CTX_CREATE` and `CTX_DESTROY`;
- relocatable `EXEC` with command, vertex, index, texture descriptor, texture,
  target, and optional diagnostic geometry-trace BO handles;
- opt-in `JOB_STATS`, keyed by context and the opaque `EXEC.user_cookie`, with
  completed-job wall-clock timings for queue and dependency waits, H2C upload,
  FPGA execution, raster/present split, C2H presentation, and a per-job
  geometry arithmetic diagnostic snapshot; `EXEC` requests this work with
  `GROAD_EXEC_COLLECT_STATS`;
- explicit input/output syncobj points and implicit target-BO synchronization.

The command buffer contains resource offsets. KMD validates it and patches a
private copy with KMD-owned local DDR4 addresses. Host DMA addresses never
enter the FPGA command stream.

Raster ABI `0x000e006c` / command ABI `0x00010009` uses a model-space vertex
BO and a draw BO. Each 112-byte draw record carries its vertex range,
fixed-pipeline topology, Q16.16 MVP matrix, viewport, depth range, and packed
fragment state. KMD validates those ranges, state fields, and the resulting
triangle/index count before submission. The FPGA then performs
vertex transformation, six-plane homogeneous polygon clipping, perspective
division, viewport mapping, and assembly of triangles, quads, strips, fans,
and polygons. Generated intersection vertices carry interpolated UV and RGBA.
The raster setup stores planes for `u/w`, `v/w`, `1/w`, and color, so UV is
reconstructed perspective-correctly per pixel and RGBA is interpolated before
the fragment pipeline. CPU primitive expansion and CPU model-to-screen
transformation are not part of the FPGA application path.

Raster ABI `0x000e0077` reconstructs those UVs through a reciprocal pipeline
rather than serial U and V divisions. The four pixels of a quad enter in
consecutive cycles. A normalized seed ROM, two Newton-Raphson stages, parallel
U/V DSP products, and an exact final remainder correction preserve the former
fixed-point result while reducing covered-quad perspective latency from more
than 96 cycles to 47 cycles.

Raster ABI `0x000e0078` shares one tagged perspective pipeline between the four
active raster lanes. A round-robin arbiter accepts one complete quad every four
cycles, and an ordered tag FIFO routes each result back to its requesting lane.
The inactive historical untextured lane no longer synthesizes a local copy.
This preserves the exact arithmetic and lane-level parallel raster work while
reducing five reciprocal datapaths to one.

Raster ABI `0x000e0079` uses two tagged perspective clusters. Lanes 0/1 share
one reciprocal pipeline and lanes 2/3 share another, so the two pairs can
accept quads concurrently while still avoiding four lane-private datapaths.
The shared four-bank texture L2 grows from 32 KiB to 64 KiB. Two control beats
at `0x40ff05d0..0x40ff05e0` count accepted perspective and texture requests,
request backpressure, response wait, and setup-cache request/response wait.

Raster ABI `0x000e007a` assigns tile-list AXI IDs `4..7` to the four raster
lanes and adds a current-plus-look-ahead page queue per lane. Up to four linked
tile-list pages can therefore be outstanding, and each lane fetches its next
64-byte page while processing the current page. This is internal renderer
scheduling; command, DRM, and userspace ABIs are unchanged.

Raster ABI `0x000e007b` exposes two telemetry beats at
`0x40ff05f0..0x40ff0600`. DRM UAPI 1.16 appends the per-frame current-page
entry hits, next-page promotions, accepted requests, completed requests, and
aggregate lane wait cycles to job statistics. These values are snapshots
reset at frame start, so KMD does not apply monotonic-counter subtraction.

Raster ABI `0x000e007c` adds two-beat geometry transfers, a 1024-entry
post-transform vertex cache, and geometry phase/AXI telemetry at
`0x40ff0610..0x40ff0640`. DRM UAPI 1.17 appends those per-frame counters to
`JOB_STATS`. Raster ABI `0x000e007d` adds an ordered 8-entry pre-TMU quad
scoreboard and a 2-entry accepted-texture queue per raster lane; this is an
internal latency-hiding change and does not alter command submission.
Raster ABI `0x000e007e` replaces the tag-based geometry vertex cache with a
1024-entry per-draw transformed-vertex scratchpad. Small draws use local
indices without tag RAM, while larger draws retain the DDR-backed path.
Raster ABI `0x000e007f` adds a compact nearest-filter TMU address pipeline.
For the common `GL_REPEAT` path, each TMU computes one tiled texel address per
cycle, accepts one quad every four cycles, and keeps two ordered requests in
flight. This exactly matches the single 128-bit L1 read port, which checks one
sample per cycle, and preserves the existing BRAM footprint instead of
replicating the cache for four logical read ports. `GL_CLAMP`, linear, and
mipmapped filtering retain the compatible general address path.

Raster ABI `0x000e0080` replaces the blocking vertex transform with a compact
read-transform-write pipeline accepting one vertex every six GPU clocks.
The physical raster backend keeps one TMU and private L1 cache local to each of
the four lanes; only their L2/DDR path is shared. Wide perspective, texture,
and metadata queues are synchronous BRAMs local to the consuming lane. The
optional fragment probe is scheduled on lane 0, so its diagnostic datapath is
not replicated in the other three lanes. These placement-oriented changes do
not alter the DRM command UAPI.

Raster ABI `0x000e0081` keeps the transform pipeline active across draw
boundaries. A frame-wide vertex pass emits globally indexed clip-space and
screen-space streams, drains once, and is followed by a frame-wide primitive
assembly pass. This removes the obsolete 1024-entry per-draw scratchpad and
its local-size boundary without changing the command format. Each lane's TMU
and private L1 cache now run at 150 MHz behind asynchronous request, response,
and cache-line FIFOs; raster scheduling and the DDR AXI master remain in the
125 MHz GPU domain. The split mirrors the clock-domain separation used by
larger fixed-function FPGA GPUs while retaining explicit CDC isolation.

Raster ABI `0x000e0082` gives each private TMU four ordered quad contexts and
widens the corresponding lane metadata scoreboard to four entries. DRM UAPI
1.18 appends per-frame TMU occupancy to `JOB_STATS`; KMD reads the counters at
`0x40ff0650..0x40ff0660` only for matching bitstreams. Normal, unprofiled jobs
still avoid these BAR reads, while FPS runs can measure whether the additional
contexts are active, parallel, or fully saturated.

Raster ABI `0x000e0083` gives every TMU a private 64 KiB four-way URAM L1 and
four MSHRs. The TMU can service hits while a cache-line fill is outstanding,
coalesce contexts waiting for the same line, and retire completed quads in
submission order. DRM UAPI 1.19 appends MSHR allocation, coalescing,
hit-under-miss, and peak-occupancy counters from `0x40ff0670` to `JOB_STATS`.
The per-TMU L1-to-L2 lane remains an ordered untagged fill channel, so this
revision overlaps useful hit work and queues misses but does not issue four
simultaneous L2 fills from one TMU.

Raster ABI `0x000e0084` adds an in-order multi-quad nearest-sampling pipeline.
L1 lookups carry internal context and pixel tags, allowing a TMU to issue the
next ready quad before all four responses for the previous quad return. Pure
hits bypass the serial general backend; a miss falls back to the existing MSHR
path. Completion is still retired in submission order and the DRM UAPI is
unchanged.

Raster ABI `0x000e0085` adds a native paletted texture resource. The UMD stores
the 256-entry ARGB palette once, followed by 8-bit mip levels in 4x4 tiles.
Descriptor bit 127 selects this representation and bits 126:112 identify the
palette generation. The KMD relocates and migrates the resource without
expanding it. A TMU preloads the palette into local RAM, fetches a complete
16-byte index tile with one 128-bit cache-line transaction, and performs the
index-to-ARGB lookup in a tagged, one-cycle synchronous BRAM stage before the
unchanged fragment-combine stage. Trace format
v2 preserves both palette and index mip chains while retaining expanded pixels
for deterministic software replay. On KU5P, the four private TMUs run directly
in the 125 MHz GPU domain. This preserves one physical TMU per raster lane but
removes the wide 125/150 MHz request, response, and cache-line CDC FIFOs whose
routing cost prevented the otherwise valid INDEX8 design from routing.

Raster ABI `0x000e0086` moves each private TMU and L1 back to the dedicated
150 MHz clock while raster lanes, shared L2, and DDR arbitration stay at
125 MHz. Per-lane asynchronous FIFOs carry eight complete quad requests,
sixteen ordered results, eight lower-level read requests, and sixteen response
beats. The UMD now derives the 15-bit palette identity by comparing all 256
entries within the submitted scene. Identical palettes share an identity even
when their texture resources occupy different VRAM addresses, so switching
between them does not serialize the TMU on another 1 KiB palette load.

Raster ABI `0x000e0087` adds registered restore and save boundaries around the
private-TMU miss backend. MSHR allocation and response control no longer drive
the write enables of the wide context memory through one combinational cone.
The redundant full-context clear on request acceptance is also removed;
validity and backend state continue to guard reuse. This changes only internal
hardware scheduling: ordered results, DRM commands, and the UMD interface stay
unchanged.

Raster ABI `0x000e0088` keeps the XDMA user BAR and the raster AXI slave in
XDMA's timing-clean 250 MHz domain. Three asynchronous FIFOs carry complete
writes, read requests, and read responses across the GPU boundary; BAR traffic
no longer traverses the raster datapath clock directly. Implementation hooks
verify every first-stage synchronizer and its timing exception before
optimization. This is a KU5P platform-safety mechanism, not a claim about an
unpublished FuryGPU control-plane implementation.

Raster ABI `0x000e0089` replaces the 22 parallel plane-origin multipliers in
each raster lane with one pipelined X/Y multiplier pair shared across eleven
edge, depth, perspective and color planes. The change affects only one-time
tile setup; the four banked 2x2 raster lanes retain their steady-state issue
rate and command/DRM interfaces. It removes 128 DSP blocks from the complete
raster core and reduces placement pressure for the strict 400/480 MHz profile.

Raster ABI `0x000e008a` keeps the public 1280x720 scanout contract but renders
internally at 640x360 in a 640x368 tile-aligned local DDR4 target. The UMD
scales screen coordinates and model-space viewports by two, the KMD validates
and patches the paired internal/present targets, and the hardware present
engine performs exact 2x expansion. Each private 64 KiB TMU L1 packs its data
ways into one 4096x128 memory, uses one blocking miss and integer mip selection,
and reaches DDR4 through a direct four-lane AXI arbiter instead of the active
shared texture L2. Trilinear requests are lowered by the UMD to nearest-mip
hardware modes. All profiling and debug counters remain enabled; compatibility
L2-hit fields are zero and the remaining L2-named fields report arbiter traffic.

The 32-byte model vertex carries signed, unwrapped Q17.15 texture coordinates.
Clipping and perspective interpolation preserve coordinates outside `0..1`;
the TMU applies repeat or clamp semantics only at the sampling boundary. This
matches fixed-pipeline OpenGL behavior and keeps repeating Quake surfaces
continuous across triangle edges. Raster-version and command-ABI checks reject
mixed old/new UMD, KMD, and bitstream combinations instead of interpreting the
changed vertex layout silently.

The fragment state covers the TyrQuake fixed-pipeline path: all eight depth
and alpha compare functions, depth write masking, alpha reference, texture
environment `REPLACE`/`MODULATE`/`DECAL`/`BLEND`, and the four blend-factor
pairs used by the engine. `ALPHA`, `LUMINANCE`, and `INTENSITY` uploads are
expanded to ARGB by the UMD; Quake's paletted uploads use native `INDEX8`.
The packed state follows every generated primitive into tile setup, so depth, alpha,
texture combine, and blending execute in the FPGA raster lanes rather than as
a host-side postprocess.

## Submission lifetime

1. UMD acquires a swapchain GEM BO whose Wayland buffer has been released.
2. UMD calls `GEM_CPU_PREP`, fills mapped staging BOs, and publishes changes
   with `GEM_CPU_FINI`; unchanged BO contents keep their resident generation.
3. `DRM_IOCTL_GROAD_EXEC` resolves handles, validates BO roles and dimensions,
   copies command/descriptor data, and creates an output `dma_fence`.
4. KMD adds the fence as the target reservation's write fence and queues the
   job on the ordered render workqueue.
5. The worker waits explicit and implicit dependencies, uploads only resources
   whose CPU generation is newer than their resident generation, patches the
   private command/texture descriptor copies to KMD-owned local VRAM addresses,
   and selects one of two private DDR4 framebuffers. It then rings the BAR
   doorbell and waits for `done_seq` or an error/timeout. FPGA fetches resources
   from local DDR4, rasterizes into a private framebuffer, and burst-copies the
   completed frame to the target BO's local scanout allocation. KMD then moves
   that allocation to the host GEM with one C2H0 transfer.
6. Only after C2H completes does the worker signal the fence. UMD waits the
   output syncobj before presenting
   the target; DMA-BUF implicit synchronization is also visible to importers.
7. For an `EXEC` carrying `GROAD_EXEC_COLLECT_STATS`, UMD uses `JOB_STATS`
   after the successful fence wait and retrieves the exact completed job's KMD
   timing by submission cookie. Release jobs skip both collection and lookup.
   Each context retains a bounded history of 64 profiled jobs so double
   buffering cannot associate a frame with an unrelated completion.
8. Wayland owns the buffer until `wl_buffer.release`, after which UMD may reuse
   it for another frame.
