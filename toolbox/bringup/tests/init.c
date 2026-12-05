/*
 * The smallest PID 1 for the toolbox's QEMU boot test: it prints a marker
 * on the console and powers the VM off. Built freestanding with the kernel
 * cross compiler, which has no C library, so it makes its system calls
 * itself (aarch64 numbers).
 */
static long syscall4(long nr, long a, long b, long c, long d)
{
	register long x8 __asm__("x8") = nr;
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;

	__asm__ volatile("svc #0"
			 : "+r"(x0)
			 : "r"(x8), "r"(x1), "r"(x2), "r"(x3)
			 : "memory");
	return x0;
}

void _start(void)
{
	static const char msg[] = "\nPINNIPED-BRINGUP-BOOT-OK\n";

	syscall4(64, 1, (long)msg, sizeof(msg) - 1, 0);	/* write */
	syscall4(81, 0, 0, 0, 0);			/* sync */
	/* reboot(LINUX_REBOOT_MAGIC1, MAGIC2, LINUX_REBOOT_CMD_POWER_OFF) */
	syscall4(142, 0xfee1dead, 672274793, 0x4321fedc, 0);
	for (;;)
		;
}
