#!/bin/sh
# Builds the firmware and writes dist/tinybot-esp32-<version>.bin: one image
# of the whole flash (bootloader, partition table and app) to write at 0x0.
# The TinyBot Mac app bundles the dist folder and flashes this file.
#
# Needs the ESP Rust toolchain and espflash:
#   cargo install espup espflash && espup install
set -eu
cd "$(dirname "$0")/.."
[ -f "$HOME/export-esp.sh" ] && . "$HOME/export-esp.sh"

version=$(sed -n 's/^version *= *"\(.*\)"/\1/p' Cargo.toml | head -1)
TINYBOT_RELEASE=1 cargo build --release
mkdir -p dist
rm -f dist/tinybot-esp32-*.bin
espflash save-image --chip esp32 --merge --skip-padding \
    target/xtensa-esp32-none-elf/release/esp32-http-servo \
    "dist/tinybot-esp32-$version.bin"
ls -l dist
