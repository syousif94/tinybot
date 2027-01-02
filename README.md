# TinyBot

A fully 3D printable robot with two arms, a lifting spine and a wheeled base. The body is printed; the motors and hardware are cheap, off-the-shelf parts. An iPhone can be its brain.

**[Website](https://tinybot.sammyy.dev)** · **[Download the Mac app](https://tinybot.sammyy.dev/download/mac)** · **[Releases](https://github.com/syousif94/tinybot/releases)**

[![TinyBot drawn after the Vitruvian Man, 544 mm tall and 690 mm across](docs/images/hero.jpg)](https://tinybot.sammyy.dev)

## The robot

The body is made of 14 unique printed parts. Serial-bus servos (ST3215) move the joints, DC motors drive the wheels, and an ESP32 board controls them all.

![Exploded blueprint view of the printed parts](docs/images/parts.jpg)

## The app

One app for iPhone, iPad and Mac. It is either the robot's **brain** or its **controller**.

- **Brain**: an iPhone or iPad with LiDAR rides on the robot and connects to the board over Bluetooth. It maps the room, plans paths around obstacles, explores on its own and follows people.
- **Controller**: another iPhone, iPad or Mac pairs with the brain by QR code. It shows the live camera and map, and drives with a joystick, by tapping waypoints, or by telling the robot where to go in chat.

### 3D model editor

Import a GLB of your robot, group its parts into joints, set how each one moves and link it to a servo. Drag a hand and inverse kinematics poses the rest of the arm, checking for collisions as it goes. Dragging is a preview and never moves the real motors.

![The 3D model editor on iPad with the right wrist selected](docs/images/model-editor.jpg)

### Choose your AI

Navigation commands in chat can run on Apple Intelligence on the device, Claude, OpenRouter, [Intelligram](https://intelligram.org), or a model server on your own network such as LM Studio or Ollama.

<p>
  <img src="docs/images/ai-model.jpg" width="300" alt="The AI Model screen, with a card for each provider">
  <img src="docs/images/iphone-editor.jpg" width="300" alt="The 3D model editor on iPhone">
</p>

## Try it in the browser

The [website](https://tinybot.sammyy.dev) has a model you can pose by dragging its joints, and a simulated room where you can click things to direct a robot.

![Simulated TinyBots tidying and sweeping a room](docs/images/simulation.jpg)

![Posing TinyBot by dragging its wrists](docs/images/kinematics.jpg)

## Getting started

**Mac app** (Apple silicon): [download the latest release](https://tinybot.sammyy.dev/download/mac). It keeps itself up to date, and flashes the board's firmware over USB from **Settings › Firmware**.

**iPhone and iPad app** (iOS 26.1 or later): build it with Xcode. Open `ios/TinyBot.xcodeproj`, choose your signing team and run. The brain's mapping needs a device with LiDAR.

**Firmware**: flash the prebuilt image with the Mac app, or with [espflash](https://github.com/esp-rs/espflash):

```sh
espflash write-bin 0x0 esp32/dist/tinybot-esp32-0.2.1.bin
```

The board starts in Bluetooth mode. It can also join Wi-Fi and be controlled over a [REST API](esp32/API.md).

**Website**:

```sh
cd site
npm install
npm run dev
```

## What's in this repo

| Folder | What it is |
| --- | --- |
| [`ios/`](ios/README.md) | The iPhone, iPad and Mac app, in Swift: mapping, navigation, remote control and the model editor |
| [`esp32/`](esp32/README.md) | The board's firmware, in Rust, with wiring, Bluetooth and [HTTP API](esp32/API.md) docs |
| [`rs/`](rs/README.md) | `tinybot-rs`, a Rust Bluetooth client library and command-line tool for the board, for Linux and macOS |
| [`site/`](site/README.md) | [tinybot.sammyy.dev](https://tinybot.sammyy.dev), a Cloudflare Worker |
| `scripts/` | The Mac release script |
