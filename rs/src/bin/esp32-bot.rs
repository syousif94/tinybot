use std::io::{Write, stdout};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand, ValueEnum};
use crossterm::event::{
    Event as TermEvent, EventStream, KeyCode, KeyEvent, KeyEventKind, KeyModifiers,
    KeyboardEnhancementFlags, PopKeyboardEnhancementFlags, PushKeyboardEnhancementFlags,
};
use crossterm::{execute, terminal};
use futures::StreamExt;
use tinybot_rs::{Bot, Event, ServoCmd, Telemetry, protocol};

#[derive(Parser)]
#[command(version, about = "Drive the esp32-bot over Bluetooth LE")]
struct Cli {
    /// Bot name, MAC address (Linux) or peripheral UUID (macOS). Defaults to the strongest signal.
    #[arg(short, long, global = true)]
    device: Option<String>,
    /// Scan / connect timeout in seconds.
    #[arg(short, long, global = true, default_value_t = 10.0)]
    timeout: f32,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// List nearby bots.
    Scan,
    /// Read battery level.
    Battery,
    /// Set raw motor powers (-100..=100) for a while, then stop.
    Motors {
        #[arg(allow_negative_numbers = true)]
        a: i8,
        #[arg(allow_negative_numbers = true)]
        b: i8,
        #[arg(allow_negative_numbers = true, default_value_t = 0)]
        c: i8,
        #[arg(allow_negative_numbers = true, default_value_t = 0)]
        d: i8,
        #[arg(long = "for", default_value_t = 1000, value_name = "MS")]
        for_ms: u64,
    },
    /// Joystick drive: x = turn (+right), y = throttle (+forward), -1..=1.
    Drive {
        #[arg(allow_negative_numbers = true)]
        x: f32,
        #[arg(allow_negative_numbers = true)]
        y: f32,
        #[arg(long = "for", default_value_t = 1000, value_name = "MS")]
        for_ms: u64,
    },
    /// Stop all motors.
    Stop,
    /// ST3215 bus servo commands.
    #[command(subcommand)]
    St(St),
    /// Multi-turn axis commands.
    #[command(subcommand)]
    Mt(Mt),
    /// Store WiFi credentials on the bot.
    Wifi { ssid: String, password: String },
    /// Print telemetry notifications until Ctrl-C.
    Telemetry,
    /// Keyboard driving (WASD / arrows, space = stop, +/- = speed, q/Esc = quit).
    Teleop {
        /// Initial speed 0..=1.
        #[arg(long, default_value_t = 0.5)]
        speed: f32,
    },
}

#[derive(Subcommand)]
enum St {
    /// List discovered servo IDs.
    List,
    /// Rescan the bus.
    Rescan {
        #[arg(long, default_value_t = 1)]
        from: u8,
        #[arg(long, default_value_t = 20)]
        to: u8,
    },
    Ping { id: u8 },
    /// Read position, load, voltage, temperature and torque (all servos if no id).
    State { id: Option<u8> },
    /// Move to an absolute position (0..=4095).
    Move {
        id: u8,
        pos: u16,
        #[arg(long, default_value_t = 1000)]
        speed: u16,
    },
    /// Move every discovered servo to a position.
    MoveAll {
        pos: u16,
        #[arg(long, default_value_t = 1000)]
        speed: u16,
        #[arg(long, default_value_t = 50)]
        acc: u8,
    },
    Torque { id: u8, state: OnOff },
    /// Calibrate the current position as center.
    Center { id: u8 },
    /// Continuous rotation at a speed (-4095..=4095).
    Wheel {
        id: u8,
        #[arg(allow_negative_numbers = true)]
        speed: i16,
        #[arg(long, default_value_t = 50)]
        acc: u8,
    },
    /// Switch back to position mode.
    ServoMode { id: u8 },
    SetId { current: u8, new: u8 },
}

