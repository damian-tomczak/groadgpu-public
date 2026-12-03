# Standalone local build; no install, module load, device access or root target.
ifneq ($(KERNELRELEASE),)
obj-m += taau_transport.o
else
KDIR ?= /lib/modules/$(shell uname -r)/build
.PHONY: all clean
all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules
clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
endif
