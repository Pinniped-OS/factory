// SPDX-License-Identifier: GPL-2.0
/*
 * /proc/config.gz for a kernel built without CONFIG_IKCONFIG_PROC.
 *
 * Android requires that file of every kernel it runs on, and its framework
 * stops without it. Fedora ships the same text as a file beside the modules
 * instead. This module serves a gzip of that file (config.gz, made by
 * build-linux.sh for the kernel the module is built for) at the path Android
 * reads.
 */
#include <linux/fs.h>
#include <linux/init.h>
#include <linux/module.h>
#include <linux/proc_fs.h>

asm(".pushsection .rodata, \"a\"\n"
    "pinniped_ikconfig_start:\n"
    ".incbin \"config.gz\"\n"
    "pinniped_ikconfig_end:\n"
    ".popsection\n");
extern const char pinniped_ikconfig_start[], pinniped_ikconfig_end[];

static ssize_t ikconfig_read(struct file *file, char __user *buf, size_t len,
			     loff_t *offset)
{
	return simple_read_from_buffer(buf, len, offset, pinniped_ikconfig_start,
				       pinniped_ikconfig_end - pinniped_ikconfig_start);
}

static const struct proc_ops ikconfig_ops = {
	.proc_read = ikconfig_read,
	.proc_lseek = default_llseek,
};

static int __init ikconfig_init(void)
{
	struct proc_dir_entry *entry;

	entry = proc_create("config.gz", S_IFREG | 0444, NULL, &ikconfig_ops);
	if (!entry)
		return -ENOMEM;
	proc_set_size(entry, pinniped_ikconfig_end - pinniped_ikconfig_start);
	return 0;
}

static void __exit ikconfig_exit(void)
{
	remove_proc_entry("config.gz", NULL);
}

module_init(ikconfig_init);
module_exit(ikconfig_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("/proc/config.gz from the kernel's packaged config");