#[derive(Subcommand)]
enum Mt {
    /// Start multi-turn tracking.
    Track { id: u8 },
    /// Relative move in degrees.
    Jog {
        id: u8,
        #[arg(allow_negative_numbers = true)]
        degrees: f32,
    },
    /// Mark the current position as the min or max limit.
    Mark { id: u8, limit: Limit },
    /// Go to a percentage between the marked limits.
    GotoPct {
        id: u8,
        percent: f32,
        /// 0 = firmware default.
        #[arg(long, default_value_t = 0)]
        speed: u16,
    },
    /// Go to an absolute multi-turn angle in degrees.
    GotoAngle {
        id: u8,
        #[arg(allow_negative_numbers = true)]
        degrees: f32,
    },
    Stop { id: u8 },
    /// Run continuously in a direction until stopped.
    Run {
        id: u8,
        dir: Dir,
        /// 0 = firmware default.
        #[arg(long, default_value_t = 0)]
        speed: u16,
    },
    /// Print axis status.
    Status { id: u8 },
    /// Gripper: go to the open (min) mark.
    Open {
        id: u8,
        /// 0 = firmware default.
        #[arg(long, default_value_t = 0)]
        speed: u16,
    },
    /// Gripper: close toward `percent` (100 = max mark) and hold once the
    /// jaws meet resistance.
    Grip {
        id: u8,
        #[arg(default_value_t = 100.0)]
        percent: f32,
        /// Contact threshold and hold torque cap, 0..=1000 (0 = firmware default).
        #[arg(long, default_value_t = 0)]
        load: u16,
    },
}

#[derive(Clone, Copy, ValueEnum)]
enum OnOff {
    On,
    Off,
}

#[derive(Clone, Copy, ValueEnum)]
enum Limit {
    Min,
    Max,
}

#[derive(Clone, Copy, ValueEnum)]
enum Dir {
    Fwd,
    Rev,
}

fn decideg(deg: f32) -> i32 {
    (deg * 10.0).round() as i32
}

#[tokio::main]
async fn main() -> Result<()> {
    let cli = Cli::parse();
    let timeout = Duration::from_secs_f32(cli.timeout);

    if let Cmd::Scan = cli.cmd {
        let found = tinybot_rs::scan(timeout.min(Duration::from_secs(5))).await?;
        if found.is_empty() {
            println!("no bots found");
        }
        for d in found {
            println!(
                "{}  {}  rssi {}",
                d.id,
                d.name.as_deref().unwrap_or("?"),
                d.rssi.map_or("?".into(), |r| r.to_string())
            );
        }
        return Ok(());
    }

    let bot = Bot::connect(cli.device.as_deref(), timeout)
        .await
        .context("connecting to bot")?;
    eprintln!("connected to {} ({})", bot.name().unwrap_or("?"), bot.id());

    let result = run(&bot, cli.cmd).await;
    let disconnected = bot.disconnect().await;
    result?;
    Ok(disconnected?)
}

async fn run(bot: &Bot, cmd: Cmd) -> Result<()> {
    match cmd {
        Cmd::Scan => unreachable!(),
        Cmd::Battery => {
            let b = bot.battery().await?;
            println!("{}%  {:.2} V", b.percent, b.millivolts as f32 / 1000.0);
        }
        Cmd::Motors { a, b, c, d, for_ms } => {
            bot.set_motors([a, b, c, d]).await?;
            hold(bot, for_ms).await?;
        }
        Cmd::Drive { x, y, for_ms } => {
            bot.drive(x, y).await?;
            hold(bot, for_ms).await?;
        }
        Cmd::Stop => bot.stop().await?,
        Cmd::St(st) => run_st(bot, st).await?,
        Cmd::Mt(mt) => run_mt(bot, mt).await?,
        Cmd::Wifi { ssid, password } => {
            bot.set_wifi(&ssid, &password).await?;
            println!("credentials sent");
        }
        Cmd::Telemetry => {
            let mut events = bot.events().await?;
            loop {
                tokio::select! {
                    ev = events.next() => match ev {
                        Some(ev) => print_event(&ev),
                        None => bail!("notification stream ended (disconnected?)"),
                    },
                    _ = tokio::signal::ctrl_c() => break,
                }
            }
        }
        Cmd::Teleop { speed } => teleop(bot, speed).await?,
    }
    Ok(())
}

/// Keep the current motor command alive for `ms`, then stop (also on Ctrl-C).
async fn hold(bot: &Bot, ms: u64) -> Result<()> {
    tokio::select! {
        _ = tokio::time::sleep(Duration::from_millis(ms)) => {}
        _ = tokio::signal::ctrl_c() => {}
    }
    Ok(bot.stop().await?)
}

