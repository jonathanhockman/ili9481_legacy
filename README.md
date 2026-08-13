# ili9481 — deployable driver package

Out-of-tree DRM driver for the Inland 3.5" **TFT35** SPI display on Raspberry Pi,
packaged for repeatable installation.

> The board is advertised as an ILI9481 but the controller is actually an
> **ILI9486-class** part. The name is kept for continuity with the device tree
> binding.

## Contents

| File | Status | Purpose |
|---|---|---|
| `install.sh` | included | Installer — DKMS registration + overlay build |
| `Makefile` | included | Kernel module build rules |
| `dkms.conf` | included | DKMS package definition |
| `ili9481.c` | **add your own** | Driver source |
| `ili9481-overlay.dts` | **add your own** | Device tree overlay source |

Drop your `ili9481.c` and `ili9481-overlay.dts` into this directory before
running the installer. It refuses to proceed without them.

## Install

```bash
chmod +x install.sh
sudo ./install.sh
```

Then add the overlay to `/boot/firmware/config.txt` if the installer reports it
missing, and reboot:

```
dtparam=spi=on
dtoverlay=ili9481
```

For touch, also add:

```
dtoverlay=ads7846,cs=1,penirq=17,penirq_pull=2,speed=50000,keep_vref_on=1,swapxy=1,pmax=255,xohms=150,xmin=200,xmax=3900,ymin=200,ymax=3900
```

## What the installer does

1. **Checks prerequisites** — required files, board model, boot layout
   (handles both `/boot/firmware` and legacy `/boot`)
2. **Installs dependencies** — `dkms`, `build-essential`,
   `device-tree-compiler`, and the matching `linux-headers-$(uname -r)`
3. **Clears previous installs** — unloads the running module and deletes any
   hand-copied `.ko`, which is what causes DKMS to fail with
   *"already installed unversioned"*
4. **Registers with DKMS** — stages source to `/usr/src/ili9481-1.0.0`, then
   `add` / `build` / `install`
5. **Builds the overlay** — compiles the `.dts` with `dtc -@`, backs up any
   existing `.dtbo`, installs the new one
6. **Verifies** — `dkms status`, resolves the module path, loads it, tails
   relevant `dmesg` lines

Console output is one line per action. Full command output goes to
`/tmp/ili9481-<timestamp>.log`, and the path is printed on failure.

## Other usage

```bash
sudo ./install.sh --no-overlay   # module only, leave the overlay alone
sudo ./install.sh --uninstall    # remove module, DKMS entry, and overlay
sudo ./install.sh --help
```

Uninstall does not edit `config.txt` — remove the `dtoverlay=` line yourself.

## Why DKMS

A kernel upgrade leaves a hand-built module stranded in the old
`/lib/modules/<version>/` tree. It stops loading, and because nothing is
registered, there is no probe error — the display simply produces no `dmesg`
output at all. DKMS rebuilds the module automatically on every kernel upgrade,
which prevents that failure entirely.

Verify the automatic path works before relying on it:

```bash
sudo dkms autoinstall
dkms status
```

Bump `PACKAGE_VERSION` in `dkms.conf` whenever the driver source changes —
DKMS keys off the version directory, so edits under an unchanged version will
not be picked up.

## Verifying

```bash
dmesg | grep -i ili9481
fbset -i
```

Expected: 480×320, 16 bpp, `LineLength 640`, `rgba 5/11,6/5,5/0,0/0`.

Quick visual check — a grey ramp should render as a smooth, strictly
monotonic gradient:

```bash
python3 -c "
w,h=480,320
out=[]
for y in range(h):
    v=int(y*255/(h-1))
    px=((v>>3)<<11)|((v>>2)<<5)|(v>>3)
    out.append(px.to_bytes(2,'little')*w)
open('/dev/fb0','wb').write(b''.join(out))
"
```

Solid colour fills are *not* a useful test — they are invariant to byte order,
stride, and alignment, and `0x0000`/`0xFFFF` are byte-order palindromes, so
they render correctly even when the pixel format is wrong.

## Notes

- SPI is limited to **10 MHz**. Anything higher corrupts the image; the
  ceiling is the board's 74HC-series shift register, not the controller.
  Full-frame updates take ~246 ms at that rate.
- `mipi_dbi_spi_cmd_max_speed()` clamps transfers of 64 bytes or fewer to
  10 MHz regardless of `spi-max-frequency`, so raising the clock only ever
  affects bulk pixel data — init keeps working while the image breaks.
- Command and parameter bytes must be padded to 16-bit words for the
  SPI-to-parallel bridge; pixel data must not be. See `waveshare_command()`.
