// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <pthread.h>
#include <sched.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dvb_ring.h"

struct expected_frame {
	uint64_t sequence;
	unsigned int length;
	unsigned int offset;
};

struct model {
	struct dvb_ring ring;
	unsigned char data[DVB_RING_SLOTS][DVB_RING_FRAME_SIZE];
	unsigned int hardware[DVB_RING_SLOTS];
	unsigned int hardware_head;
	unsigned int hardware_count;
	struct expected_frame expected[DVB_RING_SLOTS + 1];
	unsigned int expected_head;
	unsigned int expected_count;
	uint64_t next_sequence;
	uint64_t expected_bytes;
	unsigned long long expected_drops;
	bool reading;
	uint64_t random_state;
};

static uint32_t random32(struct model *model)
{
	uint64_t x = model->random_state;

	x ^= x << 13;
	x ^= x >> 7;
	x ^= x << 17;
	model->random_state = x;
	return x;
}

static unsigned char pattern(uint64_t sequence, unsigned int offset)
{
	return (unsigned char)(sequence * 131U + offset * 17U +
			       (sequence >> 32));
}

static void pump(struct model *model)
{
	while (dvb_ring_inflight(&model->ring) < DVB_RING_DMA_TARGET) {
		int slot = dvb_ring_take_free(&model->ring);

		if (slot < 0)
			break;
		assert(model->hardware_count < DVB_RING_SLOTS);
		model->hardware[(model->hardware_head +
				 model->hardware_count) % DVB_RING_SLOTS] = slot;
		model->hardware_count++;
	}
}

static void check_invariants(const struct model *model)
{
	unsigned int states[4] = { 0 };
	bool seen[DVB_RING_SLOTS] = { false };
	unsigned int i;

	for (i = 0; i < DVB_RING_SLOTS; i++) {
		assert(model->ring.slots[i].state < 4);
		states[model->ring.slots[i].state]++;
	}
	assert(states[DVB_SLOT_DMA] == model->hardware_count);
	assert(dvb_ring_inflight(&model->ring) == model->hardware_count);
	assert(states[DVB_SLOT_FREE] == dvb_ring_free(&model->ring));
	assert(model->ring.ready_count + (model->reading ? 1U : 0U) ==
	       model->expected_count);
	assert((model->ring.reader >= 0) == model->reading);
	assert(model->ring.received_frames == model->next_sequence);
	assert(model->ring.received_bytes == model->expected_bytes);
	assert(model->ring.dropped_frames == model->expected_drops);
	for (i = 0; i < model->ring.ready_count; i++) {
		unsigned int slot = model->ring.ready[
			(model->ring.ready_head + i) % DVB_RING_SLOTS];

		assert(slot < DVB_RING_SLOTS);
		assert(!seen[slot]);
		seen[slot] = true;
		assert(model->ring.slots[slot].state == DVB_SLOT_READY);
	}
}

static void model_init(struct model *model, uint64_t seed)
{
	memset(model, 0, sizeof(*model));
	dvb_ring_init(&model->ring);
	model->random_state = seed;
	pump(model);
	check_invariants(model);
}

static void complete_one(struct model *model, unsigned int length)
{
	unsigned int slot = model->hardware[model->hardware_head];
	uint64_t sequence = model->next_sequence++;
	unsigned int i;
	int result;

	assert(model->hardware_count);
	model->hardware_head = (model->hardware_head + 1) % DVB_RING_SLOTS;
	model->hardware_count--;
	for (i = 0; i < length; i++)
		model->data[slot][i] = pattern(sequence, i);
	model->expected_bytes += length;
	result = dvb_ring_complete(&model->ring, slot, length);
	assert(result >= 0);
	if (result) {
		struct expected_frame *frame;

		assert(model->expected_count < DVB_RING_SLOTS + 1);
		frame = &model->expected[(model->expected_head +
					  model->expected_count) %
					 (DVB_RING_SLOTS + 1)];
		frame->sequence = sequence;
		frame->length = length;
		frame->offset = 0;
		model->expected_count++;
	} else {
		model->expected_drops++;
	}
	pump(model);
	check_invariants(model);
}

static void expected_pop(struct model *model)
{
	assert(model->expected_count);
	model->expected_head = (model->expected_head + 1) %
			       (DVB_RING_SLOTS + 1);
	model->expected_count--;
	model->reading = false;
	pump(model);
}

