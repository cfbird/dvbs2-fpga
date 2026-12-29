KDIR ?= /lib/modules/$(shell uname -r)/build
PWD := $(shell pwd)
CC_USER ?= cc
SANITIZERS ?= address,undefined

.PHONY: all modules clean test checkpatch
all: modules
modules:
	$(MAKE) -C $(KDIR) M=$(PWD) W=1 modules

test: test_ring.c dvb_ring.h
	$(CC_USER) -std=c11 -O1 -g -Wall -Wextra -Werror -pthread \
		-fno-omit-frame-pointer -fsanitize=$(SANITIZERS) \
		test_ring.c -o test_ring
	./test_ring

checkpatch:
	$(KDIR)/scripts/checkpatch.pl --no-tree --strict --file dvb_dma.c dvb_ring.h

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean
	$(RM) test_ring test_ring_asan test_ring_tsan test_ring_tsan_clang
