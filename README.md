# ELAN7001 (04f3:3128) fingerprint reader on Linux

ASUS VivoBook X421EA / X413EA, CachyOS/Arch, KDE Plasma 6.8.

## Hardware

| Item | Value |
| --- | --- |
| Sensor | ELAN7001 (ACPI `\_SB.PC00.SPI0.FPRT`) |
| Bus | Internal SPI (`pxa2xx-spi.3`), `/dev/spidev1.0` |
| Touchpad HID | `04f3:3128` |
| Sensor class | eFSA80SC (80x80) |
| Driver rotation quirk | `ELANSPI_90LEFT_ROTATE` |
| Physical location | Top-right corner of the touchpad |

## Root cause

1. **SPI buffer size**: the default `spidev.bufsiz=4096` splits the 16,640-byte
   fingerprint image into four transfers. The sensor then fails with
   `timed out waiting for image`.
2. **Matcher**: the default NBIS/bozorth3 matcher cannot distinguish fingers on
   the narrow swipe images produced by this sensor (`verify-no-match`, score
   `0/24`). SIGFM is required.
3. **Scan mode**: Windows behaves like a touch sensor, but the Linux `elanspi`
   driver uses a swipe state machine. Swipe slowly across the full sensor in
   either direction (bottom-to-top works too); holding the finger still is not
   enough.

## Changes

- `/etc/modprobe.d/spidev-fingerprint.conf`
  ```
  options spidev bufsiz=32768
  ```
- `/opt/elan3128/`: `rsd/libfprint` (`sigfm-0078`, 1.94.100) plus the
  `elanspi` patch in this repository.
- `/etc/systemd/system/fprintd.service.d/90-elan3128.conf`
  ```
  [Service]
  Environment=LD_LIBRARY_PATH=/opt/elan3128/lib
  ```
- `/etc/pacman.d/hooks/elan3128-check.hook` (Arch/CachyOS only, installed by
  `build.sh`): warns after a package update that breaks the patched library.
- `/etc/pam.d/sudo`: password first; an empty password falls through to
  fingerprint.
- `/etc/pam.d/plasmalogin.disabled`: saved login-fingerprint override. The
  active login stack is the stock password-only
  `/usr/lib/pam.d/plasmalogin` while waiting for Plasma Login Manager
  parallel authentication.

The system `/usr/lib/libfprint-2.so.2.0.0` is not modified. Only `fprintd`
loads the patched library.

## Usage

```bash
# Enroll (7 slow full-length swipes; bottom-to-top works too)
fprintd-enroll -f right-index-finger

# Verify
fprintd-verify -f right-index-finger "$USER"

# List enrolled fingers
fprintd-list "$USER"
```

- **sudo**: `/etc/pam.d/sudo` checks the password first; press Enter on an
  empty password prompt to fall back to fingerprint.
- **KDE lock screen**: kscreenlocker uses its `kde-fingerprint` PAM stack. A
  slow swipe unlocks the screen; no prompt is necessarily shown before the
  swipe.
- **KDE Settings -> Users -> Fingerprint**: enrollment works again after the
  fixes above.