static void read_random(struct model *model)
{
	struct expected_frame *frame;
	unsigned int remaining, count, i;
	int slot = dvb_ring_read_begin(&model->ring);

	if (!model->expected_count) {
		assert(slot < 0);
		return;
	}
	assert(slot >= 0);
	model->reading = true;
	frame = &model->expected[model->expected_head];
	assert(slot == model->ring.reader);
	assert(frame->length == model->ring.slots[slot].length);
	remaining = frame->length - frame->offset;
	count = 1 + random32(model) % remaining;
	for (i = 0; i < count; i++) {
		assert(model->data[slot][frame->offset + i] ==
		       pattern(frame->sequence, frame->offset + i));
	}
	assert(dvb_ring_read_advance(&model->ring, count) >= 0);
	frame->offset += count;
	if (frame->offset == frame->length)
		expected_pop(model);
	check_invariants(model);
}

static void cancel_random_read(struct model *model)
{
	if (!model->reading)
		return;
	assert(dvb_ring_read_cancel(&model->ring) == 0);
	expected_pop(model);
	check_invariants(model);
}

/* A new reader: the old one is gone, waiting frames are thrown away. */
static void reopen(struct model *model)
{
	unsigned int waiting = model->ring.ready_count;

	cancel_random_read(model);
	assert(dvb_ring_flush(&model->ring) == waiting);
	assert(model->expected_count == waiting);
	model->expected_head = (model->expected_head + waiting) %
			       (DVB_RING_SLOTS + 1);
	model->expected_count = 0;
	model->expected_drops += waiting;
	assert(!dvb_ring_readable(&model->ring));
	pump(model);
	check_invariants(model);
}

static void deterministic_tests(void)
{
	struct model *model = calloc(1, sizeof(*model));
	struct dvb_ring invalid;
	const unsigned int waiting = DVB_RING_SLOTS - DVB_RING_DMA_TARGET;
	unsigned int i;

	assert(model);
	model_init(model, 1);
	for (i = 0; i < waiting; i++)
		complete_one(model, 100 + i);
	assert(model->ring.ready_count == waiting);
	assert(model->ring.dropped_frames == 0);
	complete_one(model, DVB_RING_FRAME_SIZE);
	assert(model->ring.dropped_frames == 1);
	for (i = 0; i < DVB_RING_SLOTS * 3; i++)
		complete_one(model, 200 + i);
	assert(model->ring.ready_count == waiting);
	assert(model->ring.dropped_frames == 1 + DVB_RING_SLOTS * 3);
	while (model->expected_count)
		read_random(model);
	assert(model->ring.dropped_frames == 1 + DVB_RING_SLOTS * 3);

	dvb_ring_init(&invalid);
	assert(dvb_ring_take_free(&invalid) == 0);
	assert(dvb_ring_complete(&invalid, 0, 0) < 0);
	assert(dvb_ring_complete(&invalid, 0, DVB_RING_FRAME_SIZE + 1) < 0);
	assert(dvb_ring_complete(&invalid, DVB_RING_SLOTS, 1) < 0);
	assert(dvb_ring_abort_submit(&invalid, 0) == 0);
	assert(dvb_ring_read_begin(&invalid) < 0);
	assert(dvb_ring_read_cancel(&invalid) < 0);
	free(model);
}

static void randomized_test(unsigned int events, unsigned int read_percent)
{
	struct model *model = calloc(1, sizeof(*model));
	unsigned int i;

	assert(model);
	model_init(model, 0x123456789abcdefULL + read_percent);
	for (i = 0; i < events; i++) {
		unsigned int choice = random32(model) % 100;

		if (choice < 45 && model->hardware_count) {
			unsigned int length = 1 + random32(model) % 2048;

			if (i % 31 == 0)
				length = DVB_RING_FRAME_SIZE;
			complete_one(model, length);
		} else if (choice < 45 + read_percent) {
			read_random(model);
		} else if (choice >= 98) {
			if (random32(model) % 4)
				cancel_random_read(model);
			else
				reopen(model);
		} else {
			assert((dvb_ring_readable(&model->ring) != 0) ==
			       (model->expected_count != 0));
			pump(model);
			check_invariants(model);
		}
	}
	while (model->expected_count)
		read_random(model);
	free(model);
}

