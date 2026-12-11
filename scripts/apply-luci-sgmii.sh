#!/bin/sh
# apply-luci-sgmii.sh  (optional)
#
# Runs ON THE STICK. Adds a "Host Link Speed (SGMII)" dropdown to
# Gpon -> ONU Settings -> Advanced Configuration. The value is stored in
# uci gpon.onu.sgmii_mode and copied to the U-Boot env (sgmii_mode) on
# Save & Apply ONLY when it differs from the current env value.
#
# Usage from a host:
#   ssh root@192.168.1.10 'sh -s' < scripts/apply-luci-sgmii.sh
#
# Options (env vars):
#   DRYRUN=1  only build /tmp/gpon-config-onu.patched.lua and show the diff

set -e
export PATH=/usr/sbin:/sbin:$PATH

TARGET=${TARGET:-/usr/lib/lua/luci/model/cbi/lantiq/gpon-config-onu.lua}
TMP=${TMP:-/tmp/gpon-config-onu.patched.lua}

[ -f "$TARGET" ] || { echo "ERROR: $TARGET not found"; exit 1; }

if grep -q '"sgmii_mode"' "$TARGET"; then
	echo "Already patched: $TARGET"
	exit 0
fi

awk '
/^-- AUTOMATED RECOVERY SETTINGS$/ && !a {
	print "-- HOST LINK SPEED (added 2026-12-11)"
	print "v = s:option(ListValue, \"sgmii_mode\", translate(\"Host Link Speed (SGMII)\"), translate(\"Speed of the link to the router/switch. Written to U-Boot env only when changed. Effective after reboot.\"))"
	print "v:value(\"\", translate(\"Auto\"))"
	print "v:value(\"4\", translate(\"1G (SerDes, no autoneg)\"))"
	print "v:value(\"5\", translate(\"2.5G (autodetect)\"))"
	print "v:value(\"2\", translate(\"2.5G (SGMII, no autoneg)\"))"
	print "v.rmempty = true"
	print ""
	a = 1
}
/^\t\t"\/etc\/init.d\/monitoptic restart"$/ && !b {
	print "\t\t\"/etc/init.d/monitoptic restart\","
	print "\t\t\"m=$(/sbin/uci -q get gpon.onu.sgmii_mode); c=$(/usr/sbin/fw_printenv -n sgmii_mode 2>/dev/null); [ \\\"$m\\\" = \\\"$c\\\" ] || /usr/sbin/fw_setenv sgmii_mode $m\""
	b = 1
	next
}
{ print }
END { if (!a || !b) exit 3 }
' "$TARGET" > "$TMP" || { rc=$?; echo "ERROR: page layout not as expected (awk rc=$rc). Nothing changed."; rm -f "$TMP"; exit 3; }

lua -e "assert(loadfile('$TMP'))" || { echo "ERROR: Lua syntax check failed. Nothing changed."; exit 4; }

echo "--- added lines ---"
if diff /dev/null /dev/null >/dev/null 2>&1; then diff "$TARGET" "$TMP" || true; else grep -n 'sgmii_mode\|HOST LINK SPEED' "$TMP"; fi

if [ "$DRYRUN" = "1" ]; then
	echo "DRYRUN=1: not installing. Patched copy: $TMP"
	exit 0
fi

cp "$TMP" "$TARGET"
sync
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache

# Seed uci with the current env value so the page shows the real setting
# (this does not touch the U-Boot env).
cur=$(fw_printenv -n sgmii_mode 2>/dev/null || true)
if [ -n "$cur" ]; then
	uci set gpon.onu.sgmii_mode="$cur"
	uci commit gpon
	echo "uci gpon.onu.sgmii_mode set to current env value: $cur"
else
	echo "sgmii_mode not set in env (Auto)."
fi
echo "Done. Open Gpon -> ONU Settings -> Advanced Configuration."
