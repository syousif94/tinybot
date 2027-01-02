//! BLE client for the esp32-bot (Linux via BlueZ, macOS via CoreBluetooth).

pub mod client;
pub mod protocol;

pub use client::{Bot, Discovered, Error, Event, HEARTBEAT_INTERVAL, Result, scan};
pub use protocol::{AxisStatus, Battery, ProtocolError, ServoCmd, ServoState, Telemetry};