struct thread_ring {
	pthread_mutex_t mutex;
	struct dvb_ring ring;
	unsigned char data[DVB_RING_SLOTS][DVB_RING_FRAME_SIZE];
	uint64_t sequences[DVB_RING_SLOTS];
	unsigned int hardware[DVB_RING_SLOTS];
	unsigned int hardware_head;
	unsigned int hardware_count;
	uint64_t submitted;
	uint64_t completed;
	uint64_t consumed;
	uint64_t last_sequence;
	uint64_t goal;
	bool producer_done;
};

static void thread_pump(struct thread_ring *shared)
{
	while (shared->submitted < shared->goal &&
	       dvb_ring_inflight(&shared->ring) < DVB_RING_DMA_TARGET) {
		int slot = dvb_ring_take_free(&shared->ring);

		assert(slot >= 0);
		shared->hardware[(shared->hardware_head +
				  shared->hardware_count) % DVB_RING_SLOTS] = slot;
		shared->hardware_count++;
		shared->submitted++;
	}
}

static void *producer(void *argument)
{
	struct thread_ring *shared = argument;

	for (;;) {
		unsigned int slot, length, i;
		uint64_t sequence;

		pthread_mutex_lock(&shared->mutex);
		if (shared->completed == shared->goal) {
			assert(!shared->hardware_count);
			shared->producer_done = true;
			pthread_mutex_unlock(&shared->mutex);
			break;
		}
		thread_pump(shared);
		if (!shared->hardware_count) {
			pthread_mutex_unlock(&shared->mutex);
			sched_yield();
			continue;
		}
		slot = shared->hardware[shared->hardware_head];
		shared->hardware_head = (shared->hardware_head + 1) %
					DVB_RING_SLOTS;
		shared->hardware_count--;
		sequence = shared->completed++;
		length = 1 + (sequence * 7919U) % DVB_RING_FRAME_SIZE;
		for (i = 0; i < length; i++)
			shared->data[slot][i] = pattern(sequence, i);
		shared->sequences[slot] = sequence;
		assert(dvb_ring_complete(&shared->ring, slot, length) >= 0);
		thread_pump(shared);
		pthread_mutex_unlock(&shared->mutex);
	}
	return NULL;
}

static void *consumer(void *argument)
{
	struct thread_ring *shared = argument;

	for (;;) {
		unsigned int count, i, offset;
		uint64_t sequence;
		int slot;

		pthread_mutex_lock(&shared->mutex);
		slot = dvb_ring_read_begin(&shared->ring);
		if (slot < 0) {
			bool done = shared->producer_done;

			pthread_mutex_unlock(&shared->mutex);
			if (done)
				break;
			sched_yield();
			continue;
		}
		sequence = shared->sequences[slot];
		offset = shared->ring.reader_offset;
		if (!offset) {
			if (shared->consumed)
				assert(sequence > shared->last_sequence);
			shared->last_sequence = sequence;
		}
		count = 1 + (sequence * 17U) %
		       dvb_ring_read_remaining(&shared->ring);
		for (i = 0; i < count; i++)
			assert(shared->data[slot][offset + i] ==
			       pattern(sequence, offset + i));
		if (dvb_ring_read_advance(&shared->ring, count)) {
			shared->consumed++;
			thread_pump(shared);
		}
		pthread_mutex_unlock(&shared->mutex);
	}
	return NULL;
}

static void threaded_test(uint64_t goal)
{
	struct thread_ring *shared = calloc(1, sizeof(*shared));
	pthread_t producer_thread, consumer_thread;

	assert(shared);
	pthread_mutex_init(&shared->mutex, NULL);
	dvb_ring_init(&shared->ring);
	shared->goal = goal;
	assert(!pthread_create(&producer_thread, NULL, producer, shared));
	assert(!pthread_create(&consumer_thread, NULL, consumer, shared));
	assert(!pthread_join(producer_thread, NULL));
	assert(!pthread_join(consumer_thread, NULL));
	assert(shared->completed == goal);
	assert(shared->consumed + shared->ring.dropped_frames == goal);
	assert(shared->ring.received_frames == goal);
	pthread_mutex_destroy(&shared->mutex);
	free(shared);
}

int main(void)
{
	deterministic_tests();
	randomized_test(100000, 35);
	randomized_test(100000, 2);
	randomized_test(100000, 70);
	threaded_test(3000);
	puts("ring tests: deterministic, 300000 randomized events, 3000 threaded frames: PASS");
	return 0;
}
