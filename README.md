# MA5671A modded firmware: stick hangs in O5 (flash I/O errors) — fix

Fix for Huawei **MA5671A** GPON SFP sticks running the community-modded
OpenWrt 14.07 "Lantiq Edition for GPON" firmware that ships
`/opt/lantiq/bin/vlanexec.sh` ("written by kenny", 2021).

> **Türkçe özet:** Çubuk GPON'a bağlanınca (O5) `vlanexec.sh` her 5–15 saniyede bir
> `fw_setenv reboottry 0` ile flash'a yazıyor. Flash meşgul olunca web arayüzü ve shell
> `Input/output error` verip donuyor. Zamanla flash yıprandıkça sorun büyüyor.
> Düzeltme, bu yazmanın açılış başına bir kez yapılmasını sağlıyor.
> Uygulama: fiberi çıkar, çubuğu çıkarıp tak, `scripts/apply-vlanexec-fix.sh`'ı çalıştır, fiberi tak.

## Symptoms

- Everything works while the fiber is **unplugged** (PLOAM state O1).
- Some time after the ONU reaches **O5**:
  - LuCI times out, or returns `Unable to launch the requested CGI program: /www/cgi-bin/luci: Input/output error`.
  - SSH accepts the login, but the shell runs nothing. Even `reboot` does nothing, and the session drops after about 90 s.
  - Ping and TCP handshakes to the stick still work, and so does internet traffic, because the data path is in hardware.
- `dmesg` shows `SQUASHFS error: Unable to read page ...` and `end_request: I/O error, dev mtdblock4 ...`.
- It used to work fine and got worse over time.

## Root cause

While the ONU is in O5, the main loop of `vlanexec.sh` runs every 5 s (every 15 s after
20 rounds). Each round calls:

```sh
resetreboottry() {
	fw_setenv reboottry 0
}
```

`fw_setenv` rewrites the U-Boot env, which means erasing and writing a 64 KiB sector on the
SPI NOR flash. It does this **unconditionally**, even though the value is already 0.

- While the sector is being erased the SPI bus is busy. `fw_setenv` sits in `D` state and the `[spi0]`
  kernel thread uses 30–50 % CPU.
- Meanwhile, reads from the squashfs rootfs (`mtdblock4`) fail with I/O errors. Every
  process that needs to page in code or read a file hangs or fails.
- That is roughly 5,700 erase cycles a day, more than 2 million a year, on the same sector.
  Typical NOR endurance is about 100k cycles, so erases slow down as the sector wears. That would
  explain why the problem appears months or years after flashing. This is a likely explanation, not
  a proven one.

`scripts/diagnose.sh` shows all of this live (see below).

## Fix

`resetreboottry()` now writes the env only once per script run, the first time it is called:

```sh
resetreboottry() {
	# patched 2026-12-11: write flash only once per run, not every loop (flash wear / I/O errors)
	if [ "$reboottryresetdone" != "1" ]; then
		fw_setenv reboottry 0
		reboottryresetdone=1
	fi
}
```

The original intent is kept: after a successful O5, `reboottry` is reset to 0 for the
auto-reboot logic. The patched file lives in the jffs2 overlay. The squashfs original is
untouched, so reverting is a single `rm`.