- **Plasma Login Manager**: password-only for now. Plasma Login Manager 6.8
  cannot run password and fingerprint authentication in parallel. If a
  fingerprint attempt has started, a password typed during that attempt is
  ignored (`Existing authentication ongoing, aborting`), and PAM does not
  re-run `pam_unix`. The previous login fingerprint override is saved as
  `/etc/pam.d/plasmalogin.disabled`; the stock password-only stack is active.
  Fingerprint remains available on the KDE lock screen and for sudo. Revisit
  when a release includes KDE's parallel authentication work (upstream merge
  request !185); see [Limitations](#plasma-login-manager-68).

## Test results

- SIGFM enrollment: 7/7 stages.
- Verification: `verify-match` with scores 47622 and 3369 against threshold 100.
- sudo: password-first stack with fingerprint fallback configured.
- Lock screen: swipe unlock succeeded.
- Plasma Login Manager: password-only until the parallel authentication
  support lands upstream.

## Rebuild

Packages (Arch/CachyOS):

```bash
sudo pacman -S --needed meson ninja doctest opencv \
  glib2 libgusb libgudev pixman openssl nss polkit systemd
```

```bash
git clone --depth 1 --branch sigfm-0078 https://github.com/rsd/libfprint.git ~/src/libfprint-rsd
cd ~/src/libfprint-rsd
git apply /path/to/this/repo/elanspi-3128-sigfm.patch

meson setup build \
  --prefix=/opt/elan3128 \
  -Ddrivers=elanspi \
  -Dudev_rules=disabled \
  -Ddoc=false \
  -Dintrospection=false \
  -Dinstalled-tests=false
ninja -C build
sudo ninja -C build install
sudo systemctl restart fprintd
```

Alternatively, run `./build.sh`. Use `./build.sh --no-install` to check that the
library still builds without changing the system.

### Other distributions

The build itself is distribution-independent. Install the development packages
for meson, ninja, GLib, GUsb, libgudev, pixman, OpenSSL, NSS, polkit, systemd,
OpenCV, and doctest.

Ubuntu / Debian:

```bash
sudo apt install git meson ninja-build build-essential pkg-config \
  libglib2.0-dev libgusb-dev libgudev-1.0-dev libpixman-1-dev \
  libssl-dev libnss3-dev libpolkit-gobject-1-dev libsystemd-dev \
  libopencv-dev libdoctest-dev fprintd libpam-fprintd
```

Fedora:

```bash
sudo dnf install git meson ninja-build gcc gcc-c++ pkgconf-pkg-config \
  glib2-devel libgusb-devel libgudev-devel pixman-devel openssl-devel \
  nss-devel polkit-devel systemd-devel opencv-devel doctest-devel fprintd
```

PAM service names differ by distribution and desktop:

| Target | PAM file |
| --- | --- |
| sudo | `/etc/pam.d/sudo` |
| KDE Plasma Login Manager | `/etc/pam.d/plasmalogin` |
| KDE lock screen | `kde-fingerprint` (provided by kscreenlocker) |
| SDDM | `/etc/pam.d/sddm` |
| GDM / GNOME | `/etc/pam.d/gdm-password` or `gdm-fingerprint` |
| polkit | `/etc/pam.d/polkit-1` |

On Ubuntu/Debian, `pam-auth-update` can enable fingerprint authentication. On
Fedora, `authselect` can enable the `with-fingerprint` feature.

The `spidev.bufsiz=32768` module option is distribution-independent. If the
distribution's libfprint package does not provide the ELAN7001 spidev binding
rule, add it to `/etc/udev/rules.d/`:

```
ACTION=="add|change", SUBSYSTEM=="spi", ENV{MODALIAS}=="acpi:ELAN7001:", RUN{builtin}+="kmod load spi:spidev", RUN+="/bin/sh -c 'echo spidev > %S%p/driver_override && echo %k > %S%p/subsystem/drivers/spidev/bind'"
```

The custom library is built against libfprint 1.94.100. If the distribution's
`fprintd` uses a different libfprint ABI, rebuild from a matching source
version instead of using this exact tree.

## Limitations

This project provides local PAM authentication only (login, sudo, lock screen).
It does **not** turn the fingerprint sensor into a FIDO2/WebAuthn platform
authenticator. Browsers such as Firefox require a FIDO2 security key or an
OS-level platform authenticator for WebAuthn/passkeys; `fprintd` is not one.
The ELAN7001 sensor is an SPI device, not a FIDO HID device, and will not appear
in `fido2-token -L`.

For WebAuthn/passkey logins, use an external FIDO2 security key (USB/NFC) or a
supported platform authenticator.

### Plasma Login Manager 6.8

Plasma Login Manager 6.8 starts one serialized PAM transaction for the login
form. It does not run password and fingerprint authentication in parallel.
If fingerprint authentication has started, a password typed during that
attempt is discarded and the greeter logs `Existing authentication ongoing,
aborting`. Password-first PAM works only when no fingerprint attempt has
started, because `pam_unix` is not re-run later in the same transaction.

For this reason the login screen is currently password-only. The saved
override is `/etc/pam.d/plasmalogin.disabled`. Fingerprint authentication
remains enabled for the KDE lock screen (`kde-fingerprint`) and for sudo.

The upstream parallel authentication work is tracked in Plasma Login Manager
[merge request !185](https://invent.kde.org/plasma/plasma-login-manager/-/merge_requests/185).
As of 2026-12-27 it is still open and not part of any release, including 6.8.4.
Re-test when a release includes it, not after every Plasma update.

As currently proposed, !185 runs fingerprint authentication through its own
`plasmalogin-fingerprint` PAM service. Do not restore
`/etc/pam.d/plasmalogin.disabled` at that point: it would put `pam_fprintd` back
into the password stack and could bring the serialized-auth problem back.

## Rollback

```bash
sudo rm -f /etc/pam.d/plasmalogin.disabled  # remove the saved login fingerprint override
sudo rm -f /etc/systemd/system/fprintd.service.d/90-elan3128.conf
sudo systemctl daemon-reload
sudo systemctl restart fprintd
sudo rm -f /etc/pacman.d/hooks/elan3128-check.hook
sudo rm -rf /opt/elan3128
```

Keep `spidev.bufsiz=32768`; the stock libfprint also needs it for capture.
SIGFM templates are not compatible with stock NBIS. Delete and re-enroll after
switching back:

```bash
fprintd-delete "$USER" -f right-index-finger
```

## Notes

- If a `fprintd` or `libfprint` update changes the ABI, rebuild `/opt/elan3128`.
- The library links against OpenCV, whose soname changes with minor releases, so
  an OpenCV update can stop `fprintd` from starting. For example, after OpenCV
  5.0 -> 5.1 the journal shows `libopencv_features.so.500: cannot open shared
  object file`. Run `./build.sh` to relink; enrolled fingers are not deleted.
  On Arch/CachyOS the pacman hook prints a warning when this happens. To check
  manually (no output means OK):
  ```bash
  ldd /opt/elan3128/lib/libfprint-2.so.2 | grep 'not found'
  ```
- After a kernel or `spidev` update, verify that
  `cat /sys/module/spidev/parameters/bufsiz` returns `32768`.
- A short or fast swipe can produce `enroll-swipe-too-short`; swipe slowly
  across the full sensor. Both swipe directions work; bottom-to-top is fine and
  often more comfortable.
