//! Drive ramp.
//!
//! The robot is tall for its wheelbase, so a step in forward power pitches it
//! over: onto its face when it stops, onto its back when it starts. The
//! forward/back part of the motor powers (their mean) therefore changes no
//! faster than `RAMP_RATE`. The turning part (each motor's difference from
//! the mean) is applied at once.
//!
//! This file depends on nothing else in the crate, so its tests run on the
//! host: `rustc +stable --edition 2021 --test src/ramp.rs -o /tmp/ramp-tests && /tmp/ramp-tests`.

/// Fastest change of forward power, in percent of full power per second.
/// Lower is gentler: 200 takes full power to a stop in about 0.35 s.
pub const RAMP_RATE: i32 = 200;
/// Forward power below this does not turn the wheels, so the ramp skips it.
pub const DEAD_BAND: i32 = 30;
/// How often the command loop advances the ramp.
pub const TICK_MS: u64 = 20;

/// Forward power is kept in hundredths of a percent.
const SCALE: i32 = 100;

pub struct DriveRamp<const N: usize> {
    target: [i8; N],
    forward: i32,
}

impl<const N: usize> DriveRamp<N> {
    pub const fn new() -> Self {
        Self {
            target: [0; N],
            forward: 0,
        }
    }

    /// The powers last asked for.
    pub fn target(&self) -> [i8; N] {
        self.target
    }

    pub fn set_target(&mut self, target: [i8; N]) {
        self.target = target.map(|p| p.clamp(-100, 100));
    }

    pub fn set_motor(&mut self, index: usize, power: i8) {
        self.target[index] = power.clamp(-100, 100);
    }

    fn target_forward(&self) -> i32 {
        self.target.iter().map(|&p| p as i32).sum::<i32>() * SCALE / N as i32
    }

    /// True once the output equals the target.
    pub fn is_settled(&self) -> bool {
        self.forward == self.target_forward()
    }

    /// Move the forward power toward its target for `elapsed_ms`.
    pub fn advance(&mut self, elapsed_ms: u32) {
        let max_step = RAMP_RATE * SCALE / 1000 * elapsed_ms.min(100) as i32;
        self.forward = step(self.forward, self.target_forward(), max_step);
    }

    /// The powers to apply now: the target with its forward part ramped.
    pub fn output(&self) -> [i8; N] {
        let offset = self.forward - self.target_forward();
        self.target.map(|p| {
            let power = p as i32 * SCALE + offset;
            let rounded = (power + if power >= 0 { SCALE / 2 } else { -SCALE / 2 }) / SCALE;
            rounded.clamp(-100, 100) as i8
        })
    }
}

/// `current` moved toward `target` by at most `max_step`, jumping across the
/// dead band, where the motors give no torque.
fn step(current: i32, target: i32, max_step: i32) -> i32 {
    let delta = target - current;
    if delta.abs() <= max_step {
        return target;
    }
    let next = current + if delta > 0 { max_step } else { -max_step };
    let band = DEAD_BAND * SCALE;
    if next.abs() >= band {
        next
    } else if delta > 0 {
        target.min(band)
    } else {
        target.max(-band)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Forward power of motor 0 after each tick until the ramp settles.
    fn run(ramp: &mut DriveRamp<2>) -> Vec<i8> {
        let mut out = Vec::new();
        while !ramp.is_settled() {
            ramp.advance(TICK_MS as u32);
            out.push(ramp.output()[0]);
            assert!(out.len() < 200, "ramp did not settle");
        }
        out
    }

    #[test]
    fn start_skips_the_dead_band_then_ramps() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([55, 55]);
        assert_eq!(run(&mut ramp), [30, 34, 38, 42, 46, 50, 54, 55]);
    }

    #[test]
    fn stop_ramps_down_and_cuts_at_the_dead_band() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([100, 100]);
        run(&mut ramp);
        ramp.set_target([0, 0]);
        let out = run(&mut ramp);
        assert_eq!(out.len(), 18); // 0.36 s
        assert_eq!(out[..3], [96, 92, 88]);
        assert_eq!(out[out.len() - 2..], [32, 0]);
    }

    #[test]
    fn reversing_passes_through_both_edges_of_the_dead_band() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([40, 40]);
        run(&mut ramp);
        ramp.set_target([-40, -40]);
        assert_eq!(run(&mut ramp), [36, 32, -30, -34, -38, -40]);
    }

    #[test]
    fn turning_is_not_ramped() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([55, -55]);
        assert!(ramp.is_settled());
        assert_eq!(ramp.output(), [55, -55]);
    }

    #[test]
    fn an_arc_keeps_its_turn_while_forward_ramps() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([80, 40]);
        ramp.advance(TICK_MS as u32);
        assert_eq!(ramp.output(), [50, 10]);
        run(&mut ramp);
        assert_eq!(ramp.output(), [80, 40]);
    }

    #[test]
    fn a_long_gap_counts_as_a_tenth_of_a_second() {
        let mut ramp = DriveRamp::<2>::new();
        ramp.set_target([100, 100]);
        ramp.advance(5000);
        assert_eq!(ramp.output(), [30, 30]);
        ramp.advance(5000);
        assert_eq!(ramp.output(), [50, 50]);
    }
}