async fn run_st(bot: &Bot, st: St) -> Result<()> {
    let cmd = match st {
        St::List => {
            println!("{:?}", bot.servo_list().await?);
            return Ok(());
        }
        St::Rescan { from, to } => {
            println!("{:?}", bot.rescan_servos(from, to).await?);
            return Ok(());
        }
        St::State { id } => {
            let ids = match id {
                Some(id) => vec![id],
                None => bot.servo_list().await?,
            };
            for id in ids {
                let s = bot.servo_state(id).await?;
                if !s.ok {
                    println!("id {id}: read failed");
                    continue;
                }
                let torque = match s.torque {
                    Some(true) => "on",
                    Some(false) => "off",
                    None => "?",
                };
                println!(
                    "id {:>2}  pos {:>5}  load {:>5}  {:.1} V  {} °C  torque {}",
                    s.id,
                    s.pos,
                    s.load,
                    s.voltage(),
                    s.temp_c,
                    torque
                );
            }
            return Ok(());
        }
        St::Ping { id } => ServoCmd::Ping { id },
        St::Move { id, pos, speed } => ServoCmd::Move { id, pos, speed },
        St::MoveAll { pos, speed, acc } => ServoCmd::MoveDiscovered { pos, speed, acc },
        St::Torque { id, state } => ServoCmd::Torque {
            id,
            enable: matches!(state, OnOff::On),
        },
        St::Center { id } => ServoCmd::Center { id },
        St::Wheel { id, speed, acc } => ServoCmd::Wheel { id, speed, acc },
        St::ServoMode { id } => ServoCmd::ServoMode { id },
        St::SetId { current, new } => ServoCmd::SetId { current, new },
    };
    Ok(bot.servo(cmd).await?)
}

async fn run_mt(bot: &Bot, mt: Mt) -> Result<()> {
    let cmd = match mt {
        Mt::Status { id } => {
            let mut events = bot.events().await?;
            bot.servo(ServoCmd::MtStatus { id }).await?;
            let wait = async {
                while let Some(ev) = events.next().await {
                    if let Event::Telemetry(Telemetry::AxisStatus(a)) = ev
                        && a.id == id
                    {
                        return Some(a);
                    }
                }
                None
            };
            let a = tokio::time::timeout(Duration::from_secs(3), wait)
                .await
                .ok()
                .flatten()
                .context("no axis status received")?;
            print_event(&Event::Telemetry(Telemetry::AxisStatus(a)));
            return Ok(());
        }
        Mt::Track { id } => ServoCmd::MtTrack { id },
        Mt::Jog { id, degrees } => ServoCmd::MtJog {
            id,
            decideg: decideg(degrees),
        },
        Mt::Mark { id, limit } => ServoCmd::MtMark {
            id,
            max: matches!(limit, Limit::Max),
        },
        Mt::GotoPct { id, percent, speed } => {
            if !(0.0..=100.0).contains(&percent) {
                bail!("percent must be 0..=100");
            }
            ServoCmd::MtGotoPct {
                id,
                pct_x10: (percent * 10.0).round() as u16,
                speed,
            }
        }
        Mt::GotoAngle { id, degrees } => ServoCmd::MtGotoAngle {
            id,
            decideg: decideg(degrees),
        },
        Mt::Stop { id } => ServoCmd::MtStop { id },
        Mt::Open { id, speed } => ServoCmd::MtGotoPct { id, pct_x10: 0, speed },
        Mt::Grip { id, percent, load } => {
            if !(0.0..=100.0).contains(&percent) {
                bail!("percent must be 0..=100");
            }
            ServoCmd::MtGrip {
                id,
                pct_x10: (percent * 10.0).round() as u16,
                max_load: load,
            }
        }
        Mt::Run { id, dir, speed } => ServoCmd::MtJogRun {
            id,
            dir: if matches!(dir, Dir::Fwd) { 1 } else { -1 },
            speed,
        },
    };
    Ok(bot.servo(cmd).await?)
}

fn print_event(ev: &Event) {
    match ev {
        Event::Telemetry(Telemetry::Positions(p)) => {
            let s: Vec<String> = p.iter().map(|(id, pos)| format!("{id}:{pos}")).collect();
            println!("pos    {}", s.join(" "));
        }
        Event::Telemetry(Telemetry::AxisStatus(a)) => {
            if a.error {
                println!("axis   id {} error", a.id);
                return;
            }
            let pct = if a.has_min && a.has_max {
                format!("{:.1}%", a.pct_x10 as f32 / 10.0)
            } else {
                "-".into()
            };
            println!(
                "axis   id {}  angle {:.1}°  pct {}  total {:.1}°  ticks {}  load {}  min {} max {} zero {}  {}{}",
                a.id,
                a.angle_decideg as f32 / 10.0,
                pct,
                a.total_decideg as f32 / 10.0,
                a.cumulative,
                a.load,
                a.has_min,
                a.has_max,
                a.has_zero,
                if a.moving { "moving" } else { "idle" },
                if a.contact { "  contact" } else { "" },
            );
        }
        Event::Telemetry(Telemetry::State(s)) => println!(
            "state  id {}  ok {}  pos {}  load {}  {:.1} V  {} °C  torque {:?}",
            s.id,
            s.ok,
            s.pos,
            s.load,
            s.voltage(),
            s.temp_c,
            s.torque
        ),
        Event::ServoList(ids) => println!("list   {ids:?}"),
        Event::Motors(m) => println!("motors {m:?}"),
    }
}

