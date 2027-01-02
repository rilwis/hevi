#![windows_subsystem = "windows"]
#![cfg_attr(not(windows), allow(dead_code))] // lets `cargo test` run logic.rs on a Mac

mod local;
mod logic;
#[cfg(windows)]
mod model;
#[cfg(windows)]
mod shell;
#[cfg(all(test, windows))]
mod tests;
#[cfg(windows)]
mod updater;
#[cfg(windows)]
mod win;

fn main() {
    #[cfg(windows)]
    win::run();
}
