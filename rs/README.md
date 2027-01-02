# tinybot-rs

Async Rust BLE client and CLI for TinyBot's ESP32 board. Runs on Linux (BlueZ) and macOS (CoreBluetooth) via `btleplug`. The wire protocol mirrors [esp32/src/ble.rs](../esp32/src/ble.rs).

## Install

As a library, without the CLI's dependencies:

```toml
[dependencies]
tinybot-rs = { git = "https://github.com/syousif94/tinybot", default-features = false }
```

As a command-line tool (installs `esp32-bot`):

```sh
cargo install --git https://github.com/syousif94/tinybot tinybot-rs
```

## Setup

- **Linux**: `sudo apt install libdbus-1-dev pkg-config` and a running `bluetoothd`. Your user needs access to BlueZ over D-Bus (usually the `bluetooth` group).
- **macOS**: the first run asks for Bluetooth permission for your terminal app (System Settings → Privacy & Security → Bluetooth). macOS hides MAC addresses, so `--device` takes the bot name or the peripheral UUID shown by `scan`.

## CLI

```sh
cargo run --release -- scan
cargo run --release -- battery
cargo run --release -- drive 0 0.5 --for 2000     # x=turn, y=throttle
cargo run --release -- motors 40 40 40 40 --for 1000
cargo run --release -- teleop --speed 0.4
cargo run --release -- st list
cargo run --release -- st state
cargo run --release -- st move 1 2048 --speed 1000
cargo run --release -- st wheel 1 -800
cargo run --release -- mt track 1 && cargo run --release -- mt jog 1 90
cargo run --release -- mt status 1
cargo run --release -- mt open 1                  # gripper: go to min mark
cargo run --release -- mt grip 1 --load 400       # close until 40% load, then hold
cargo run --release -- telemetry
cargo run --release -- wifi MySSID MyPassword
```

`-d/--device` selects a bot by name, MAC address (Linux) or peripheral UUID (macOS). Without it, the CLI connects to the bot with the strongest signal.

In `teleop`, if your terminal supports the kitty keyboard protocol (kitty, WezTerm, foot, Ghostty), the bot drives only while a key is held. In other terminals, the last direction key latches until you press space.

## Library

```rust
use tinybot_rs::{Bot, ServoCmd};
use std::time::Duration;

let bot = Bot::connect(None, Duration::from_secs(10)).await?;
bot.drive(0.0, 0.5).await?;           // re-sent every 200 ms to satisfy the 500 ms watchdog
tokio::time::sleep(Duration::from_secs(1)).await;
bot.stop().await?;
bot.servo(ServoCmd::Move { id: 1, pos: 2048, speed: 1000 }).await?;
let state = bot.servo_state(1).await?;
let mut events = bot.events().await?;  // Telemetry / ServoList / Motors notifications
bot.disconnect().await?;
```
