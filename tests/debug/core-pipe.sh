#!/bin/bash
# The kernel runs this as root, outside the guest, with the core on stdin.
mkdir -p /var/tmp/cores
exec head -c 6000000000 >"/var/tmp/cores/core.$2.$1"
