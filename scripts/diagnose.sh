#!/bin/sh
# diagnose.sh
#
# Runs ON THE STICK. Prints, every 3 seconds, the PLOAM state, load, whether
# fw_setenv is running, SPI kernel thread CPU and the count of flash read errors.
# Start it while the fiber is out, then plug the fiber and watch what happens
# when the ONU reaches O5. Stop with Ctrl-C.
#
# Usage from a host (keeps streaming even if the stick's userspace stalls later):
#   ssh root@192.168.1.10 'sh -s' < scripts/diagnose.sh

ONU=/opt/lantiq/bin/onu
while true; do
	ploam=$($ONU ploamsg 2>/dev/null | cut -b 24)
	fwset=$(ps w | grep -c '[f]w_setenv')
	spi=$(top -b -n1 | awk '/\[spi0\]/ {print $7; exit}')
	ioerr=$(dmesg | grep -ciE 'I/O error|SQUASHFS error')
	echo "$(date +%T) up:$(cut -d' ' -f1 /proc/uptime) load:$(cut -d' ' -f1-3 /proc/loadavg) ploam:O${ploam:-?} fw_setenv:$fwset spi0:${spi:-0} ioerr:$ioerr"
	sleep 3
done