Optional: `scripts/apply-luci-sgmii.sh` adds a **Host Link Speed (SGMII)** dropdown to LuCI.
See [Optional: link speed in LuCI](#optional-link-speed-in-luci).

## Requirements

- MA5671A with the modded firmware above. Check that `/opt/lantiq/bin/vlanexec.sh` exists and
  that `/etc/init.d/iop.sh` starts it.
- Root SSH to the stick. The default address is `192.168.1.10`; your router needs a route or an
  address in `192.168.1.0/24` to reach it.
- `ssh root@192.168.1.10` must give a **working** shell, so apply the fix right after a fresh boot
  with the fiber unplugged (see below).

## How to apply

1. **Unplug the fiber** from the stick.
2. **Power-cycle the stick.** Pull it out of the SFP cage, wait about 10 s and push it back in. Wait about
   1–1.5 min for it to boot. With the fiber out it stays in O1, so `vlanexec.sh` does not write and the
   flash is idle.
3. Check that the shell works:
   ```sh
   ssh root@192.168.1.10 'cat /proc/uptime; /opt/lantiq/bin/onu ploamsg'
   ```
4. Optionally do a dry run. It builds the patched file in `/tmp` and prints the change without installing anything:
   ```sh
   ssh root@192.168.1.10 'DRYRUN=1 sh -s' < scripts/apply-vlanexec-fix.sh
   ```
5. Apply:
   ```sh
   ssh root@192.168.1.10 'sh -s' < scripts/apply-vlanexec-fix.sh
   ```
   The script:
   - refuses to run if the ONU is in O5 (override with `FORCE=1`, not recommended);
   - is idempotent: it exits with "Already patched" if the fix is already there;
   - only patches if `resetreboottry()` has exactly the expected form, and otherwise changes nothing;
   - syntax-checks the result, installs it, and kills the running `vlanexec.sh` so procd
     respawns the patched one.
6. **Plug the fiber back in** and verify (next section).

Expected checksums for the firmware this was tested on (your build may differ, which is fine;
the script patches by content, not by checksum):

| File | Original md5 | Patched md5 |
|---|---|---|
| `/opt/lantiq/bin/vlanexec.sh` | `bf69fb69a5e931fbae6290a879321297` | `62a9134e74022f8e1fd03ee50157a61b` |
| `/usr/lib/lua/luci/model/cbi/lantiq/gpon-config-onu.lua` | `5e6b6ad23bfc471eef339b0abff644d7` | `e210442da6e20d1fd71f27004a16f125` |

## Verify

Start the live monitor **before** plugging the fiber, then plug it in:

```sh
ssh root@192.168.1.10 'sh -s' < scripts/diagnose.sh
```

Before the fix you see this once the ONU reaches O5:

```
... ploam:O5 fw_setenv:1 spi0:44% ioerr:12
```

After the fix `fw_setenv` should appear at most once right after O5, `spi0` should stay
near 0 and `ioerr` should stay 0. LuCI should keep responding:

```sh
curl -s -o /dev/null -w '%{http_code} %{time_total}s\n' http://192.168.1.10/cgi-bin/luci
```

## Revert

```sh
ssh root@192.168.1.10 'rm /overlay/opt/lantiq/bin/vlanexec.sh /overlay/usr/lib/lua/luci/model/cbi/lantiq/gpon-config-onu.lua; sync; reboot'
```

This removes the overlay copies, so the original squashfs files come back after the reboot. Remove only
the file you want to revert.

## Optional: link speed in LuCI

The stick's host-side SerDes mode comes from the U-Boot env variable `sgmii_mode`, which
`/lib/falcon.sh` and `/etc/init.d/lan.sh` read at boot:

| `sgmii_mode` | Mode |
|---|---|
| unset | Auto (TBI autodetect) |
| `1` | SGMII, speed auto |
| `2` | SGMII, 2.5G, no autoneg |
| `3` / `4` | SerDes 1G |
| `5` | TBI autodetect, 2.5G |

If this variable is lost, the stick falls back to Auto. That can happen if the env gets rewritten
while the flash is misbehaving, which is exactly what the bug above causes. On a router port fixed at
2.5G (for example MikroTik `speed=2.5G-baseX`, auto-negotiation off) there is then **no link**. The
stick looks bricked: `sfp-tx-fault: yes` and no EEPROM data. To bring it back, set the router port
to 1G temporarily, log in, and run `fw_setenv sgmii_mode 5`.

To manage this from the web UI:

```sh
ssh root@192.168.1.10 'sh -s' < scripts/apply-luci-sgmii.sh
```

This adds **Gpon → ONU Settings → Advanced Configuration → Host Link Speed (SGMII)**:
- The value is stored in uci `gpon.onu.sgmii_mode`, seeded from the current env.
- On Save & Apply it is written to the env **only if it differs**, so saving does not wear the flash.
- The new speed takes effect after a reboot. Match the router port speed.

## Notes

- There is no reliable remote reboot while the stick is hung, because `reboot` itself hangs. Power-cycle it
  by reseating it in the SFP cage.
- If the stick keeps showing I/O errors after this fix, its flash may already be degraded.
  Consider replacing it.
- `patches/` contains unified diffs of both changes for reference or manual application.
- Tested on: MA5671A, U-Boot 2011.12-lantiq-gpon-1.2.24, "OpenWrt SFP 7.5.3" (14.07_ltq),
  busybox ash/awk on the stick. Also tested locally with BSD awk.

## Files

```
scripts/apply-vlanexec-fix.sh   main fix (run on the stick via ssh 'sh -s')
scripts/apply-luci-sgmii.sh     optional LuCI link-speed dropdown
scripts/diagnose.sh             live monitor: PLOAM state, fw_setenv, spi0 CPU, I/O errors
patches/*.patch                 reference diffs
```

No warranty. You are modifying an ISP-facing device; keep a way to restore internet
(for example the ISP's own ONT) at hand.
