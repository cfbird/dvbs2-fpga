# `dvb_dma`: framed receiver words on `/dev/dvb_words`

**Compiled and tested on a PC only, for x86 and without loading it. It has never run on a Zynq.** Licence of this folder: GPL-2.0, because it is a kernel module.

Out-of-tree Linux 6.12 platform/DMAengine client for `dvb_axis`. It receives
32-bit words through ADI `axi_dmac`, exposes the exact TLAST-delimited bytes in
order, and provides checked sysfs access to the receiver registers. Receive
only: this module has no transmit path.

## Verified source contract

The devkit pins **ADI Linux 6.12.0 commit
`947298737646475ebb557be24d6ee9fc7901e0a9`**
([devkit `setup.sh`](https://github.com/matsvandamme/plutosky-r2-fpga-devkit/blob/2699741dd8005f2f7b25984767d87c49bf2b20e7/firmware-modern/setup.sh)).
These findings are from that exact
[`dma-axi-dmac.c`](https://github.com/analogdevicesinc/linux/blob/947298737646475ebb557be24d6ee9fc7901e0a9/drivers/dma/dma-axi-dmac.c):

* A transfer sets `AXI_DMAC_FLAG_PARTIAL_REPORT` when the core supports it.
  TLAST puts the actual byte count in the partial-transfer FIFO.
* For this driver's one-segment, non-HW-SG descriptor,
  `axi_dmac_compute_residue()` computes
  `residue = 65536 - partial_len`; therefore the frame length passed through
  `callback_result` is **`65536 - result->residue`**. A full buffer has residue
  zero. The longest frame has 64,804 bytes, so a full buffer means that the DMAC
  did not report the length. The driver discards it, counts it in `dma_errors`
  and says so once in the kernel log.
* An early transfer completes its descriptor. `axi_dmac_transfer_done()` moves
  the following active descriptor to the head; it does not cancel or merge the
  queue. SOT/EOT handling starts queued work. Four descriptors are kept
  submitted, so the next one does not wait for this driver's completion callback.
  Not more: the core numbers transfers with two bits and does not keep a fifth
  from reusing the number of an open one. In simulation eight very short frames
  in a row then came out with wrong lengths; with four they were right.
* **ASSUMED FPGA restriction:** instantiate this DMAC without hardware scatter
  gather. In this ADI revision `axi_dmac_compute_residue()` returns immediately
  for `hw_sg`, so that branch cannot provide the required short length. The
  same goes for a DMAC older than 4.2.a.

The register offsets and bit meanings come directly from `dvb_axis.vhd` in the
parent `boards/zynq` directory.

## Build

First build the devkit kernel normally, so its source tree is configured. The
devkit builds no modules, so the first `make` makes the list of the kernel's
symbols, `Module.symvers`. On the cross-build host:

```sh
export DEVKIT=/path/to/plutosky-r2-fpga-devkit
export KDIR="$DEVKIT/firmware-modern/src/linux"
cd boards/zynq/linux
make -C "$KDIR" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- -j4 modules
make KDIR="$KDIR" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- -j4
```

`arm-linux-gnueabi-` also works if that is the devkit compiler. For a native
build on the board, omit `ARCH` and `CROSS_COMPILE` and use the running kernel's
headers. Do not load the x86 test module on the board.

(On the PlutoSky R2 use `../r2/device-tree.patch` instead; its kernel has no overlays.)
Compile the devicetree overlay with `dtc -@`; alternatively merge the two nodes
under the base tree's `fpga_axi` node. The base tree must supply `intc` and
`clkc`. Install and apply the overlay using the board's normal boot flow, then
load `dvb_dma.ko` with `insmod`. The DMAC driver must be enabled in the kernel.
The assumed HP memory-side width in the legacy `adi,channels` description is 64
bits; make it match the actual IP. DMAC v4.3.a and newer ignore that description
and read the hardware.

Build the existing reader without changing it:

```sh
g++ -O2 -std=c++17 ../dvb_stream.cpp -o dvb_stream
```

## Character-device semantics

* One open reader at a time; a second open returns `EBUSY`.
* `read()` returns bytes from one received frame only, at most the requested
  count. It never concatenates two frames or inserts padding. Short reads are
  normal at TLAST. Closing with a partly read frame discards its remainder.
* With no completed frame, blocking read waits; `O_NONBLOCK` returns `EAGAIN`.
  `poll()` reports `POLLIN`/`POLLRDNORM`. After removal a read returns
  `ENODEV` and `poll()` reports `POLLHUP`/`POLLERR`.
* Opening the device throws away the frames that were waiting, so that a new
  reader starts with new ones. They count as dropped.
* Sixteen coherent 64 KiB buffers are allocated. Four are normally queued to
  DMA and up to twelve hold completed frames. A frame being read is owned by the
  reader and is never dropped underneath it.
* If no free slot remains, the newly completed **whole frame** is discarded,
  `dropped_frames` increases, and that slot is immediately returned to DMA.
  Kept frames retain their order; no prefix/suffix of a dropped frame reaches
  the reader. Descriptor allocation failures are retried after 10 ms.
* Removal first prevents new opens, wakes the reader, stops the DMA and waits
  for a read that still copies. Then it frees the buffers. A file that is still
  open keeps only the small device structure, until the kernel's last reference
  to the character device is gone.

## Checked register interface

Sysfs is used instead of arbitrary-offset ioctls: every register is named,
read-only registers cannot be written, shell tools need no UAPI header, and
`control` rejects every undefined bit. Files are under
`/sys/class/dvb_words/dvb_words/`:

`control` (RW), `status`, `fcw`, `rate`, `likelihood`,
`signal_power`, `scale`,
`header_count`, `missed_headers`, `receiver_overruns`, `cdc_drops`,
`fpga_frames`, `last_frame`, and `stats`.

Register values are raw hexadecimal. `fcw` and the 25-bit `rate` are signed
values and need sign interpretation in software. `control` accepts only bit 0
(soft-reset pulse), bit 1 (I/Q swap), bit 2 (enable), and bits 13:8 (maximum
decoder passes). For example, 25 passes, enabled, with a restart is
`(25 << 8) | (1 << 2) | 1 = 0x1905`:

```sh
printf '0x1905\n' > /sys/class/dvb_words/dvb_words/control
cat /sys/class/dvb_words/dvb_words/stats
./dvb_stream /dev/dvb_words -
```

The corrected wrapper closes an open packet with a type-5 TLAST abort word on
restart, so the driver needs no private reset ioctl and does not discard a
partially captured frame silently.

## Host proof and limits

`make test` builds the userspace ring test with ASan/UBSan. The test covers
full buffers, short frames, sustained overflow, partial reads, reader cancel,
300,000 deterministic-seed random events, and a 3,000-frame producer/consumer
stress run. To run ThreadSanitizer:

```sh
clang -std=c11 -O1 -g -Wall -Wextra -Werror -pthread \
  -fno-omit-frame-pointer -fsanitize=thread test_ring.c -o test_ring_tsan_clang
TSAN_OPTIONS=halt_on_error=1 ./test_ring_tsan_clang
```

The pure header has no kernel calls. The whole driver is tested in `test/`, in the
devkit's 6.12 kernel in QEMU with a stand-in for the DMA: waiting, reading,
removal under a reader. It passes there, also in a kernel with lock, memory and DMA
checks switched on (lockdep, KASAN, DMA-API debug). DMAC capability detection, TLAST
lengths, back-to-back hardware frames, restart aborts and throughput remain board
tests.

## Set the radio

`dvb_radio.sh` sets the AD9361 and the ÷8 filter of Analog Devices' design for this receiver, then restarts it. It mutes both transmitters first and stops if they do not mute.

```sh
./dvb_radio.sh set 925100000 1000000 40      # frequency, symbols per second, gain in dB or "auto"; "direct" as a fourth word leaves the ÷8 filter out
./dvb_radio.sh status
```

`test/test_radio.sh` checks what it writes, with plain files in place of the drivers' ones. The real drivers take the values only on a board.

## First five board commands (receive only)

Run from the directory containing `dvb_stream`; no command enables a radio
transmitter or sends network packets.

```sh
uname -a && dmesg | grep -E 'dvb_dma|axi-dmac|dvb_words'
ls -l /dev/dvb_words && cat /sys/class/dvb_words/dvb_words/status
timeout 5 dd if=/dev/dvb_words of=/tmp/dvb-words.bin bs=65536 count=4 status=none; ls -l /tmp/dvb-words.bin
od -An -tx4 -N16 /tmp/dvb-words.bin
timeout 15 ./dvb_stream /dev/dvb_words - >/dev/null; cat /sys/class/dvb_words/dvb_words/stats /sys/class/dvb_words/dvb_words/receiver_overruns /sys/class/dvb_words/dvb_words/cdc_drops
```

`timeout` status 124 with no input is expected before a signal is received.
`dd` may capture fewer than four frames because each frame is a short read; this
is intentional framing, not data loss. Check `dropped_frames` before and after a
slow-reader test, and the FPGA counters for losses before the character ring.
