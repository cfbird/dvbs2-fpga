// SPDX-License-Identifier: GPL-2.0-only
#include <linux/cdev.h>
#include <linux/device.h>
#include <linux/dma-mapping.h>
#include <linux/dmaengine.h>
#include <linux/err.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/poll.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/workqueue.h>

#include "dvb_ring.h"

#define DVB_DEVICE_NAME "dvb_words"
#define DVB_REG_WINDOW_SIZE 0x40U
#define DVB_REG_CTRL 0x00U
#define DVB_CTRL_MASK 0x00003f07U

struct dvb_dev;

struct dvb_buffer {
	void *cpu;
	dma_addr_t dma;
	struct dvb_dev *owner;
	unsigned int index;
};

struct dvb_dev {
	/*
	 * Embedded, and the parent of cdev: the kernel still uses cdev after
	 * our release() when a file is closed, so this memory may only go
	 * with the last reference to cdev, see dvb_device_release().
	 */
	struct device node;
	struct cdev cdev;
	struct device *dev; /* Platform device; valid until removal. */
	struct dma_chan *chan;
	void __iomem *regs;
	struct dvb_buffer buffers[DVB_RING_SLOTS];
	struct dvb_ring ring;
	spinlock_t lock; /* Ring, DMA submission, reader_open and dead. */
	struct mutex read_lock; /* Threads sharing one open file; buffers. */
	struct mutex io_lock; /* Register access versus removal. */
	wait_queue_head_t wait;
	struct delayed_work retry_work;
	bool reader_open;
	bool dead;
	unsigned long long dma_errors;
};

static dev_t dvb_devt;
static struct class *dvb_class;

static void dvb_dma_done(void *param,
			 const struct dmaengine_result *result);

static void dvb_device_release(struct device *node)
{
	kfree(container_of(node, struct dvb_dev, node));
}

static int dvb_queue_free(struct dvb_dev *dvb)
{
	struct dma_async_tx_descriptor *tx;
	struct dvb_buffer *buffer;
	dma_cookie_t cookie;
	int slot;
	int ret = 0;

	lockdep_assert_held(&dvb->lock);

	while (dvb_ring_inflight(&dvb->ring) < DVB_RING_DMA_TARGET) {
		slot = dvb_ring_take_free(&dvb->ring);
		if (slot < 0)
			break;
		buffer = &dvb->buffers[slot];
		tx = dmaengine_prep_slave_single(dvb->chan, buffer->dma,
						 DVB_RING_FRAME_SIZE,
						 DMA_DEV_TO_MEM,
						 DMA_PREP_INTERRUPT);
		if (!tx) {
			dvb_ring_abort_submit(&dvb->ring, slot);
			ret = -ENOMEM;
			break;
		}
		tx->callback_result = dvb_dma_done;
		tx->callback_param = buffer;
		cookie = dmaengine_submit(tx);
		ret = dma_submit_error(cookie);
		if (ret) {
			dvb_ring_abort_submit(&dvb->ring, slot);
			break;
		}
		dma_async_issue_pending(dvb->chan);
	}
	return ret;
}

static void dvb_kick(struct dvb_dev *dvb)
{
	if (dvb_queue_free(dvb) && !dvb->dead)
		schedule_delayed_work(&dvb->retry_work,
				      msecs_to_jiffies(10));
}

static void dvb_retry(struct work_struct *work)
{
	struct dvb_dev *dvb = container_of(to_delayed_work(work),
					    struct dvb_dev, retry_work);
	unsigned long flags;

	spin_lock_irqsave(&dvb->lock, flags);
	if (!dvb->dead)
		dvb_kick(dvb);
	spin_unlock_irqrestore(&dvb->lock, flags);
}

