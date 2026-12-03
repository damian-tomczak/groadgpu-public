# The standalone diagnostic worker expects the vendor module and PCI driver names.
ifeq ($(GROADGPU_TANG_RELEASE),1)
obj-m += groadgpu_tang.o
groadgpu_tang-y := gowin_demo_drv.o
ccflags-y += -DGROADGPU_TANG_RELEASE
else
obj-m += gowin_demo.o
gowin_demo-y := gowin_demo_drv.o
endif
KDIR ?= /lib/modules/$(shell uname -r)/build
.PHONY: all clean
all:
	$(MAKE) -C "$(KDIR)" M="$(CURDIR)" modules
clean:
	$(MAKE) -C "$(KDIR)" M="$(CURDIR)" clean

HOSTCC ?= cc
.PHONY: check
check:
	$(HOSTCC) -std=c11 -Wall -Wextra -Werror tests/status_checks.c -o tests/status_checks
	./tests/status_checks
	$(HOSTCC) -std=c11 -Wall -Wextra -Werror tests/snapshot_checks.c -o tests/snapshot_checks
	./tests/snapshot_checks
	$(HOSTCC) -std=c11 -Wall -Wextra -Werror tests/probe_checks.c -o tests/probe_checks
	./tests/probe_checks
	$(HOSTCC) -std=c11 -Wall -Wextra -Werror tests/gen2_checks.c -o tests/gen2_checks
	./tests/gen2_checks
	$(HOSTCC) -std=c11 -Wall -Wextra -Werror tests/frame_dmabuf_checks.c -o tests/frame_dmabuf_checks
	./tests/frame_dmabuf_checks
	python3 -B tests/test_native_dma_ioctl.py
	python3 -B tests/test_stream_read_ioctl.py
