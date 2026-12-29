// SPDX-License-Identifier: GPL-2.0-only
/*
 * Stand-in for the receiver and its axi_dmac, to test dvb_dma.ko in an emulator:
 * a DMA channel that brings the frames of a file, one after the other.
 *
 * The file, /lib/firmware/dvb_test.bin, has for each frame its length (32 bits)
 * and its bytes.  Like the real thing it stops while no transfer waits, ends a
 * transfer early at the end of a frame and reports the rest as residue, and
 * calls back in softirq context.
 */
#include <linux/dmaengine.h>
#include <linux/firmware.h>
#include <linux/highmem.h>
#include <linux/hrtimer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_dma.h>
#include <linux/platform_device.h>
#include <linux/slab.h>

static int go;
module_param(go, int, 0644);
MODULE_PARM_DESC(go, "frames still to send, -1 without end");
static int period_us = 1000;
module_param(period_us, int, 0644);
static int fault;
module_param(fault, int, 0644);
MODULE_PARM_DESC(fault, "1: report no residue, 2: report an error");
static ulong sent;
module_param(sent, ulong, 0444);
static ulong stalled;
module_param(stalled, ulong, 0444);

struct test_desc {
	struct dma_async_tx_descriptor tx;
	struct list_head node;
	dma_addr_t dma;
	size_t length;
};

struct test_dma {
	struct dma_device dma;
	struct dma_chan chan;
	spinlock_t lock; /* Both lists. */
	struct list_head submitted;
	struct list_head active;
	struct hrtimer timer;
	const struct firmware *data;
	size_t at;
};

static struct test_dma *to_test(struct dma_chan *chan)
{
	return container_of(chan, struct test_dma, chan);
}

static dma_cookie_t test_submit(struct dma_async_tx_descriptor *tx)
{
	struct test_desc *desc = container_of(tx, struct test_desc, tx);
	struct test_dma *t = to_test(tx->chan);
	unsigned long flags;

	spin_lock_irqsave(&t->lock, flags);
	if (++tx->chan->cookie < DMA_MIN_COOKIE)
		tx->chan->cookie = DMA_MIN_COOKIE;
	tx->cookie = tx->chan->cookie;
	list_add_tail(&desc->node, &t->submitted);
	spin_unlock_irqrestore(&t->lock, flags);
	return tx->cookie;
}

static struct dma_async_tx_descriptor *
test_prep(struct dma_chan *chan, struct scatterlist *sgl, unsigned int sg_len,
	  enum dma_transfer_direction direction, unsigned long flags,
	  void *context)
{
	struct test_desc *desc;

	if (sg_len != 1 || direction != DMA_DEV_TO_MEM)
		return NULL;
	desc = kzalloc(sizeof(*desc), GFP_NOWAIT);
	if (!desc)
		return NULL;
	dma_async_tx_descriptor_init(&desc->tx, chan);
	desc->tx.tx_submit = test_submit;
	desc->tx.flags = flags;
	desc->dma = sg_dma_address(sgl);
	desc->length = sg_dma_len(sgl);
	return &desc->tx;
}

static void test_issue(struct dma_chan *chan)
{
	struct test_dma *t = to_test(chan);
	unsigned long flags;

	spin_lock_irqsave(&t->lock, flags);
	list_splice_tail_init(&t->submitted, &t->active);
	spin_unlock_irqrestore(&t->lock, flags);
}

static enum dma_status test_status(struct dma_chan *chan, dma_cookie_t cookie,
				   struct dma_tx_state *state)
{
	dma_set_tx_state(state, chan->completed_cookie, chan->cookie, 0);
	return dma_async_is_complete(cookie, chan->completed_cookie,
				     chan->cookie);
}

static int test_config(struct dma_chan *chan, struct dma_slave_config *config)
{
	return 0;
}

static void test_write(dma_addr_t dma, const u8 *from, size_t length)
{
	while (length) {
		size_t part = min_t(size_t, length,
				    PAGE_SIZE - offset_in_page(dma));

		memcpy_to_page(pfn_to_page(PHYS_PFN(dma)), offset_in_page(dma),
			       from, part);
		dma += part;
		from += part;
		length -= part;
	}
}

static enum hrtimer_restart test_tick(struct hrtimer *timer)
{
	struct test_dma *t = container_of(timer, struct test_dma, timer);
	struct dmaengine_result result = { .result = DMA_TRANS_NOERROR };
	struct test_desc *desc;
	unsigned long flags;
	u32 length;

	hrtimer_forward_now(timer, ns_to_ktime(1000ULL * max(period_us, 1)));
	if (!go)
		return HRTIMER_RESTART;
	spin_lock_irqsave(&t->lock, flags);
	desc = list_first_entry_or_null(&t->active, struct test_desc, node);
	if (desc)
		list_del(&desc->node);
	else
		stalled++;
	spin_unlock_irqrestore(&t->lock, flags);
	if (!desc)
		return HRTIMER_RESTART;

