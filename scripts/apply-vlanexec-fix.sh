#!/bin/sh
# apply-vlanexec-fix.sh
#
# Runs ON THE STICK (busybox ash). Patches /opt/lantiq/bin/vlanexec.sh so that
# resetreboottry() writes the U-Boot env only once per script run instead of
# on every loop iteration while the ONU is in O5.
#
# Usage from a host:
#   ssh root@192.168.1.10 'sh -s' < scripts/apply-vlanexec-fix.sh
#
# Options (env vars):
#   FORCE=1   apply even if the ONU is currently in O5 (not recommended)
#   DRYRUN=1  only build /tmp/vlanexec.patched.sh and show the diff

set -e

TARGET=${TARGET:-/opt/lantiq/bin/vlanexec.sh}
TMP=${TMP:-/tmp/vlanexec.patched.sh}
ONU=${ONU:-/opt/lantiq/bin/onu}

[ -f "$TARGET" ] || { echo "ERROR: $TARGET not found (not a vlanexec-based firmware?)"; exit 1; }

if grep -q 'reboottryresetdone' "$TARGET"; then
	echo "Already patched: $TARGET"
	exit 0
fi

state=$($ONU ploamsg 2>/dev/null | cut -b 24)
echo "PLOAM state: O${state:-?}"
if [ "$state" = "5" ] && [ "$FORCE" != "1" ]; then
	echo "ERROR: ONU is in O5. Flash is busy with env writes and the copy may hang."
	echo "       Unplug the fiber, power-cycle the stick, then run this again (or set FORCE=1)."
	exit 2
fi

awk '
/^resetreboottry\(\) \{$/ {
	print
	if ((getline line) > 0) {
		if (line ~ /^\tfw_setenv reboottry 0$/) {
			print "\t# patched 2026-12-11: write flash only once per run, not every loop (flash wear / I/O errors)"
			print "\tif [ \"$reboottryresetdone\" != \"1\" ]; then"
			print "\t\tfw_setenv reboottry 0"
			print "\t\treboottryresetdone=1"
			print "\tfi"
			patched = 1
		} else {
			print line
		}
	}
	next
}
{ print }
END { if (!patched) exit 3 }
' "$TARGET" > "$TMP" || { rc=$?; echo "ERROR: resetreboottry() not in the expected form (awk rc=$rc). Nothing changed."; rm -f "$TMP"; exit 3; }

sh -n "$TMP" || { echo "ERROR: patched script fails syntax check. Nothing changed."; exit 4; }

echo "--- patched function ---"
if diff /dev/null /dev/null >/dev/null 2>&1; then diff "$TARGET" "$TMP" || true; else grep -n -A6 '^resetreboottry() {' "$TMP"; fi

if [ "$DRYRUN" = "1" ]; then
	echo "DRYRUN=1: not installing. Patched copy: $TMP"
	exit 0
fi

echo "original md5: $(md5sum "$TARGET" | cut -d' ' -f1)"
cp "$TMP" "$TARGET"
chmod 755 "$TARGET"
sync
echo "patched  md5: $(md5sum "$TARGET" | cut -d' ' -f1)"

# Restart the running instance; procd (iop.sh, respawn) starts the patched one.
old=$(ps w | grep '[v]lanexec.sh' | awk '{print $1}')
if [ -n "$old" ]; then
	kill $old
	echo "Stopped vlanexec.sh (pid $old); procd will respawn it."
	sleep 6
fi
new=$(ps w | grep '[v]lanexec.sh' | awk '{print $1}')
if [ -n "$new" ]; then
	echo "vlanexec.sh running (pid $new)."
else
	echo "WARNING: vlanexec.sh not running yet. Check with: ps w | grep vlanexec"
	echo "         or start it: /etc/init.d/iop.sh restart"
fi
echo "Done."
