//! Async BLE client for the esp32-bot.

use std::sync::Arc;
use std::time::Duration;

use btleplug::api::{
    Central, CentralState, Characteristic, Manager as _, Peripheral as _, ScanFilter, WriteType,
};
use btleplug::platform::{Adapter, Manager, Peripheral};
use futures::stream::{BoxStream, StreamExt};
use tokio::sync::Mutex;
use tokio::task::JoinHandle;
use tokio::time::{Instant, MissedTickBehavior};
use uuid::Uuid;

use crate::protocol::{self, Battery, ProtocolError, ServoCmd, ServoState, Telemetry};

/// Firmware stops motors after 500 ms without a motor write.
pub const HEARTBEAT_INTERVAL: Duration = Duration::from_millis(200);
const WRITE_TIMEOUT: Duration = Duration::from_secs(1);

struct MotorState {
    frame: Option<[u8; 4]>,
    last_write: Instant,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("bluetooth: {0}")]
    Ble(#[from] btleplug::Error),
    #[error("no bluetooth adapter found")]
    NoAdapter,
    #[error("no matching esp32-bot found")]
    NotFound,
    #[error("timed out {0}")]
    Timeout(&'static str),
    #[error("characteristic {0} not found (firmware mismatch?)")]
    MissingCharacteristic(Uuid),
    #[error(transparent)]
    Protocol(#[from] ProtocolError),
}

pub type Result<T, E = Error> = std::result::Result<T, E>;

/// A bot seen during scanning.
#[derive(Debug, Clone)]
pub struct Discovered {
    pub peripheral: Peripheral,
    pub name: Option<String>,
    /// MAC address on Linux, CoreBluetooth peripheral UUID on macOS.
    pub id: String,
    pub rssi: Option<i16>,
}

impl Discovered {
    fn matches(&self, filter: &str) -> bool {
        self.id.eq_ignore_ascii_case(filter)
            || self.name.as_deref().is_some_and(|n| n.eq_ignore_ascii_case(filter))
    }
}

/// Notifications pushed by the bot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    Telemetry(Telemetry),
    ServoList(Vec<u8>),
    Motors([i8; 4]),
}

struct Chars {
    motors: Characteristic,
    wifi: Characteristic,
    battery: Characteristic,
    st_list: Characteristic,
    st_cmd: Characteristic,
    st_state: Characteristic,
    st_telemetry: Characteristic,
}

pub struct Bot {
    peripheral: Peripheral,
    chars: Chars,
    name: Option<String>,
    id: String,
    motors: Arc<Mutex<MotorState>>,
    heartbeat: JoinHandle<()>,
}

async fn adapter() -> Result<Adapter> {
    let manager = Manager::new().await?;
    let adapter = manager
        .adapters()
        .await?
        .into_iter()
        .next()
        .ok_or(Error::NoAdapter)?;
    // CoreBluetooth reports Unknown until the radio is ready.
    let deadline = Instant::now() + Duration::from_secs(3);
    while adapter.adapter_state().await? != CentralState::PoweredOn {
        if Instant::now() >= deadline {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    Ok(adapter)
}

async fn describe(p: &Peripheral) -> Result<Option<Discovered>> {
    let Some(props) = p.properties().await? else {
        return Ok(None);
    };
    let is_bot = props.services.contains(&protocol::SERVICE_UUID)
        || props.local_name.as_deref() == Some(protocol::DEVICE_NAME);
    if !is_bot {
        return Ok(None);
    }
    Ok(Some(Discovered {
        peripheral: p.clone(),
        name: props.local_name,
        id: p.id().to_string(),
        rssi: props.rssi,
    }))
}

async fn collect(adapter: &Adapter) -> Result<Vec<Discovered>> {
    let mut out = Vec::new();
    for p in adapter.peripherals().await? {
        if let Some(d) = describe(&p).await? {
            out.push(d);
        }
    }
    Ok(out)
}

/// Scan for `timeout` and return every bot seen.
pub async fn scan(timeout: Duration) -> Result<Vec<Discovered>> {
    let adapter = adapter().await?;
    adapter.start_scan(ScanFilter::default()).await?;
    tokio::time::sleep(timeout).await;
    let found = collect(&adapter).await;
    let _ = adapter.stop_scan().await;
    found
}

/// Scan until a bot matching `filter` (name, MAC, or macOS peripheral UUID) appears.
async fn find(adapter: &Adapter, filter: Option<&str>, timeout: Duration) -> Result<Discovered> {
    adapter.start_scan(ScanFilter::default()).await?;
    let deadline = Instant::now() + timeout;
    let result = loop {
        let mut found = collect(adapter).await?;
        found.retain(|d| filter.is_none_or(|f| d.matches(f)));
        found.sort_by_key(|d| std::cmp::Reverse(d.rssi.unwrap_or(i16::MIN)));
        if let Some(d) = found.into_iter().next() {
            break Ok(d);
        }
        if Instant::now() >= deadline {
            break Err(Error::NotFound);
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    };
    let _ = adapter.stop_scan().await;
    result
}

impl Bot {
    /// Scan for and connect to a bot. `filter` matches name, MAC (Linux) or
    /// peripheral UUID (macOS); `None` picks the strongest signal.
    pub async fn connect(filter: Option<&str>, timeout: Duration) -> Result<Self> {
        let adapter = adapter().await?;
        let found = find(&adapter, filter, timeout).await?;
        Self::connect_to(found, timeout).await
    }

    pub async fn connect_to(found: Discovered, timeout: Duration) -> Result<Self> {
        let p = found.peripheral;
        if !p.is_connected().await? {
            tokio::time::timeout(timeout, p.connect())
                .await
                .map_err(|_| Error::Timeout("connecting"))??;
        }
        tokio::time::timeout(timeout, p.discover_services())
            .await
            .map_err(|_| Error::Timeout("discovering services"))??;

        let all = p.characteristics();
        let get = |uuid: Uuid| {
            all.iter()
                .find(|c| c.uuid == uuid && c.service_uuid == protocol::SERVICE_UUID)
                .cloned()
                .ok_or(Error::MissingCharacteristic(uuid))
        };
        let chars = Chars {
            motors: get(protocol::MOTORS_UUID)?,
            wifi: get(protocol::WIFI_CONFIG_UUID)?,
            battery: get(protocol::BATTERY_UUID)?,
            st_list: get(protocol::ST_LIST_UUID)?,
            st_cmd: get(protocol::ST_CMD_UUID)?,
            st_state: get(protocol::ST_STATE_UUID)?,
            st_telemetry: get(protocol::ST_TELEMETRY_UUID)?,
        };

        let motors = Arc::new(Mutex::new(MotorState {
            frame: None,
            last_write: Instant::now(),
        }));
        let heartbeat = tokio::spawn(heartbeat(p.clone(), chars.motors.clone(), motors.clone()));

        Ok(Self {
            peripheral: p,
            chars,
            name: found.name,
            id: found.id,
            motors,
            heartbeat,
        })
    }

    pub fn name(&self) -> Option<&str> {
        self.name.as_deref()
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    pub async fn is_connected(&self) -> Result<bool> {
        Ok(self.peripheral.is_connected().await?)
    }

    /// Set raw motor powers `[a, b, c, d]` (-100..=100). Kept alive by the
    /// heartbeat until [`Bot::stop`] or a new value.
    pub async fn set_motors(&self, powers: [i8; 4]) -> Result<()> {
        let frame = protocol::encode_motors(powers);
        // Held across the write so the heartbeat can't resend a stale frame after this one.
        let mut state = self.motors.lock().await;
        state.frame = (frame != [0; 4]).then_some(frame);
        let res = self.write(&self.chars.motors, &frame).await;
        state.last_write = Instant::now();
        res
    }

    /// Joystick drive: `x` = turn (+ right), `y` = throttle (+ forward), -1..=1.
    pub async fn drive(&self, x: f32, y: f32) -> Result<()> {
        self.set_motors(protocol::mix_drive(x, y)).await
    }

    pub async fn stop(&self) -> Result<()> {
        self.set_motors([0; 4]).await
    }

    pub async fn battery(&self) -> Result<Battery> {
        let b = self.peripheral.read(&self.chars.battery).await?;
        Ok(Battery::decode(&b)?)
    }

    pub async fn servo_list(&self) -> Result<Vec<u8>> {
        let b = self.peripheral.read(&self.chars.st_list).await?;
        Ok(protocol::decode_servo_list(&b))
    }

    /// Rescan the servo bus (`0` bounds use the firmware default 1..=20).
    pub async fn rescan_servos(&self, from: u8, to: u8) -> Result<Vec<u8>> {
        self.servo(ServoCmd::Rescan { from, to }).await?;
        self.servo_list().await
    }

    pub async fn servo(&self, cmd: ServoCmd) -> Result<()> {
        let frame = cmd.encode()?;
        self.write(&self.chars.st_cmd, &frame).await
    }

    /// Read a servo's position, load, voltage, temperature and torque.
    pub async fn servo_state(&self, id: u8) -> Result<ServoState> {
        // The firmware refreshes st_state before acknowledging the write.
        self.servo(ServoCmd::Read { id }).await?;
        let b = self.peripheral.read(&self.chars.st_state).await?;
        Ok(ServoState::decode(&b)?)
    }

    /// Store WiFi credentials on the bot.
    pub async fn set_wifi(&self, ssid: &str, password: &str) -> Result<()> {
        let payload = protocol::encode_wifi(ssid, password)?;
        self.write(&self.chars.wifi, &payload).await
    }

    /// Subscribe to telemetry, servo-list and motor notifications.
    pub async fn events(&self) -> Result<BoxStream<'static, Event>> {
        let stream = self.peripheral.notifications().await?;
        for c in [&self.chars.st_telemetry, &self.chars.st_list, &self.chars.motors] {
            self.peripheral.subscribe(c).await?;
        }
        Ok(stream
            .filter_map(|n| {
                futures::future::ready(match n.uuid {
                    protocol::ST_TELEMETRY_UUID => {
                        Telemetry::decode(&n.value).ok().map(Event::Telemetry)
                    }
                    protocol::ST_LIST_UUID => {
                        Some(Event::ServoList(protocol::decode_servo_list(&n.value)))
                    }
                    protocol::MOTORS_UUID if n.value.len() >= 4 => Some(Event::Motors(
                        [n.value[0], n.value[1], n.value[2], n.value[3]].map(|b| b as i8),
                    )),
                    _ => None,
                })
            })
            .boxed())
    }

    /// Stop the motors and disconnect.
    pub async fn disconnect(self) -> Result<()> {
        let stopped = self.stop().await;
        self.heartbeat.abort();
        self.peripheral.disconnect().await?;
        stopped
    }

    async fn write(&self, c: &Characteristic, data: &[u8]) -> Result<()> {
        // Always with response: the firmware's 1-deep ATT queues can't absorb unpaced write commands.
        tokio::time::timeout(WRITE_TIMEOUT, self.peripheral.write(c, data, WriteType::WithResponse))
            .await
            .map_err(|_| Error::Timeout("writing"))??;
        Ok(())
    }
}

impl Drop for Bot {
    fn drop(&mut self) {
        self.heartbeat.abort();
    }
}

async fn heartbeat(p: Peripheral, c: Characteristic, motors: Arc<Mutex<MotorState>>) {
    let mut tick = tokio::time::interval(HEARTBEAT_INTERVAL / 4);
    tick.set_missed_tick_behavior(MissedTickBehavior::Delay);
    loop {
        tick.tick().await;
        let mut state = motors.lock().await;
        let Some(frame) = state.frame else { continue };
        if state.last_write.elapsed() < HEARTBEAT_INTERVAL {
            continue;
        }
        let write = p.write(&c, &frame, WriteType::WithResponse);
        let _ = tokio::time::timeout(WRITE_TIMEOUT, write).await;
        state.last_write = Instant::now();
    }
}
