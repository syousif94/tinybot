//! Wire format for the esp32-bot GATT service. Mirrors `esp32/src/ble.rs`.

use uuid::Uuid;

pub const DEVICE_NAME: &str = "ESP32 Motor";

pub const SERVICE_UUID: Uuid = Uuid::from_u128(0xe3910040_4567_4321_abcd_abcdef012345);
pub const MOTORS_UUID: Uuid = Uuid::from_u128(0xe3910003_4567_4321_abcd_abcdef012345);
pub const WIFI_CONFIG_UUID: Uuid = Uuid::from_u128(0xe3910004_4567_4321_abcd_abcdef012345);
pub const BATTERY_UUID: Uuid = Uuid::from_u128(0xe3910006_4567_4321_abcd_abcdef012345);
pub const ST_LIST_UUID: Uuid = Uuid::from_u128(0xe3910011_4567_4321_abcd_abcdef012345);
pub const ST_CMD_UUID: Uuid = Uuid::from_u128(0xe3910012_4567_4321_abcd_abcdef012345);
pub const ST_STATE_UUID: Uuid = Uuid::from_u128(0xe3910013_4567_4321_abcd_abcdef012345);
pub const ST_TELEMETRY_UUID: Uuid = Uuid::from_u128(0xe3910014_4567_4321_abcd_abcdef012345);

pub const MAX_SSID_LEN: usize = 32;
pub const MAX_PASSWORD_LEN: usize = 32;
pub const MAX_WHEEL_SPEED: i16 = 4095;
pub const MAX_PCT_X10: u16 = 1000;
/// Servo load units: 0..=1000 = 0..100% of stall torque.
pub const MAX_LOAD: u16 = 1000;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ProtocolError {
    #[error("wheel speed {0} out of range ±{MAX_WHEEL_SPEED}")]
    WheelSpeed(i16),
    #[error("percent x10 {0} out of range 0..={MAX_PCT_X10}")]
    Percent(u16),
    #[error("load {0} out of range 0..={MAX_LOAD}")]
    Load(u16),
    #[error("SSID must be 1..={MAX_SSID_LEN} bytes with no NUL")]
    Ssid,
    #[error("password must be <= {MAX_PASSWORD_LEN} bytes with no NUL")]
    Password,
    #[error("short {what} payload: {len} bytes")]
    Short { what: &'static str, len: usize },
    #[error("unknown telemetry frame type 0x{0:02X}")]
    UnknownFrame(u8),
}

/// Commands written to the 6-byte `st_cmd` characteristic.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ServoCmd {
    Move { id: u8, pos: u16, speed: u16 },
    Torque { id: u8, enable: bool },
    SetId { current: u8, new: u8 },
    Ping { id: u8 },
    /// Refreshes the `st_state` characteristic.
    Read { id: u8 },
    /// `0` for either bound selects the firmware default (1..=20).
    Rescan { from: u8, to: u8 },
    MoveDiscovered { pos: u16, speed: u16, acc: u8 },
    Center { id: u8 },
    Wheel { id: u8, speed: i16, acc: u8 },
    ServoMode { id: u8 },
    MtTrack { id: u8 },
    MtJog { id: u8, decideg: i32 },
    MtMark { id: u8, max: bool },
    /// `speed == 0` selects the firmware default.
    MtGotoPct { id: u8, pct_x10: u16, speed: u16 },
    MtGotoAngle { id: u8, decideg: i32 },
    MtStop { id: u8 },
    /// `speed == 0` selects the firmware default.
    MtJogRun { id: u8, dir: i8, speed: u16 },
    /// Firmware answers with an `AxisStatus` telemetry frame.
    MtStatus { id: u8 },
    /// Move toward `pct_x10` of marked travel; stop and hold (torque capped at
    /// `max_load`) once the jaws meet resistance. `max_load == 0` = firmware default.
    MtGrip { id: u8, pct_x10: u16, max_load: u16 },
}

