#!/bin/sh
# Builds the firmware and writes dist/tinybot-esp32-<version>.bin: one image
# of the whole flash (bootloader, partition table and app) to write at 0x0.
# The TinyBot Mac app bundles the dist folder and flashes this file.
#
# The compiler version matters: built with the ESP Rust toolchain 1.100 the
# firmware hangs before its first line and the board restarts forever. Use
# 1.93.0.0, installed under its own name so a newer "esp" can sit beside it:
#   cargo install espup espflash
#   espup install --targets esp32 --toolchain-version 1.93.0.0 --name esp193
# After building, flash the image to a board and check that it starts (it
# prints "TinyBot firmware <version>") before publishing it.
set -eu
cd "$(dirname "$0")/.."
toolchain=${TINYBOT_ESP_TOOLCHAIN:-esp193}
home="${RUSTUP_HOME:-$HOME/.rustup}/toolchains/$toolchain"
if [ ! -d "$home" ]; then
    echo "ESP Rust toolchain '$toolchain' is not installed. Run:" >&2
    echo "  espup install --targets esp32 --toolchain-version 1.93.0.0 --name $toolchain" >&2
    exit 1
fi
# The linker (xtensa-esp32-elf-gcc) ships inside the toolchain folder.
for bin in "$home"/xtensa-esp-elf/*/xtensa-esp-elf/bin; do PATH="$bin:$PATH"; done
export PATH RUSTUP_TOOLCHAIN="$toolchain"

version=$(sed -n 's/^version *= *"\(.*\)"/\1/p' Cargo.toml | head -1)
TINYBOT_RELEASE=1 cargo build --release
mkdir -p dist
rm -f dist/tinybot-esp32-*.bin
espflash save-image --chip esp32 --merge --skip-padding \
    target/xtensa-esp32-none-elf/release/esp32-http-servo \
    "dist/tinybot-esp32-$version.bin"
ls -l dist
