<p align="center">
  <img src="./assets/groadgpu-logo.svg" alt="GROADGPU" width="480">
</p>

<p align="center">
  <a href="https://damian-tomczak.pl/groadgpu">Project website</a>
  &nbsp;·&nbsp;
  <a href="https://discord.gg/3pJWHSPKWX">Discord</a>
</p>

> [!NOTE]
> **The public release of GROADGPU is still in progress.** The prototype runs on my test setup, and much of the code and tooling is tailored to that environment. The repository may still contain plenty of dead code and remnants of failed experiments.
>
> Most of the code for simulations, regression tests, and tracking down rendering corruption was written by AI, as was most of the Python code across the project. Expect surprises.

GROADGPU is a fixed-function GPU built on an AMD/Xilinx Kintex UltraScale+ KU5P FPGA, with a custom Linux graphics driver. The project builds the full rendering path from an application draw call to a frame on the desktop. Quake is the main end-to-end workload.

GROADGPU uses PCIe to communicate with the host, on-board DDR4 as VRAM, and the host GPU for display output.

[Test setup](#test-setup) · [Build workstation commands](#make-targets-on-the-build-workstation) · [Running the release on the FPGA target system](#fpga-target-system)

## How it works

- **FPGA renderer.** A command processor fetches draws and resources from DDR4. The geometry front end transforms and clips vertices in hardware. A binner assigns primitives to 16 × 16 pixel tiles, and four rasterizers with dedicated texture units process tiles in parallel.
- **Userspace driver.** `libgroadumd.so.1` prepares command buffers and submits jobs through a Linux DRM render node. Quake uses `libgroadgl1.so.1`, an adapter for a subset of fixed-function OpenGL.
- **Kernel driver.** `groadgpu_ku5p.ko` registers the `groad` DRM driver. It validates submissions, manages GEM buffer objects and VRAM residency, uploads changed resources through XDMA, and tracks job completion with fences.
- **Presentation.** The completed frame moves from FPGA VRAM to host memory through PCIe DMA. The driver exports the host buffer as a PRIME DMA-BUF for Wayland. The CPU handles submission and synchronization while DMA moves the pixels.

```text
Quake → GL1 adapter → userspace driver → Linux DRM → KU5P
                                                      ↓
Display ← Wayland ← host DMA-BUF ← PCIe DMA ← DDR4 framebuffer
```

## Experimental upscaler

A separate Sipeed Tang Mega 138K Pro FPGA can upscale frames rendered by the KU5P from 640 × 360 to 1280 × 720. In the asynchronous Quake mode, rendering and upscaling can work on different frames at the same time. The KU5P also runs Quake on its own at native resolution.

The Tang sends each upscaled frame back to the host through streaming DMA.

## Test setup

The test setup uses two Linux systems. The build workstation manages deployment to the FPGA target system over SSH.

```mermaid
flowchart LR
  WORKSTATION["Build workstation<br/>Firmware and software builds<br/>Release packaging"]
  TARGET["FPGA target system<br/>Driver installation<br/>Quake and diagnostics"]
  WORKSTATION -->|"SSH and rsync<br/>Deploy output/"| TARGET
  TARGET ---|PCIe| KU5P["KU5P<br/>Rendering"]
  TARGET ---|PCIe| TANG["Tang Mega 138K Pro<br/>Upscaling"]
```

## Build workstation

Run the commands in this section from the repository root.

### Build dependencies

The Linux drivers and applications target x86-64. Install a C/C++ toolchain, GNU Make, Python 3, pkg-config, and the Wayland, libdrm, GBM, libdecor, libxkbcommon, OpenGL, GLU, and zlib development packages. The original CPU and OpenGL Quake backends also use SDL2. Kernel modules require a prepared Linux build tree matching the target kernel.

Initialize the pinned TyrQuake, XDMA, and Piglit submodules before building the release package.

```sh
git submodule update --init --recursive
```

The release packager builds applications against an Ubuntu 24.04 userspace using Bubblewrap. The kernel modules must match the kernel running on the FPGA target system. The build defaults to the workstation's running kernel. If the target system uses a different release, set `GROAD_KERNEL_RELEASE` to that release and `GROAD_KERNEL_BUILD_DIR` to its prepared build tree on the workstation.

To include your Quake game data in `output/apps/id1/`, place it in `assets/quake/id1/` in the build checkout or set `GROADGPU_QUAKE_ID1` to your `id1` directory when packaging.

For the KU5P firmware, put `vivado` on `PATH` or set `VIVADO` to the executable. For the Tang firmware, put `gw_sh` on `PATH` or set `GOWIN_SH`. Set `GROADGPU_KU5P_MCS` or `GROADGPU_TANG_FS` when packaging to include images built locally. Each image is recorded in `output/flash/SHA256SUMS`.

### Make targets on the build workstation

| Command | Purpose |
| --- | --- |
| `make bitstream-fury` | Build the KU5P bitstream at 400 MHz for the GPU and 480 MHz for the TMUs. |
| `make mcs-fury` | Generate the KU5P MCS flash image from the completed bitstream. |
| `make -C upscaler quake-read-stream-build` | Prepare and build the Tang upscaler firmware with Gowin. |
| `make host` | Build the Linux userspace driver and demo programs. |
| `make groadgpu-drivers` | Build the KU5P and Tang kernel modules. |
| `make quake-fpga` | Build TyrQuake for native rendering on KU5P. |
| `make quake-fpga-upscaler` | Build TyrQuake for KU5P and the Tang upscaler. |
| `make quake-cpu`<br>`make quake-opengl` | Build the original CPU or SDL2/OpenGL renderer. |
| `make groadgpu-output` | Assemble the installable package under `output/`. |
| `make test-gl1-software` | Run the GL1 software regressions. |
| `make test-quake-uv test-varying-setup test-varying-precision`<br>`make test-vertex-varying-precision test-vertex-quotient-precision` | Run UV and fixed-point regressions with the included fixtures. |
| `make test-quake-pair`<br>`make test-quake-backend`<br>`make test-passive-quake-probe` | Run archived-frame regressions using preserved Quake captures. |
| `make test-trace-prefix` | Check trace diagnostics with simulated replay output. |
| `make -C upscaler quake-read-stream-prepare`<br>`make -C upscaler quake-read-stream-test` | Generate the Tang upscaler project or run its functional simulations. |
| `make -C upscaler memory-read-probe-prepare`<br>`make -C upscaler memory-read-probe-test` | Prepare or test the standalone DDR read-range firmware. |
| `make -C upscaler memory-read-stream-prepare`<br>`make -C upscaler memory-read-stream-test` | Prepare or test the standalone DDR read-stream firmware. |
| `make -C upscaler pcie-ddr-pair-prepare`<br>`make -C upscaler pcie-ddr-pair-test` | Prepare or test the PCIe and DDR memory-test firmware. |
| `make -C upscaler memory-read-probe memory-read-stream-probe` | Build the two userspace memory-probe clients. |
| `make -C upscaler help` | List the Tang preparation, build and test targets. |
| `make groadgpu-setup` | Save the SSH destination and check the target system for deployment. |
| `make groadgpu-deploy` | Build the package locally, then transfer and install it over SSH. |
| `make groadgpu-reinstall-drivers` | Rerun the installer over SSH even when the same release is already installed. |
| `make groadgpu-flash-ku5p`<br>`make groadgpu-flash-tang`<br>`make groadgpu-flash-both` | Send images from the local `output/flash/` over SSH and program them using the programmers attached to the target system. Set `CHECK=1` to check the images and programmers without writing. |

### Simulation input and tools

The KU5P functional regression targets use Vivado Simulator and Python 3. Set `VIVADO` to the Vivado executable if it is outside `PATH`.

The archived-frame regressions take the preserved capture paths in `QUAKE_PAIR_TRACE` and `QUAKE_PAIR_GGEO`. They require trace body hash `bb8f219e6c5cb8a4` and geometry payload hash `b8c452a450b5912d`. Set `KEEP_TEST_OUTPUT=1` to retain the generated fixture and simulation logs.

The Tang simulations use Python 3 and Icarus Verilog (`iverilog` and `vvp`). The upscaler suite tests the RTL under `upscaler/fpga/quake-read-stream/` and includes mailbox tests for frame admission and lease retirement. Each firmware preparation target generates a Gowin project and a SHA-256 manifest. Decode a saved DDR pair capture with `python3 upscaler/scripts/decode_pcie_ddr_pair.py --csv capture.csv --output report.json`.

### Crash recording over SSH

Start the recorder before reproducing a crash. It runs on the FPGA target system and records kernel and process evidence. It can follow a game log supplied with `--game-log`. The target system needs Python 3, a systemd user session, and an SSH account with access to the kernel journal. Use Python 3.12 or newer on the build workstation to collect incident archives.

```sh
python3 scripts/fpga_crash_watch.py start --host user@fpga-target
python3 scripts/fpga_crash_watch.py collect
python3 scripts/fpga_crash_watch.py stop
```

## FPGA target system

### Run the deployed release

The `output/` package contains prebuilt applications, libraries, kernel modules and `install.sh`. SSH deployment runs the installer when needed.

For manual installation, run `sudo ./install.sh` inside the transferred `output/` directory. If you supply the Quake game data separately, put it in `output/apps/id1/`.

From `output/apps/` in a Wayland session, run `./quake` for native KU5P rendering or `./quake --tang` to use the Tang upscaler.

### Optional Make targets for a source checkout

These development and hardware diagnostic targets require a separate source checkout on the FPGA target system. Run them from the root of that checkout.

| Command | Purpose |
| --- | --- |
| `make -f deploy/Makefile help` | List capture, comparison, benchmark and hardware diagnostic targets. |
| `make -f deploy/Makefile quake-fpga` | Launch the source-tree Quake build on KU5P. |
| `make -f deploy/Makefile quake-fpga-fps QUAKE_WIDTH=640 QUAKE_HEIGHT=480 FPS_FRAMES=120` | Benchmark native Quake at 640 × 480 for 120 measured frames. |
| `make -f deploy/Makefile cube-fpga-fps` | Benchmark the cube demo on KU5P. |
| `make -f deploy/Makefile quake-trace-capture` | Capture the graphics commands for a Quake frame rendered on KU5P. |
| `make -f deploy/Makefile trace-compare-dump TRACE_FILE=frame.gtrace` | Replay a saved frame with both the FPGA and software backends and compare the results. |
| `make -f deploy/Makefile diagnose-pcie-requester` | Report PCIe status for the KU5P endpoint and its upstream port. |
| `make -f deploy/Makefile diagnose-axi-ddr` | Read AXI and DDR counters from the KU5P firmware. |
| `make -f deploy/Makefile diagnose-drm` | Inspect the GROAD DRM render node. |

The benchmarks look for packaged applications in `output/apps/`. If the package is elsewhere, set `GROADGPU_APPS_DIR` to its `apps/` directory. Set `QUAKE_BASEDIR` to the directory containing `id1/` and set `TEXTURE_FILE` for textured-cube benchmarks.

Use `PCI_BDF` to select an endpoint when several cards are installed. The XDMA tests write and verify data in an explicitly supplied unused `DDR_ADDR` range. Add `DMA_TEST=1` and `DDR_ADDR` to the AXI/DDR diagnostic to compare counters before and after a transfer.

## Project layout

```text
groadgpu-public/
├── rtl/                      KU5P renderer, geometry, TMU, and control RTL
├── constraints/              KU5P Mini pinout and clock-domain constraints
├── scripts/                  Vivado build, packaging, and deployment tools
├── include/uapi/drm/          Shared Linux DRM interfaces
├── host/linux/               Userspace drivers and applications
├── third_party/dma_ip_drivers/ XDMA submodule with the GROAD DRM kernel module
├── tyrquake/                 TyrQuake submodule with the GROADGPU renderer backend
├── upscaler/
│   ├── fpga/quake-read-stream/ Tang upscaler project, RTL, and board IP inputs
│   ├── fpga/variants/         Tang diagnostic firmware inputs
│   ├── client/               Host-side frame transport and presentation
│   ├── sim/                  Tang functional regression fixtures
│   └── vendor/gowin_pcie_demo/ Tang PCIe kernel module and ioctl headers
├── sim/                      KU5P simulation sources
├── tests/gl1/                GL1 regression tests
│   └── piglit/upstream/       Piglit submodule
└── deploy/                   Release packager, installer, benchmarks, and diagnostics
```

## Development boards

- **Bochen Jingxin Kintex UltraScale+ KU5P Mini** runs the GROADGPU renderer. The board uses an AMD/Xilinx `XCKU5P`, has 2 GB of DDR4 used as VRAM, and provides a PCIe 3.0 ×4 connector. [Board specifications](https://bochenjingxin.com/enterprise/products/72506f0e-475e-4d79-834e-aee1c1d94644)
- **Sipeed Tang Mega 138K Pro Dock** runs the experimental 640 × 360 to 1280 × 720 upscaler. The board uses a Gowin `GW5AST-LV138FPG676A`, has 1 GB of DDR3, and provides a PCIe ×4 connector. [Sipeed Wiki](https://wiki.sipeed.com/hardware/zh/tang/tang-mega-138k/mega-138k-pro.html)

## KU5P RTL module map

Arrow labels identify the signals and data exchanged between the RTL modules.

### PCIe and GPU control

```mermaid
flowchart TB
  accTitle: PCIe diagnostics and GPU control
  accDescr: RTL modules that monitor AXI traffic, isolate the GPU memory interface, and control job execution.

  subgraph PCIe["PCIe diagnostics and recovery"]
    AXI_MON["mygpu_axi_debug_monitor ×2"]
    DIAG["axi_lite_status_regs"]
    RECOVERY["mygpu_axi_recovery_bridge"]
    AXI_MON -->|AXI counters| DIAG
    DIAG <-->|Isolate / drained / fault| RECOVERY
  end

  subgraph CONTROL["GPU registers"]
    CDC["mygpu_axi_control_cdc"]
    REG_READ["mygpu_control_read_engine"]
    REGS["mygpu_control_regs"]
    CDC <-->|Read address / data| REG_READ
    CDC -->|Register writes| REGS
  end

  subgraph EXECUTION["Command execution"]
    CORE["mygpu_raster_core"]
    PRESENT["mygpu_vram_present_blit"]
    CORE <-->|Present job / AXI bursts| PRESENT
  end

  RECOVERY <-->|AXI4 requests / responses| CORE
  REGS <-->|Start / completion / fault| CORE
```

### Geometry, tile rendering, and textures

```mermaid
flowchart TB
  accTitle: Geometry, tile rendering, and texture sampling
  accDescr: Draw commands feed geometry and tile rendering. Rasterizers exchange samples with texture units and send processed tiles to framebuffer writers.

  CORE["mygpu_raster_core"]

  subgraph GEOMETRY["Geometry"]
    FRONTEND["mygpu_geometry_frontend"]
    GEO_FIFO["mygpu_elastic_fifo2"]
    FRONTEND -->|Vertices / clipped triangles| GEO_FIFO
  end

  subgraph RASTER["Tile rendering"]
    RENDERER["mygpu_streaming_tile_renderer"]
    BACKEND["mygpu_streaming_tile_backend_lane ×4"]
    LANE["mygpu_tile_raster_lane ×4"]
    FRAGMENT["mygpu_fragment_pipeline"]
    TILE_STORE["mygpu_tile_store_bram ×4"]
    FB["mygpu_framebuffer_writer ×4"]
    RENDERER <-->|Tile job / done| BACKEND
    BACKEND <-->|Triangle setup / status| LANE
    LANE <-->|Samples / blended color| FRAGMENT
    LANE <-->|Color and depth I/O| TILE_STORE
    TILE_STORE <-->|Tile pixels / read index| FB
    BACKEND <-->|AXI writes / done| FB
  end

  subgraph TEXTURES["Texture sampling"]
    TEX_ARB["mygpu_texture_read_arbiter"]
    TEX_CDC["mygpu_texture_clock_bridge ×4"]
    TMU["mygpu_fury_texture_unit ×4"]
    TEX_ARB <-->|L1 fill requests / data| TEX_CDC
    TEX_CDC <-->|Samples / filtered texels| TMU
  end

  CORE -->|Draw addresses / start| FRONTEND
  GEO_FIFO -->|Vertex / primitive stream| RENDERER
  CORE <-->|Render job / AXI bursts| RENDERER
  LANE <-->|UV / texels| TEX_CDC
  RENDERER <-->|Read bursts / texture data| TEX_ARB
```