impl ServoCmd {
    pub fn encode(&self) -> Result<[u8; 6], ProtocolError> {
        let mut f = [0u8; 6];
        match *self {
            ServoCmd::Move { id, pos, speed } => {
                f[0] = 0x01;
                f[1] = id;
                f[2..4].copy_from_slice(&pos.to_le_bytes());
                f[4..6].copy_from_slice(&speed.to_le_bytes());
            }
            ServoCmd::Torque { id, enable } => {
                f[..3].copy_from_slice(&[0x02, id, enable as u8]);
            }
            ServoCmd::SetId { current, new } => {
                f[..3].copy_from_slice(&[0x03, current, new]);
            }
            ServoCmd::Ping { id } => f[..2].copy_from_slice(&[0x04, id]),
            ServoCmd::Read { id } => f[..2].copy_from_slice(&[0x05, id]),
            ServoCmd::Rescan { from, to } => f[..3].copy_from_slice(&[0x06, from, to]),
            ServoCmd::MoveDiscovered { pos, speed, acc } => {
                f[0] = 0x07;
                f[1..3].copy_from_slice(&pos.to_le_bytes());
                f[3..5].copy_from_slice(&speed.to_le_bytes());
                f[5] = acc;
            }
            ServoCmd::Center { id } => f[..2].copy_from_slice(&[0x08, id]),
            ServoCmd::Wheel { id, speed, acc } => {
                if !(-MAX_WHEEL_SPEED..=MAX_WHEEL_SPEED).contains(&speed) {
                    return Err(ProtocolError::WheelSpeed(speed));
                }
                f[0] = 0x09;
                f[1] = id;
                f[2..4].copy_from_slice(&speed.to_le_bytes());
                f[4] = acc;
            }
            ServoCmd::ServoMode { id } => f[..2].copy_from_slice(&[0x0A, id]),
            ServoCmd::MtTrack { id } => f[..2].copy_from_slice(&[0x0B, id]),
            ServoCmd::MtJog { id, decideg } => {
                f[0] = 0x0C;
                f[1] = id;
                f[2..6].copy_from_slice(&decideg.to_le_bytes());
            }
            ServoCmd::MtMark { id, max } => f[..3].copy_from_slice(&[0x0D, id, max as u8]),
            ServoCmd::MtGotoPct { id, pct_x10, speed } => {
                if pct_x10 > MAX_PCT_X10 {
                    return Err(ProtocolError::Percent(pct_x10));
                }
                f[0] = 0x0F;
                f[1] = id;
                f[2..4].copy_from_slice(&pct_x10.to_le_bytes());
                f[4..6].copy_from_slice(&speed.to_le_bytes());
            }
            ServoCmd::MtGotoAngle { id, decideg } => {
                f[0] = 0x10;
                f[1] = id;
                f[2..6].copy_from_slice(&decideg.to_le_bytes());
            }
            ServoCmd::MtStop { id } => f[..2].copy_from_slice(&[0x11, id]),
            ServoCmd::MtJogRun { id, dir, speed } => {
                f[0] = 0x12;
                f[1] = id;
                f[2] = dir.signum() as u8;
                f[3..5].copy_from_slice(&speed.to_le_bytes());
            }
            ServoCmd::MtStatus { id } => f[..2].copy_from_slice(&[0x13, id]),
            ServoCmd::MtGrip { id, pct_x10, max_load } => {
                if pct_x10 > MAX_PCT_X10 {
                    return Err(ProtocolError::Percent(pct_x10));
                }
                if max_load > MAX_LOAD {
                    return Err(ProtocolError::Load(max_load));
                }
                f[0] = 0x14;
                f[1] = id;
                f[2..4].copy_from_slice(&pct_x10.to_le_bytes());
                f[4..6].copy_from_slice(&max_load.to_le_bytes());
            }
        }
        Ok(f)
    }
}

/// Motor frame `[a, b, c, d]`, each clamped to -100..=100.
pub fn encode_motors(powers: [i8; 4]) -> [u8; 4] {
    powers.map(|p| p.clamp(-100, 100) as u8)
}

/// Joystick-style differential mix (port of `ESP32BLEManager.drive`).
///
/// `x` = turn (+ right), `y` = throttle (+ forward), both -1..=1.
/// Returns `[a, b, c, d]` with A/C on the left and B/D on the right.
pub fn mix_drive(x: f32, y: f32) -> [i8; 4] {
    let magnitude = (x * x + y * y).sqrt().min(1.0);
    if !magnitude.is_finite() || magnitude <= 0.01 {
        return [0; 4];
    }
    let angle = x.atan2(y);
    let raw_drive = angle.cos();
    let raw_turn = angle.sin();
    // Squared turn keeps the inner wheel moving on diagonals.
    let turn = raw_turn.abs().powi(2).copysign(raw_turn);

    let mut left = raw_drive + turn;
    let mut right = raw_drive - turn;
    let max_abs = left.abs().max(right.abs()).max(1.0);
    left = left / max_abs * magnitude;
    right = right / max_abs * magnitude;

    let l = (left * 100.0).round().clamp(-100.0, 100.0) as i8;
    let r = (right * 100.0).round().clamp(-100.0, 100.0) as i8;
    [l, r, l, r]
}

