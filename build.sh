#!/usr/bin/env bash
set -euo pipefail

# Rebuild the SIGFM-enabled libfprint for ELAN7001 / 04f3:3128.
# Usage: ./build.sh [--no-install] [source-dir]
# Default source dir: ~/src/libfprint-rsd
# --no-install: build and check only; no sudo, no system changes.

INSTALL=1
if [ "${1:-}" = "--no-install" ]; then
  INSTALL=0
  shift
fi

SRC="${1:-$HOME/src/libfprint-rsd}"
HERE="$(cd "$(dirname "$0")" && pwd)"
PATCH="$HERE/elanspi-3128-sigfm.patch"
PREFIX="/opt/elan3128"
REPO="https://github.com/rsd/libfprint.git"
BRANCH="sigfm-0078"

if ! command -v meson >/dev/null || ! command -v ninja >/dev/null; then
  echo "meson and ninja are required." >&2
  if command -v pacman >/dev/null; then
    echo "Install them with: sudo pacman -S --needed meson ninja doctest opencv" >&2
  elif command -v apt >/dev/null; then
    echo "Install them with: sudo apt install meson ninja-build libopencv-dev libdoctest-dev" >&2
  elif command -v dnf >/dev/null; then
    echo "Install them with: sudo dnf install meson ninja-build opencv-devel doctest-devel" >&2
  else
    echo "Install meson, ninja, OpenCV, and doctest development packages for your distribution." >&2
  fi
  exit 1
fi

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 --branch "$BRANCH" "$REPO" "$SRC"
fi

cd "$SRC"

# The rsd fork already contains the 04f3:3128 entry with ELANSPI_90LEFT_ROTATE.
if ! grep -q '0x3128' libfprint/drivers/elanspi.h; then
  echo "error: this source tree has no 0x3128 entry; check libfprint/drivers/elanspi.h" >&2
  exit 1
fi

if git apply --check "$PATCH" 2>/dev/null; then
  git apply "$PATCH"
elif git apply --reverse --check "$PATCH" 2>/dev/null; then
  echo "Patch is already applied."
else
  echo "error: $PATCH does not apply to $SRC; not building an unpatched library" >&2
  exit 1
fi

rm -rf build
meson setup build \
  --prefix="$PREFIX" \
  -Ddrivers=elanspi \
  -Dudev_rules=disabled \
  -Ddoc=false \
  -Dintrospection=false \
  -Dinstalled-tests=false

ninja -C build

# fprintd cannot start if any dependency of the library is unresolved.
LIB="build/libfprint/libfprint-2.so.2"
if ! LINKS="$(ldd "$LIB")" || grep -q 'not found' <<<"$LINKS"; then
  echo "error: $LIB has unresolved libraries:" >&2
  grep 'not found' <<<"$LINKS" >&2 || true
  exit 1
fi

if [ "$INSTALL" -eq 0 ]; then
  echo "Build OK (not installed): $SRC/$LIB"
  exit 0
fi

sudo ninja -C build install
if command -v pacman >/dev/null; then
  sudo install -Dm644 "$HERE/elan3128-check.hook" /etc/pacman.d/hooks/elan3128-check.hook
fi
sudo systemctl restart fprintd

echo
echo "Done. Verify with:"
echo "  cat /sys/module/spidev/parameters/bufsiz   # 32768"
echo "  fprintd-list \"\$USER\""
