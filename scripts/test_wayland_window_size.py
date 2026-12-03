#!/usr/bin/env python3
"""Exercise actual Wayland sizing/input helpers without a compositor or FPGA."""
from pathlib import Path
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / "host/linux"
PROTO = ["viewporter", "xdg-shell", "linux-dmabuf-unstable-v1",
         "xdg-decoration-unstable-v1", "relative-pointer-unstable-v1",
         "pointer-constraints-unstable-v1"]
subprocess.run(["make", "-C", str(HOST), "-j2", "build/mygpu_wayland.o"] +
               [f"build/{name}-protocol.o" for name in PROTO], check=True)
packages = ["wayland-client", "wayland-cursor", "libdrm", "gbm", "libdecor-0", "xkbcommon"]
flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs"] +
                                          packages, text=True))
source = r'''
#include "mygpu_wayland.c"
#include <assert.h>
#include <math.h>

static void approx(double actual, double expected) {
    assert(fabs(actual-expected)<1e-9);
}
int main(void) {
    struct wayland_state wl = {0};
    const int modes[][2] = {{640,360},{800,450},{960,540},{1280,720},{1600,900}};
    unsetenv("GROAD_WINDOW_WIDTH"); unsetenv("GROAD_WINDOW_HEIGHT");
    assert(configure_window_size(&wl,1280,720)==0);
    assert(!wl.scaled && wl.window_width==1280 && wl.window_height==720);
    wl.content_y=35;
    assert(logical_surface_height(&wl)==755 && logical_window_height(&wl)==755);
    approx(content_pointer_x(&wl,400),400); approx(content_pointer_y(&wl,335),300);
    assert(csd_close_hit(&wl,1280-17,17));

    setenv("GROAD_WINDOW_WIDTH","1600",1); setenv("GROAD_WINDOW_HEIGHT","900",1);
    for (unsigned i=0;i<sizeof(modes)/sizeof(modes[0]);i++) {
        memset(&wl,0,sizeof(wl));
        assert(configure_window_size(&wl,modes[i][0],modes[i][1])==0);
        assert(wl.window_width==1600 && wl.window_height==900);
        assert(wl.render_width==modes[i][0] && wl.render_height==modes[i][1]);
        assert(wl.scaled==(modes[i][0]!=1600));
        assert(logical_surface_height(&wl)==900 && logical_window_height(&wl)==900);
        approx(content_pointer_x(&wl,800),modes[i][0]/2.0);
        approx(content_pointer_y(&wl,450),modes[i][1]/2.0);
        /* Separate CSD doesn't alter the GPU buffer or logical content area. */
        wl.titlebar_surface=(struct wl_surface *)(uintptr_t)1;
        assert(logical_surface_height(&wl)==900 && logical_window_height(&wl)==935);
        assert(!csd_close_hit(&wl,1583,17));
        wl.pointer_on_titlebar=true;
        assert(csd_close_hit(&wl,1583,17));
        assert(!csd_close_hit(&wl,100,17));
    }

    const char *bad[]={"","0","-1","+1"," 1600","1600 ","16x","1.0","16385",
                       "999999999999999999999999999999999999999999"};
    for(unsigned i=0;i<sizeof(bad)/sizeof(bad[0]);i++) {
        setenv("GROAD_WINDOW_WIDTH",bad[i],1); errno=0;
        assert(configure_window_size(&wl,640,360)==-1 && errno==EINVAL);
    }
    unsetenv("GROAD_WINDOW_WIDTH");
    assert(configure_window_size(&wl,640,360)==-1 && errno==EINVAL);
    setenv("GROAD_WINDOW_WIDTH","1600",1); unsetenv("GROAD_WINDOW_HEIGHT");
    assert(configure_window_size(&wl,640,360)==-1 && errno==EINVAL);
    setenv("GROAD_WINDOW_WIDTH","16384",1); setenv("GROAD_WINDOW_HEIGHT","1",1);
    assert(configure_window_size(&wl,640,360)==0);

    /* Absolute positions remap, real camera relative deltas do not. */
    setenv("GROAD_WINDOW_WIDTH","1600",1); setenv("GROAD_WINDOW_HEIGHT","900",1);
    memset(&wl,0,sizeof(wl)); assert(configure_window_size(&wl,640,360)==0);
    wl.pointer_x=790; wl.pointer_y=440; wl.pointer_position_valid=true;
    pointer_motion(&wl,NULL,0,wl_fixed_from_int(800),wl_fixed_from_int(450));
    assert(wl.event_tail==1); approx(wl.events[0].data.motion.x,320);
    approx(wl.events[0].data.motion.y,180); approx(wl.events[0].data.motion.dx,4);
    wl.relative_pointer_requested=true; wl.relative_motion_reported=false;
    pointer_motion(&wl,NULL,0,wl_fixed_from_int(810),wl_fixed_from_int(460));
    approx(wl.events[1].data.motion.dx,10); approx(wl.events[1].data.motion.x,324);
    relative_pointer_motion(&wl,NULL,0,0,wl_fixed_from_int(3),wl_fixed_from_int(4),
                            wl_fixed_from_int(3),wl_fixed_from_int(4));
    approx(wl.events[2].data.motion.dx,3); approx(wl.events[2].data.motion.dy,4);
    wl.pointer_on_titlebar=true;
    unsigned events=wl.event_tail;
    pointer_motion(&wl,NULL,0,wl_fixed_from_int(20),wl_fixed_from_int(20));
    pointer_axis(&wl,NULL,0,WL_POINTER_AXIS_VERTICAL_SCROLL,wl_fixed_from_int(4));
    relative_pointer_motion(&wl,NULL,0,0,wl_fixed_from_int(3),wl_fixed_from_int(4),
                            wl_fixed_from_int(3),wl_fixed_from_int(4));
    pointer_button(&wl,NULL,0,0,0x111,WL_POINTER_BUTTON_STATE_PRESSED);
    assert(wl.event_tail==events);
    /* Release is delivered if a held game button was dragged onto decoration. */
    pointer_button(&wl,NULL,0,0,0x111,WL_POINTER_BUTTON_STATE_RELEASED);
    assert(wl.event_tail==events+1 && !wl.events[events].data.button.pressed);
    memset(&wl,0,sizeof(wl));
    assert(init_scaled_titlebar(&wl)==-1 && errno==ENOTSUP);
    puts("PASS: actual Wayland render/window geometry, strict environment, CSD and pointer helpers");
    return 0;
}
'''
with tempfile.TemporaryDirectory(prefix="groad-window-size-") as tmp:
    test = Path(tmp) / "test.c"
    executable = Path(tmp) / "test"
    test.write_text(source)
    subprocess.run(["cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-O1",
                    "-I" + str(HOST), "-I" + str(HOST / "build"),
                    "-I" + str(ROOT / "include/uapi"),
                    "-I" + str(ROOT / "third_party/dma_ip_drivers/XDMA/linux-kernel/xdma"),
                    str(test)] + [str(HOST / f"build/{name}-protocol.o") for name in PROTO] +
                   flags + ["-lm", "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