static void dvb_dma_done(void *param, const struct dmaengine_result *result)
{
	struct dvb_buffer *buffer = param;
	struct dvb_dev *dvb = buffer->owner;
	unsigned long flags;
	unsigned int length = 0;
	bool valid;
	int completed;

	/*
	 * The longest frame has 64,804 bytes. A full buffer therefore means
	 * that the DMAC did not report the length (version before 4.2.a, or
	 * built with scatter-gather): the end of the buffer would be old data.
	 */
	valid = result && result->result == DMA_TRANS_NOERROR &&
		result->residue > 0 && result->residue < DVB_RING_FRAME_SIZE;
	if (valid)
		length = DVB_RING_FRAME_SIZE - result->residue;

	spin_lock_irqsave(&dvb->lock, flags);
	if (dvb->dead) {
		dvb_ring_abort_submit(&dvb->ring, buffer->index);
		goto out;
	}
	if (!valid) {
		dvb_ring_discard(&dvb->ring, buffer->index);
		dvb->dma_errors++;
		dev_warn_once(dvb->dev, "DMA gave no frame length, frame discarded\n");
		dvb_kick(dvb);
		goto out;
	}

	completed = dvb_ring_complete(&dvb->ring, buffer->index, length);
	if (completed < 0) {
		dvb_ring_discard(&dvb->ring, buffer->index);
		dvb->dma_errors++;
	} else if (completed > 0) {
		wake_up_interruptible(&dvb->wait);
	}
	dvb_kick(dvb);
out:
	spin_unlock_irqrestore(&dvb->lock, flags);
}

static bool dvb_has_data(struct dvb_dev *dvb)
{
	unsigned long flags;
	bool readable;

	spin_lock_irqsave(&dvb->lock, flags);
	readable = dvb_ring_readable(&dvb->ring);
	spin_unlock_irqrestore(&dvb->lock, flags);
	return readable;
}

static int dvb_open(struct inode *inode, struct file *file)
{
	struct dvb_dev *dvb = container_of(inode->i_cdev, struct dvb_dev, cdev);
	unsigned long flags;
	int ret = 0;

	spin_lock_irqsave(&dvb->lock, flags);
	if (dvb->dead) {
		ret = -ENODEV;
	} else if (dvb->reader_open) {
		ret = -EBUSY;
	} else {
		dvb->reader_open = true;
		file->private_data = dvb;
		/* A new reader starts with new frames, not with leftovers. */
		dvb_ring_flush(&dvb->ring);
		dvb_kick(dvb);
	}
	spin_unlock_irqrestore(&dvb->lock, flags);
	if (ret)
		return ret;
	return nonseekable_open(inode, file);
}

static int dvb_release_file(struct inode *inode, struct file *file)
{
	struct dvb_dev *dvb = file->private_data;
	unsigned long flags;

	spin_lock_irqsave(&dvb->lock, flags);
	dvb_ring_read_cancel(&dvb->ring);
	dvb->reader_open = false;
	if (!dvb->dead)
		dvb_kick(dvb);
	spin_unlock_irqrestore(&dvb->lock, flags);
	return 0;
}

static ssize_t dvb_read(struct file *file, char __user *buf, size_t count,
			loff_t *ppos)
{
	struct dvb_dev *dvb = file->private_data;
	unsigned long flags;
	unsigned int length;
	int slot;
	int ret;

	if (!count)
		return 0;
	ret = mutex_lock_interruptible(&dvb->read_lock);
	if (ret)
		return ret;

	/*
	 * Removal sets dead first and frees the buffers under read_lock: not
	 * dead here means that they stay until this read is finished.
	 */
	for (;;) {
		if (READ_ONCE(dvb->dead)) {
			ret = -ENODEV;
			goto out;
		}
		spin_lock_irqsave(&dvb->lock, flags);
		slot = dvb_ring_read_begin(&dvb->ring);
		spin_unlock_irqrestore(&dvb->lock, flags);
		if (slot >= 0)
			break;
		if (file->f_flags & O_NONBLOCK) {
			ret = -EAGAIN;
			goto out;
		}
		ret = wait_event_interruptible(dvb->wait,
					       READ_ONCE(dvb->dead) ||
					       dvb_has_data(dvb));
		if (ret)
			goto out;
	}

	length = min_t(size_t, count, dvb_ring_read_remaining(&dvb->ring));
	if (copy_to_user(buf, dvb->buffers[slot].cpu + dvb->ring.reader_offset,
			 length)) {
		ret = -EFAULT;
		goto out;
	}

	spin_lock_irqsave(&dvb->lock, flags);
	dvb_ring_read_advance(&dvb->ring, length);
	if (!dvb->dead)
		dvb_kick(dvb);
	spin_unlock_irqrestore(&dvb->lock, flags);
	ret = length;
out:
	mutex_unlock(&dvb->read_lock);
	return ret;
}