	memcpy(&length, t->data->data + t->at, 4);
	test_write(desc->dma, t->data->data + t->at + 4, length);
	t->at += 4 + length;
	if (t->at >= t->data->size)
		t->at = 0;
	result.residue = desc->length - length;
	if (fault == 1)
		result.residue = 0;
	else if (fault == 2)
		result.result = DMA_TRANS_WRITE_FAILED;
	sent++;
	if (go > 0)
		go--;
	t->chan.completed_cookie = desc->tx.cookie;
	if (desc->tx.callback_result)
		desc->tx.callback_result(desc->tx.callback_param, &result);
	kfree(desc);
	return HRTIMER_RESTART;
}

static int test_terminate(struct dma_chan *chan)
{
	struct test_dma *t = to_test(chan);
	struct test_desc *desc, *next;
	unsigned long flags;
	LIST_HEAD(old);

	spin_lock_irqsave(&t->lock, flags);
	list_splice_tail_init(&t->submitted, &old);
	list_splice_tail_init(&t->active, &old);
	spin_unlock_irqrestore(&t->lock, flags);
	list_for_each_entry_safe(desc, next, &old, node)
		kfree(desc);
	return 0;
}

static void test_synchronize(struct dma_chan *chan)
{
	struct test_dma *t = to_test(chan);

	hrtimer_cancel(&t->timer); /* Waits for a callback that runs. */
}

static int test_alloc(struct dma_chan *chan)
{
	struct test_dma *t = to_test(chan);

	t->at = 0;
	hrtimer_start(&t->timer, ms_to_ktime(1), HRTIMER_MODE_REL_SOFT);
	return 0;
}

static void test_free(struct dma_chan *chan)
{
	test_synchronize(chan);
	test_terminate(chan);
}

static bool data_good(const struct firmware *data)
{
	size_t at = 0;
	u32 length;

	while (at + 4 <= data->size) {
		memcpy(&length, data->data + at, 4);
		if (!length || length > 65536 || at + 4 + length > data->size)
			return false;
		at += 4 + length;
	}
	return at && at == data->size;
}

static int test_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct test_dma *t;
	int ret;

	t = devm_kzalloc(dev, sizeof(*t), GFP_KERNEL);
	if (!t)
		return -ENOMEM;
	spin_lock_init(&t->lock);
	INIT_LIST_HEAD(&t->submitted);
	INIT_LIST_HEAD(&t->active);
	hrtimer_init(&t->timer, CLOCK_MONOTONIC, HRTIMER_MODE_REL_SOFT);
	t->timer.function = test_tick;
	ret = request_firmware(&t->data, "dvb_test.bin", dev);
	if (ret)
		return ret;
	if (!data_good(t->data)) {
		ret = -EINVAL;
		goto err_data;
	}

	dma_cap_set(DMA_SLAVE, t->dma.cap_mask);
	t->dma.dev = dev;
	t->dma.src_addr_widths = BIT(DMA_SLAVE_BUSWIDTH_4_BYTES);
	t->dma.dst_addr_widths = BIT(DMA_SLAVE_BUSWIDTH_8_BYTES);
	t->dma.directions = BIT(DMA_DEV_TO_MEM);
	t->dma.device_alloc_chan_resources = test_alloc;
	t->dma.device_free_chan_resources = test_free;
	t->dma.device_prep_slave_sg = test_prep;
	t->dma.device_issue_pending = test_issue;
	t->dma.device_tx_status = test_status;
	t->dma.device_config = test_config;
	t->dma.device_terminate_all = test_terminate;
	t->dma.device_synchronize = test_synchronize;
	INIT_LIST_HEAD(&t->dma.channels);
	t->chan.device = &t->dma;
	t->chan.cookie = DMA_MIN_COOKIE;
	t->chan.completed_cookie = DMA_MIN_COOKIE;
	list_add_tail(&t->chan.device_node, &t->dma.channels);
	ret = dma_async_device_register(&t->dma);
	if (ret)
		goto err_data;
	ret = of_dma_controller_register(dev->of_node,
					 of_dma_xlate_by_chan_id, &t->dma);
	if (ret)
		goto err_dma;
	platform_set_drvdata(pdev, t);
	return 0;

err_dma:
	dma_async_device_unregister(&t->dma);
err_data:
	release_firmware(t->data);
	return ret;
}

static void test_remove(struct platform_device *pdev)
{
	struct test_dma *t = platform_get_drvdata(pdev);

	of_dma_controller_free(pdev->dev.of_node);
	dma_async_device_unregister(&t->dma);
	release_firmware(t->data);
}

static const struct of_device_id test_match[] = {
	{ .compatible = "dvbs2,test-dma" },
	{ }
};
MODULE_DEVICE_TABLE(of, test_match);

static struct platform_driver test_driver = {
	.probe = test_probe,
	.remove = test_remove,
	.driver = { .name = "dvb_test_dma", .of_match_table = test_match },
};
module_platform_driver(test_driver);

MODULE_AUTHOR("cfbird");
MODULE_DESCRIPTION("Brings frames of a file to dvb_dma, for tests");
MODULE_LICENSE("GPL v2");