/// Restores the terminal even if teleop errors or panics.
struct RawMode {
    enhanced: bool,
}

impl RawMode {
    fn enter() -> Result<Self> {
        terminal::enable_raw_mode()?;
        // Release events (true hold-to-drive) need the kitty keyboard protocol.
        let enhanced = terminal::supports_keyboard_enhancement().unwrap_or(false);
        if enhanced {
            execute!(
                stdout(),
                PushKeyboardEnhancementFlags(KeyboardEnhancementFlags::REPORT_EVENT_TYPES)
            )?;
        }
        Ok(Self { enhanced })
    }
}

impl Drop for RawMode {
    fn drop(&mut self) {
        if self.enhanced {
            let _ = execute!(stdout(), PopKeyboardEnhancementFlags);
        }
        let _ = terminal::disable_raw_mode();
        println!();
    }
}

#[derive(Default)]
struct Keys {
    up: bool,
    down: bool,
    left: bool,
    right: bool,
}

impl Keys {
    fn axes(&self) -> (f32, f32) {
        let x = self.right as i8 - self.left as i8;
        let y = self.up as i8 - self.down as i8;
        (x as f32, y as f32)
    }
}

async fn teleop(bot: &Bot, mut speed: f32) -> Result<()> {
    let raw = RawMode::enter()?;
    let mode = if raw.enhanced { "hold keys" } else { "keys latch, space stops" };
    print!("WASD/arrows drive ({mode}), +/- speed, space stop, q/Esc quit\r\n");

    let mut events = EventStream::new();
    let mut keys = Keys::default();
    let mut last = [0i8; 4];
    speed = speed.clamp(0.1, 1.0);

    let result: Result<()> = async {
        while let Some(ev) = events.next().await {
            let TermEvent::Key(KeyEvent { code, kind, modifiers, .. }) = ev? else {
                continue;
            };
            let pressed = kind != KeyEventKind::Release;
            if pressed
                && (code == KeyCode::Esc
                    || code == KeyCode::Char('q')
                    || (code == KeyCode::Char('c') && modifiers.contains(KeyModifiers::CONTROL)))
            {
                break;
            }
            let is_dir = matches!(
                code,
                KeyCode::Char('w' | 's' | 'a' | 'd')
                    | KeyCode::Up
                    | KeyCode::Down
                    | KeyCode::Left
                    | KeyCode::Right
            );
            if is_dir {
                // Without release events, the last direction pressed latches.
                if !raw.enhanced {
                    if !pressed {
                        continue;
                    }
                    keys = Keys::default();
                }
                match code {
                    KeyCode::Char('w') | KeyCode::Up => keys.up = pressed,
                    KeyCode::Char('s') | KeyCode::Down => keys.down = pressed,
                    KeyCode::Char('a') | KeyCode::Left => keys.left = pressed,
                    _ => keys.right = pressed,
                }
            } else if pressed {
                match code {
                    KeyCode::Char(' ') => keys = Keys::default(),
                    KeyCode::Char('+' | '=') => speed = (speed + 0.1).min(1.0),
                    KeyCode::Char('-' | '_') => speed = (speed - 0.1).max(0.1),
                    _ => {}
                }
            }

            let (x, y) = keys.axes();
            let frame = protocol::mix_drive(x * speed, y * speed);
            if frame != last {
                bot.set_motors(frame).await?;
                last = frame;
            }
            print!(
                "\r\x1b[Kspeed {:>3}%  L {:>4}  R {:>4}",
                (speed * 100.0).round(),
                frame[0],
                frame[1]
            );
            stdout().flush()?;
        }
        Ok(())
    }
    .await;

    drop(raw);
    bot.stop().await?;
    result
}
