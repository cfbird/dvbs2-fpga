/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef DVB_RING_H
#define DVB_RING_H

#define DVB_RING_SLOTS 16
/*
 * Not more than 4: axi_dmac numbers its transfers with two bits, and neither the
 * core nor its Linux driver keeps a fifth from getting the number of one that is
 * still open.  Then lengths and completions of very short transfers get mixed up.
 */
#define DVB_RING_DMA_TARGET 4
#define DVB_RING_FRAME_SIZE 65536U

enum dvb_ring_state {
	DVB_SLOT_FREE,
	DVB_SLOT_DMA,
	DVB_SLOT_READY,
	DVB_SLOT_READING,
};

struct dvb_ring_slot {
	enum dvb_ring_state state;
	unsigned int length;
};

struct dvb_ring {
	struct dvb_ring_slot slots[DVB_RING_SLOTS];
	unsigned int ready[DVB_RING_SLOTS];
	unsigned int ready_head;
	unsigned int ready_tail;
	unsigned int ready_count;
	int reader;
	unsigned int reader_offset;
	unsigned long long received_frames;
	unsigned long long received_bytes;
	unsigned long long dropped_frames;
};

static inline void dvb_ring_init(struct dvb_ring *ring)
{
	unsigned int i;

	ring->ready_head = 0;
	ring->ready_tail = 0;
	ring->ready_count = 0;
	ring->reader = -1;
	ring->reader_offset = 0;
	ring->received_frames = 0;
	ring->received_bytes = 0;
	ring->dropped_frames = 0;
	for (i = 0; i < DVB_RING_SLOTS; i++) {
		ring->slots[i].state = DVB_SLOT_FREE;
		ring->slots[i].length = 0;
		ring->ready[i] = 0;
	}
}

static inline unsigned int dvb_ring_inflight(const struct dvb_ring *ring)
{
	unsigned int i, count = 0;

	for (i = 0; i < DVB_RING_SLOTS; i++)
		count += ring->slots[i].state == DVB_SLOT_DMA;
	return count;
}

static inline unsigned int dvb_ring_free(const struct dvb_ring *ring)
{
	unsigned int i, count = 0;

	for (i = 0; i < DVB_RING_SLOTS; i++)
		count += ring->slots[i].state == DVB_SLOT_FREE;
	return count;
}

static inline int dvb_ring_take_free(struct dvb_ring *ring)
{
	unsigned int i;

	for (i = 0; i < DVB_RING_SLOTS; i++) {
		if (ring->slots[i].state == DVB_SLOT_FREE) {
			ring->slots[i].state = DVB_SLOT_DMA;
			ring->slots[i].length = 0;
			return i;
		}
	}
	return -1;
}

static inline int dvb_ring_abort_submit(struct dvb_ring *ring,
					unsigned int slot)
{
	if (slot >= DVB_RING_SLOTS ||
	    ring->slots[slot].state != DVB_SLOT_DMA)
		return -1;
	ring->slots[slot].state = DVB_SLOT_FREE;
	return 0;
}

static inline int dvb_ring_complete(struct dvb_ring *ring, unsigned int slot,
				    unsigned int length)
{
	if (slot >= DVB_RING_SLOTS ||
	    ring->slots[slot].state != DVB_SLOT_DMA ||
	    length == 0 || length > DVB_RING_FRAME_SIZE ||
	    ring->ready_count >= DVB_RING_SLOTS)
		return -1;

	ring->received_frames++;
	ring->received_bytes += length;
	if (!dvb_ring_free(ring)) {
		ring->dropped_frames++;
		ring->slots[slot].state = DVB_SLOT_FREE;
		ring->slots[slot].length = 0;
		return 0;
	}

	ring->slots[slot].state = DVB_SLOT_READY;
	ring->slots[slot].length = length;
	ring->ready[ring->ready_tail] = slot;
	ring->ready_tail = (ring->ready_tail + 1) % DVB_RING_SLOTS;
	ring->ready_count++;
	return 1;
}

static inline int dvb_ring_discard(struct dvb_ring *ring, unsigned int slot)
{
	if (slot >= DVB_RING_SLOTS ||
	    ring->slots[slot].state != DVB_SLOT_DMA)
		return -1;
	ring->slots[slot].state = DVB_SLOT_FREE;
	ring->slots[slot].length = 0;
	ring->dropped_frames++;
	return 0;
}

static inline int dvb_ring_read_begin(struct dvb_ring *ring)
{
	unsigned int slot;

	if (ring->reader >= 0)
		return ring->reader;
	if (!ring->ready_count)
		return -1;

	slot = ring->ready[ring->ready_head];
	ring->ready_head = (ring->ready_head + 1) % DVB_RING_SLOTS;
	ring->ready_count--;
	ring->reader = slot;
	ring->reader_offset = 0;
	ring->slots[slot].state = DVB_SLOT_READING;
	return slot;
}

static inline unsigned int dvb_ring_read_remaining(const struct dvb_ring *ring)
{
	if (ring->reader < 0)
		return 0;
	return ring->slots[ring->reader].length - ring->reader_offset;
}

static inline int dvb_ring_read_advance(struct dvb_ring *ring,
					unsigned int count)
{
	unsigned int slot;

	if (ring->reader < 0 || !count ||
	    count > dvb_ring_read_remaining(ring))
		return -1;
	slot = ring->reader;
	ring->reader_offset += count;
	if (ring->reader_offset == ring->slots[slot].length) {
		ring->slots[slot].state = DVB_SLOT_FREE;
		ring->slots[slot].length = 0;
		ring->reader = -1;
		ring->reader_offset = 0;
		return 1;
	}
	return 0;
}

static inline int dvb_ring_read_cancel(struct dvb_ring *ring)
{
	unsigned int slot;

	if (ring->reader < 0)
		return -1;
	slot = ring->reader;
	ring->slots[slot].state = DVB_SLOT_FREE;
	ring->slots[slot].length = 0;
	ring->reader = -1;
	ring->reader_offset = 0;
	return 0;
}

/* Throws away the finished frames that nobody has begun to read. */
static inline unsigned int dvb_ring_flush(struct dvb_ring *ring)
{
	unsigned int slot, count = 0;

	while (ring->ready_count) {
		slot = ring->ready[ring->ready_head];
		ring->ready_head = (ring->ready_head + 1) % DVB_RING_SLOTS;
		ring->ready_count--;
		ring->slots[slot].state = DVB_SLOT_FREE;
		ring->slots[slot].length = 0;
		ring->dropped_frames++;
		count++;
	}
	return count;
}

static inline int dvb_ring_readable(const struct dvb_ring *ring)
{
	return ring->reader >= 0 || ring->ready_count != 0;
}

#endif
