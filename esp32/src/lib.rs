#![no_std]
#![feature(impl_trait_in_assoc_type)]
// picoserve's nested server futures sit just past the default query-depth
// limit of 128, independent of route count.
#![recursion_limit = "256"]

extern crate alloc;

#[cfg(feature = "four_motor")]
compile_error!(
    "`four_motor` feature is incompatible with the ST3215 bus servo: GPIO19 \
     is used by both Motor C and UART1 TX. Build with the default `two_motor` \
     feature instead."
);

/// Printed at boot and by the serial `version` command. The Mac app reads
/// this line to tell which firmware a board is running.
#[cfg(feature = "four_motor")]
pub const VERSION_LINE: &str = concat!("TinyBot firmware ", env!("CARGO_PKG_VERSION"), " (four_motor)");
#[cfg(not(feature = "four_motor"))]
pub const VERSION_LINE: &str = concat!("TinyBot firmware ", env!("CARGO_PKG_VERSION"), " (two_motor)");

pub mod ble;
pub mod brushless;
pub mod commands;
pub mod display;
pub mod http_server;
pub mod multiturn;
pub mod ramp;
pub mod serial_cmd;
pub mod st3215;
pub mod wifi;
pub mod wifi_config;