/// `SSID\0PASSWORD` payload for the WiFi config characteristic.
pub fn encode_wifi(ssid: &str, password: &str) -> Result<Vec<u8>, ProtocolError> {
    if ssid.is_empty() || ssid.len() > MAX_SSID_LEN || ssid.contains('\0') {
        return Err(ProtocolError::Ssid);
    }
    if password.len() > MAX_PASSWORD_LEN || password.contains('\0') {
        return Err(ProtocolError::Password);
    }
    let mut out = Vec::with_capacity(ssid.len() + 1 + password.len());
    out.extend_from_slice(ssid.as_bytes());
    out.push(0);
    out.extend_from_slice(password.as_bytes());
    Ok(out)
}

fn need(what: &'static str, b: &[u8], len: usize) -> Result<(), ProtocolError> {
    if b.len() < len {
        Err(ProtocolError::Short { what, len: b.len() })
    } else {
        Ok(())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Battery {
    pub percent: u8,
    pub millivolts: u16,
}

impl Battery {
    pub fn decode(b: &[u8]) -> Result<Self, ProtocolError> {
        need("battery", b, 3)?;
        Ok(Self {
            percent: b[0],
            millivolts: u16::from_be_bytes([b[1], b[2]]),
        })
    }
}

/// Non-zero servo IDs from the 16-byte `st_list` characteristic.
pub fn decode_servo_list(b: &[u8]) -> Vec<u8> {
    b.iter().copied().filter(|&id| id != 0).collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServoState {
    pub id: u8,
    /// False when the firmware failed to read the servo; other fields are then zero.
    pub ok: bool,
    pub pos: i16,
    pub load: i16,
    pub voltage_dv: u8,
    pub temp_c: u8,
    /// `None` when torque state is unknown.
    pub torque: Option<bool>,
}

impl ServoState {
    pub fn decode(b: &[u8]) -> Result<Self, ProtocolError> {
        need("servo state", b, 9)?;
        Ok(Self {
            id: b[0],
            ok: b[1] != 0xFF,
            pos: i16::from_le_bytes([b[2], b[3]]),
            load: i16::from_le_bytes([b[4], b[5]]),
            voltage_dv: b[6],
            temp_c: b[7],
            torque: match b[8] {
                0 => Some(false),
                1 => Some(true),
                _ => None,
            },
        })
    }

    pub fn voltage(&self) -> f32 {
        self.voltage_dv as f32 / 10.0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AxisStatus {
    pub id: u8,
    pub tracked: bool,
    pub has_min: bool,
    pub has_max: bool,
    pub has_zero: bool,
    pub moving: bool,
    /// Last grip stopped on resistance rather than reaching its target.
    pub contact: bool,
    pub error: bool,
    pub cumulative: i32,
    pub angle_decideg: i32,
    pub pct_x10: i16,
    pub total_decideg: i32,
    /// Signed present load (0..=1000 magnitude); 0 on older firmware.
    pub load: i16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Telemetry {
    /// `(id, pos)` pairs for servos whose position changed.
    Positions(Vec<(u8, u16)>),
    AxisStatus(AxisStatus),
    State(ServoState),
}

impl Telemetry {
    pub fn decode(b: &[u8]) -> Result<Self, ProtocolError> {
        need("telemetry", b, 1)?;
        match b[0] {
            0x01 => {
                need("telemetry positions", b, 2)?;
                let count = b[1] as usize;
                need("telemetry positions", b, 2 + count * 3)?;
                let (entries, _) = b[2..2 + count * 3].as_chunks::<3>();
                Ok(Telemetry::Positions(
                    entries
                        .iter()
                        .map(|&[id, lo, hi]| (id, u16::from_le_bytes([lo, hi])))
                        .collect(),
                ))
            }
            0x02 => {
                need("axis status", b, 17)?;
                let i32_at = |o: usize| i32::from_le_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]]);
                let flags = b[2];
                Ok(Telemetry::AxisStatus(AxisStatus {
                    id: b[1],
                    tracked: flags & 0x01 != 0,
                    has_min: flags & 0x02 != 0,
                    has_max: flags & 0x04 != 0,
                    has_zero: flags & 0x08 != 0,
                    moving: flags & 0x10 != 0,
                    contact: flags & 0x20 != 0,
                    error: flags & 0x80 != 0,
                    cumulative: i32_at(3),
                    angle_decideg: i32_at(7),
                    pct_x10: i16::from_le_bytes([b[11], b[12]]),
                    total_decideg: i32_at(13),
                    load: b.get(17..19).map_or(0, |l| i16::from_le_bytes([l[0], l[1]])),
                }))
            }
            0x03 => {
                need("state readback", b, 10)?;
                Ok(Telemetry::State(ServoState::decode(&b[1..10])?))
            }
            t => Err(ProtocolError::UnknownFrame(t)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn uuid_matches_advertised_bytes() {
        // Little-endian service UUID as advertised by the firmware.
        let adv: [u8; 16] = [
            0x45, 0x23, 0x01, 0xef, 0xcd, 0xab, 0xcd, 0xab, 0x21, 0x43, 0x67, 0x45, 0x40, 0x00,
            0x91, 0xe3,
        ];
        let mut be = adv;
        be.reverse();
        assert_eq!(Uuid::from_bytes(be), SERVICE_UUID);
    }

    #[test]
    fn servo_cmd_encoding() {
        let cases: &[(ServoCmd, [u8; 6])] = &[
            (ServoCmd::Move { id: 3, pos: 0x0123, speed: 0x0456 }, [0x01, 3, 0x23, 0x01, 0x56, 0x04]),
            (ServoCmd::Torque { id: 2, enable: true }, [0x02, 2, 1, 0, 0, 0]),
            (ServoCmd::SetId { current: 1, new: 7 }, [0x03, 1, 7, 0, 0, 0]),
            (ServoCmd::Ping { id: 9 }, [0x04, 9, 0, 0, 0, 0]),
            (ServoCmd::Read { id: 9 }, [0x05, 9, 0, 0, 0, 0]),
            (ServoCmd::Rescan { from: 1, to: 20 }, [0x06, 1, 20, 0, 0, 0]),
            (ServoCmd::MoveDiscovered { pos: 2048, speed: 1000, acc: 50 }, [0x07, 0x00, 0x08, 0xE8, 0x03, 50]),
            (ServoCmd::Center { id: 4 }, [0x08, 4, 0, 0, 0, 0]),
            (ServoCmd::Wheel { id: 1, speed: -1, acc: 10 }, [0x09, 1, 0xFF, 0xFF, 10, 0]),
            (ServoCmd::ServoMode { id: 1 }, [0x0A, 1, 0, 0, 0, 0]),
            (ServoCmd::MtTrack { id: 1 }, [0x0B, 1, 0, 0, 0, 0]),
            (ServoCmd::MtJog { id: 1, decideg: -3600 }, [0x0C, 1, 0xF0, 0xF1, 0xFF, 0xFF]),
            (ServoCmd::MtMark { id: 1, max: true }, [0x0D, 1, 1, 0, 0, 0]),
            (ServoCmd::MtGotoPct { id: 1, pct_x10: 500, speed: 0 }, [0x0F, 1, 0xF4, 0x01, 0, 0]),
            (ServoCmd::MtGotoAngle { id: 1, decideg: 900 }, [0x10, 1, 0x84, 0x03, 0, 0]),
            (ServoCmd::MtStop { id: 1 }, [0x11, 1, 0, 0, 0, 0]),
            (ServoCmd::MtJogRun { id: 1, dir: -5, speed: 300 }, [0x12, 1, 0xFF, 0x2C, 0x01, 0]),
            (ServoCmd::MtStatus { id: 1 }, [0x13, 1, 0, 0, 0, 0]),
            (ServoCmd::MtGrip { id: 2, pct_x10: 1000, max_load: 300 }, [0x14, 2, 0xE8, 0x03, 0x2C, 0x01]),
        ];
        for (cmd, want) in cases {
            assert_eq!(cmd.encode().unwrap(), *want, "{cmd:?}");
        }
    }

    #[test]
    fn servo_cmd_validation() {
        assert!(ServoCmd::Wheel { id: 1, speed: 4096, acc: 0 }.encode().is_err());
        assert!(ServoCmd::Wheel { id: 1, speed: -4095, acc: 0 }.encode().is_ok());
        assert!(ServoCmd::MtGotoPct { id: 1, pct_x10: 1001, speed: 0 }.encode().is_err());
        assert!(ServoCmd::MtGrip { id: 1, pct_x10: 1001, max_load: 0 }.encode().is_err());
        assert!(ServoCmd::MtGrip { id: 1, pct_x10: 0, max_load: 1001 }.encode().is_err());
    }

    #[test]
    fn motors_and_mix() {
        assert_eq!(encode_motors([-128, 127, -5, 0]), [0x9C, 100, 0xFB, 0]);
        assert_eq!(mix_drive(0.0, 0.0), [0; 4]);
        assert_eq!(mix_drive(0.0, 1.0), [100, 100, 100, 100]);
        assert_eq!(mix_drive(0.0, -1.0), [-100, -100, -100, -100]);
        assert_eq!(mix_drive(1.0, 0.0), [100, -100, 100, -100]);
        let d = std::f32::consts::FRAC_1_SQRT_2;
        let [l, r, _, _] = mix_drive(d, d);
        assert_eq!(l, 100);
        assert!(r > 10 && r < 40, "inner wheel should keep moving: {r}");
    }

    #[test]
    fn wifi() {
        assert_eq!(encode_wifi("net", "pw").unwrap(), b"net\0pw");
        assert_eq!(encode_wifi("open", "").unwrap(), b"open\0");
        assert_eq!(encode_wifi("", "pw"), Err(ProtocolError::Ssid));
        assert_eq!(encode_wifi(&"a".repeat(33), "pw"), Err(ProtocolError::Ssid));
        assert_eq!(encode_wifi("n", &"a".repeat(33)), Err(ProtocolError::Password));
    }

    #[test]
    fn decode_reads() {
        assert_eq!(
            Battery::decode(&[87, 0x1F, 0x40]).unwrap(),
            Battery { percent: 87, millivolts: 8000 }
        );
        let mut list = [0u8; 16];
        list[..3].copy_from_slice(&[1, 2, 5]);
        assert_eq!(decode_servo_list(&list), vec![1, 2, 5]);

        let st = ServoState::decode(&[3, 0, 0x00, 0x08, 0xF6, 0xFF, 120, 35, 1]).unwrap();
        assert_eq!(
            st,
            ServoState { id: 3, ok: true, pos: 2048, load: -10, voltage_dv: 120, temp_c: 35, torque: Some(true) }
        );
        let bad = ServoState::decode(&[3, 0xFF, 0, 0, 0, 0, 0, 0, 0xFF]).unwrap();
        assert!(!bad.ok);
        assert_eq!(bad.torque, None);
    }

    #[test]
    fn decode_telemetry() {
        let mut f = [0u8; 20];
        f[..8].copy_from_slice(&[0x01, 2, 1, 0x00, 0x08, 2, 0x10, 0x00]);
        assert_eq!(Telemetry::decode(&f).unwrap(), Telemetry::Positions(vec![(1, 2048), (2, 16)]));

        let mut f = [0u8; 20];
        f[0] = 0x02;
        f[1] = 4;
        f[2] = 0b0011_0111;
        f[3..7].copy_from_slice(&(-5000i32).to_le_bytes());
        f[7..11].copy_from_slice(&1234i32.to_le_bytes());
        f[11..13].copy_from_slice(&(-7i16).to_le_bytes());
        f[13..17].copy_from_slice(&36000i32.to_le_bytes());
        f[17..19].copy_from_slice(&(-420i16).to_le_bytes());
        let Telemetry::AxisStatus(a) = Telemetry::decode(&f).unwrap() else { panic!() };
        assert!(a.tracked && a.has_min && a.has_max && !a.has_zero && a.moving && a.contact && !a.error);
        assert_eq!((a.id, a.cumulative, a.angle_decideg, a.pct_x10, a.total_decideg, a.load), (4, -5000, 1234, -7, 36000, -420));
        let Telemetry::AxisStatus(old) = Telemetry::decode(&f[..17]).unwrap() else { panic!() };
        assert_eq!(old.load, 0);

        let mut f = [0u8; 20];
        f[0] = 0x03;
        f[1..10].copy_from_slice(&[3, 0, 0x00, 0x08, 0, 0, 120, 35, 0]);
        let Telemetry::State(s) = Telemetry::decode(&f).unwrap() else { panic!() };
        assert_eq!((s.id, s.pos, s.torque), (3, 2048, Some(false)));

        assert_eq!(Telemetry::decode(&[0x7F]), Err(ProtocolError::UnknownFrame(0x7F)));
        assert!(Telemetry::decode(&[0x01, 3, 1, 2]).is_err());
    }
}