static __poll_t dvb_poll(struct file *file, poll_table *wait)
{
	struct dvb_dev *dvb = file->private_data;
	__poll_t mask = 0;

	poll_wait(file, &dvb->wait, wait);
	if (READ_ONCE(dvb->dead))
		return EPOLLHUP | EPOLLERR;
	if (dvb_has_data(dvb))
		mask |= EPOLLIN | EPOLLRDNORM;
	return mask;
}

static const struct file_operations dvb_fops = {
	.owner = THIS_MODULE,
	.open = dvb_open,
	.release = dvb_release_file,
	.read = dvb_read,
	.poll = dvb_poll,
	.llseek = noop_llseek,
};

static ssize_t control_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct dvb_dev *dvb = dev_get_drvdata(dev);
	u32 value;
	int ret = 0;

	mutex_lock(&dvb->io_lock);
	if (dvb->dead) {
		ret = -ENODEV;
	} else {
		value = readl(dvb->regs + DVB_REG_CTRL);
		ret = sysfs_emit(buf, "0x%08x\n", value & DVB_CTRL_MASK);
	}
	mutex_unlock(&dvb->io_lock);
	return ret;
}

static ssize_t control_store(struct device *dev, struct device_attribute *attr,
			     const char *buf, size_t count)
{
	struct dvb_dev *dvb = dev_get_drvdata(dev);
	u32 value;
	int ret;

	ret = kstrtou32(buf, 0, &value);
	if (ret)
		return ret;
	if (value & ~DVB_CTRL_MASK)
		return -EINVAL;

	mutex_lock(&dvb->io_lock);
	if (dvb->dead) {
		ret = -ENODEV;
	} else {
		writel(value, dvb->regs + DVB_REG_CTRL);
		ret = count;
	}
	mutex_unlock(&dvb->io_lock);
	return ret;
}
static DEVICE_ATTR_RW(control);

struct dvb_reg_attribute {
	struct device_attribute dev_attr;
	unsigned int offset;
};

static ssize_t dvb_reg_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	struct dvb_reg_attribute *reg = container_of(attr,
						struct dvb_reg_attribute,
						dev_attr);
	struct dvb_dev *dvb = dev_get_drvdata(dev);
	u32 value;
	int ret = 0;

	mutex_lock(&dvb->io_lock);
	if (dvb->dead) {
		ret = -ENODEV;
	} else {
		value = readl(dvb->regs + reg->offset);
		ret = sysfs_emit(buf, "0x%08x\n", value);
	}
	mutex_unlock(&dvb->io_lock);
	return ret;
}

#define DVB_REG_ATTR(_name, _offset) \
	static struct dvb_reg_attribute dvb_attr_##_name = { \
		.dev_attr = __ATTR(_name, 0444, dvb_reg_show, NULL), \
		.offset = (_offset), \
	}

DVB_REG_ATTR(status, 0x04);
DVB_REG_ATTR(fcw, 0x08);
DVB_REG_ATTR(rate, 0x0c);
DVB_REG_ATTR(likelihood, 0x10);
DVB_REG_ATTR(signal_power, 0x14); /* "power" is the PM core's directory */
DVB_REG_ATTR(scale, 0x18);
DVB_REG_ATTR(header_count, 0x1c);
DVB_REG_ATTR(missed_headers, 0x20);
DVB_REG_ATTR(receiver_overruns, 0x24);
DVB_REG_ATTR(cdc_drops, 0x28);
DVB_REG_ATTR(fpga_frames, 0x2c);
DVB_REG_ATTR(last_frame, 0x30);

