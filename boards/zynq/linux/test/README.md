# The driver in a running Linux, without a board

`dvb_test_dma.ko` stands in for the receiver and its DMA: it brings the frames of a file, one after the other, through Linux' DMA interface, and
ends each transfer early as the real one does. `check_driver` reads them from `/dev/dvb_words` and compares every byte. So the driver itself is tested, in the
real kernel. **Not** tested this way: Linux' own `axi_dmac` driver and the hardware (for that see `../../r2/sim_dma.sh`).

It runs in QEMU's `xilinx-zynq-a9` or on any other Linux with device tree. In the device tree:

```dts
reserved-memory { #address-cells = <1>; #size-cells = <1>; ranges;
	regs@3ff00000 { reg = <0x3ff00000 0x1000>; no-map; };          /* memory that plays the registers */
};
test_dma: dma { compatible = "dvbs2,test-dma"; #dma-cells = <1>; };
dvb-axis@3ff00000 { compatible = "dvbs2,dvb-axis-1.0"; reg = <0x3ff00000 0x40>; dmas = <&test_dma 0>; dma-names = "rx"; };
```

```bash
make -C $KDIR ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- M=$PWD modules
arm-linux-gnueabihf-g++ -O2 -std=c++17 -static -pthread check_driver.cpp -o check_driver
# on the test system: frames in /lib/firmware/dvb_test.bin, for each its length (32 bits, little-endian, a multiple of 4) and its bytes, all frames different
insmod dvb_test_dma.ko; insmod dvb_dma.ko; ./check_driver
```

What it checks: one reader only, waiting and not waiting, 300 frames read whole and 200 in random pieces, a reader that sleeps (whole frames go, the rest stays right
and in order), transfers without a length or with an error, the control register, and the device taken away under a reader again and again.

QEMU answers reads from addresses without hardware with 0, so it does not show what a missing receiver does to a real board.
