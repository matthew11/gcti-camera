# SPDX-License-Identifier: GPL-2.0
# Distro-independent out-of-tree build for the GC5035 / GC8034 / CHUWI Hi10 Max
# camera support package.
#
# Usage:
#   make KDIR=/lib/modules/$(uname -r)/build
#   make install KDIR=... [DESTDIR=...]
#   make clean

KERNELRELEASE ?= $(shell uname -r)
KDIR ?= /lib/modules/$(KERNELRELEASE)/build
PWD := $(shell pwd)

obj-m += gc5035.o
gc5035-y := src/gc5035.o

obj-m += gc8034.o
gc8034-y := src/gc8034.o

obj-m += gcti_bridge.o
gcti_bridge-y := src/gcti_bridge.o

all:
	$(MAKE) -C $(KDIR) M=$(PWD) modules

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean

modules_install:
	$(MAKE) -C $(KDIR) M=$(PWD) INSTALL_MOD_DIR=updates modules_install

.PHONY: all clean modules_install