static ssize_t stats_show(struct device *dev, struct device_attribute *attr,
			  char *buf)
{
	struct dvb_dev *dvb = dev_get_drvdata(dev);
	unsigned long flags;
	unsigned long long received_frames, received_bytes, dropped, errors;
	unsigned int ready, inflight;

	spin_lock_irqsave(&dvb->lock, flags);
	received_frames = dvb->ring.received_frames;
	received_bytes = dvb->ring.received_bytes;
	dropped = dvb->ring.dropped_frames;
	errors = dvb->dma_errors;
	ready = dvb->ring.ready_count;
	inflight = dvb_ring_inflight(&dvb->ring);
	spin_unlock_irqrestore(&dvb->lock, flags);

	return sysfs_emit(buf,
			  "received_frames %llu\nreceived_bytes %llu\n"
			  "dropped_frames %llu\ndma_errors %llu\n"
			  "ready_frames %u\ninflight_buffers %u\n",
			  received_frames, received_bytes, dropped, errors,
			  ready, inflight);
}
static DEVICE_ATTR_RO(stats);

static struct attribute *dvb_attrs[] = {
	&dev_attr_control.attr,
	&dvb_attr_status.dev_attr.attr,
	&dvb_attr_fcw.dev_attr.attr,
	&dvb_attr_rate.dev_attr.attr,
	&dvb_attr_likelihood.dev_attr.attr,
	&dvb_attr_signal_power.dev_attr.attr,
	&dvb_attr_scale.dev_attr.attr,
	&dvb_attr_header_count.dev_attr.attr,
	&dvb_attr_missed_headers.dev_attr.attr,
	&dvb_attr_receiver_overruns.dev_attr.attr,
	&dvb_attr_cdc_drops.dev_attr.attr,
	&dvb_attr_fpga_frames.dev_attr.attr,
	&dvb_attr_last_frame.dev_attr.attr,
	&dev_attr_stats.attr,
	NULL,
};
ATTRIBUTE_GROUPS(dvb);

static void dvb_stop(struct dvb_dev *dvb)
{
	unsigned long flags;
	unsigned int i;

	mutex_lock(&dvb->io_lock);
	spin_lock_irqsave(&dvb->lock, flags);
	WRITE_ONCE(dvb->dead, true);
	spin_unlock_irqrestore(&dvb->lock, flags);
	mutex_unlock(&dvb->io_lock);
	wake_up_interruptible(&dvb->wait);
	cancel_delayed_work_sync(&dvb->retry_work);
	if (dvb->chan) {
		if (dmaengine_terminate_sync(dvb->chan)) {
			/* It may still write: rather lose the memory. */
			dev_err(dvb->dev, "cannot stop the DMA, buffers kept\n");
			get_device(&dvb->node);
			return;
		}
		dma_release_channel(dvb->chan);
		dvb->chan = NULL;
	}

	/* The DMA stands still; now wait for a read that still copies. */
	mutex_lock(&dvb->read_lock);
	for (i = 0; i < DVB_RING_SLOTS; i++) {
		if (!dvb->buffers[i].cpu)
			continue;
		dma_free_coherent(dvb->dev, DVB_RING_FRAME_SIZE,
				  dvb->buffers[i].cpu, dvb->buffers[i].dma);
		dvb->buffers[i].cpu = NULL;
	}
	mutex_unlock(&dvb->read_lock);
}

static int dvb_probe(struct platform_device *pdev)
{
	struct dma_slave_config config = { .direction = DMA_DEV_TO_MEM };
	struct resource *resource;
	struct dvb_dev *dvb;
	unsigned long flags;
	unsigned int i;
	int ret;

	resource = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!resource || resource_size(resource) < DVB_REG_WINDOW_SIZE)
		return -EINVAL;

	dvb = kzalloc(sizeof(*dvb), GFP_KERNEL);
	if (!dvb)
		return -ENOMEM;
	dvb->dev = &pdev->dev;
	spin_lock_init(&dvb->lock);
	mutex_init(&dvb->read_lock);
	mutex_init(&dvb->io_lock);
	init_waitqueue_head(&dvb->wait);
	INIT_DELAYED_WORK(&dvb->retry_work, dvb_retry);
	dvb_ring_init(&dvb->ring);
	platform_set_drvdata(pdev, dvb);

	device_initialize(&dvb->node);
	dvb->node.class = dvb_class;
	dvb->node.parent = &pdev->dev;
	dvb->node.devt = dvb_devt;
	dvb->node.groups = dvb_groups;
	dvb->node.release = dvb_device_release;
	dev_set_drvdata(&dvb->node, dvb);
	ret = dev_set_name(&dvb->node, DVB_DEVICE_NAME);
	if (ret)
		goto err;

	dvb->regs = devm_ioremap_resource(&pdev->dev, resource);
	if (IS_ERR(dvb->regs)) {
		ret = PTR_ERR(dvb->regs);
		goto err;
	}
	ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
	if (ret)
		goto err;

	dvb->chan = dma_request_chan(&pdev->dev, "rx");
	if (IS_ERR(dvb->chan)) {
		ret = PTR_ERR(dvb->chan);
		dvb->chan = NULL;
		goto err;
	}
	ret = dmaengine_slave_config(dvb->chan, &config);
	if (ret)
		goto err;

	for (i = 0; i < DVB_RING_SLOTS; i++) {
		dvb->buffers[i].owner = dvb;
		dvb->buffers[i].index = i;
		dvb->buffers[i].cpu = dma_alloc_coherent(dvb->dev,
							 DVB_RING_FRAME_SIZE,
							 &dvb->buffers[i].dma,
							 GFP_KERNEL);
		if (!dvb->buffers[i].cpu) {
			ret = -ENOMEM;
			goto err;
		}
	}

	spin_lock_irqsave(&dvb->lock, flags);
	ret = dvb_queue_free(dvb);
	spin_unlock_irqrestore(&dvb->lock, flags);
	if (ret)
		goto err;

	/* Last: from here on programs can open the device. */
	cdev_init(&dvb->cdev, &dvb_fops);
	dvb->cdev.owner = THIS_MODULE;
	ret = cdev_device_add(&dvb->cdev, &dvb->node);
	if (ret)
		goto err;

	dev_info(&pdev->dev, "%u-byte buffers, %u of them, %u DMA queued\n",
		 DVB_RING_FRAME_SIZE, DVB_RING_SLOTS, DVB_RING_DMA_TARGET);
	return 0;

err:
	dvb_stop(dvb);
	platform_set_drvdata(pdev, NULL);
	put_device(&dvb->node);
	return ret;
}

static void dvb_remove(struct platform_device *pdev)
{
	struct dvb_dev *dvb = platform_get_drvdata(pdev);

	cdev_device_del(&dvb->cdev, &dvb->node);
	dvb_stop(dvb);
	platform_set_drvdata(pdev, NULL);
	put_device(&dvb->node); /* An open file keeps its own reference. */
}

static const struct of_device_id dvb_of_match[] = {
	{ .compatible = "dvbs2,dvb-axis-1.0" },
	{ }
};
MODULE_DEVICE_TABLE(of, dvb_of_match);

static struct platform_driver dvb_driver = {
	.probe = dvb_probe,
	.remove = dvb_remove,
	.driver = {
		.name = "dvb_dma",
		.of_match_table = dvb_of_match,
	},
};

static int __init dvb_init(void)
{
	int ret;

	dvb_class = class_create(DVB_DEVICE_NAME);
	if (IS_ERR(dvb_class))
		return PTR_ERR(dvb_class);
	ret = alloc_chrdev_region(&dvb_devt, 0, 1, DVB_DEVICE_NAME);
	if (ret)
		goto err_class;
	ret = platform_driver_register(&dvb_driver);
	if (ret)
		goto err_chrdev;
	return 0;

err_chrdev:
	unregister_chrdev_region(dvb_devt, 1);
err_class:
	class_destroy(dvb_class);
	return ret;
}

static void __exit dvb_exit(void)
{
	platform_driver_unregister(&dvb_driver);
	unregister_chrdev_region(dvb_devt, 1);
	class_destroy(dvb_class);
}
module_init(dvb_init);
module_exit(dvb_exit);

MODULE_AUTHOR("cfbird");
MODULE_DESCRIPTION("TLAST-framed AXI DMA reader for dvb_axis");
MODULE_LICENSE("GPL v2");
