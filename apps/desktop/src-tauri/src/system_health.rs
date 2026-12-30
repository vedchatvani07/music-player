//! Lightweight OS power & network health probes for Solstice guardrails.
//! Uses a direct Win32 FFI call on Windows and safe cross-platform defaults elsewhere.

use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SystemPowerNetworkState {
    pub is_charging: bool,
    pub battery_percent: Option<u8>,
    pub power_saver_active: bool,
    pub is_metered_network: bool,
}

impl Default for SystemPowerNetworkState {
    fn default() -> Self {
        Self {
            is_charging: true,
            battery_percent: None,
            power_saver_active: false,
            is_metered_network: false,
        }
    }
}

/// Converts raw Win32 SYSTEM_POWER_STATUS fields into the public guardrail struct.
pub fn from_power_status_fields(
    ac_line_status: u8,
    battery_flag: u8,
    battery_life_percent: u8,
    system_status_flag: u8,
    is_metered_network: bool,
) -> SystemPowerNetworkState {
    let no_battery = battery_flag == 128;
    let is_charging = ac_line_status == 1 || no_battery;
    let battery_percent = if no_battery || battery_life_percent == 255 {
        None
    } else {
        Some(battery_life_percent.min(100))
    };
    let power_saver_active = (system_status_flag & 1) == 1;
    SystemPowerNetworkState {
        is_charging,
        battery_percent,
        power_saver_active,
        is_metered_network,
    }
}

#[cfg(target_os = "windows")]
mod platform {
    use super::{from_power_status_fields, SystemPowerNetworkState};
    use std::os::windows::process::CommandExt;
    use std::process::{Command, Stdio};
    use std::time::{Duration, Instant};

    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    #[repr(C)]
    #[allow(non_snake_case)]
    struct SystemPowerStatus {
        ac_line_status: u8,
        battery_flag: u8,
        battery_life_percent: u8,
        system_status_flag: u8,
        battery_life_time: u32,
        battery_full_life_time: u32,
    }

    #[link(name = "kernel32")]
    extern "system" {
        #[link_name = "GetSystemPowerStatus"]
        fn get_system_power_status(status: *mut SystemPowerStatus) -> i32;
    }

    fn query_metered_network() -> bool {
        let script = concat!(
            "$ErrorActionPreference='SilentlyContinue';",
            "$null=[Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime];",
            "$p=[Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile();",
            "if($p){$c=$p.GetConnectionCost(); if($c){$c.NetworkCostType.ToString()}}"
        );
        let Ok(mut child) = Command::new("powershell.exe")
            .args(["-NoProfile", "-NonInteractive", "-Command", script])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
        else {
            return false;
        };

        let started = Instant::now();
        loop {
            match child.try_wait() {
                Ok(Some(_)) => break,
                Ok(None) => {
                    if started.elapsed() > Duration::from_millis(1800) {
                        let _ = child.kill();
                        let _ = child.wait();
                        return false;
                    }
                    std::thread::sleep(Duration::from_millis(25));
                }
                Err(_) => return false,
            }
        }

        let Ok(output) = child.wait_with_output() else {
            return false;
        };
        let text = String::from_utf8_lossy(&output.stdout);
        matches!(text.trim(), "Fixed" | "Variable")
    }

    pub fn read_power_and_network_state() -> SystemPowerNetworkState {
        let mut status = SystemPowerStatus {
            ac_line_status: 255,
            battery_flag: 128,
            battery_life_percent: 255,
            system_status_flag: 0,
            battery_life_time: u32::MAX,
            battery_full_life_time: u32::MAX,
        };
        let ok = unsafe { get_system_power_status(&mut status) };
        if ok == 0 {
            return SystemPowerNetworkState::default();
        }
        from_power_status_fields(
            status.ac_line_status,
            status.battery_flag,
            status.battery_life_percent,
            status.system_status_flag,
            query_metered_network(),
        )
    }
}

static CACHE: std::sync::Mutex<Option<(Instant, SystemPowerNetworkState)>> =
    std::sync::Mutex::new(None);
const CACHE_TTL: Duration = Duration::from_secs(30);

pub fn read_cached_power_and_network_state() -> SystemPowerNetworkState {
    if let Ok(guard) = CACHE.lock() {
        if let Some((at, state)) = guard.as_ref() {
            if at.elapsed() < CACHE_TTL {
                return state.clone();
            }
        }
    }
    #[cfg(target_os = "windows")]
    let state = platform::read_power_and_network_state();
    #[cfg(not(target_os = "windows"))]
    let state = SystemPowerNetworkState::default();

    if let Ok(mut guard) = CACHE.lock() {
        *guard = Some((Instant::now(), state.clone()));
    }
    state
}

#[tauri::command]
pub fn get_system_power_and_network_state() -> SystemPowerNetworkState {
    read_cached_power_and_network_state()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn desktop_without_battery_is_charging_with_no_percent() {
        let state = from_power_status_fields(255, 128, 255, 0, false);
        assert!(state.is_charging);
        assert_eq!(state.battery_percent, None);
        assert!(!state.power_saver_active);
        assert!(!state.is_metered_network);
    }

    #[test]
    fn on_battery_percent_and_battery_saver_are_mapped() {
        let state = from_power_status_fields(0, 1, 12, 1, true);
        assert!(!state.is_charging);
        assert_eq!(state.battery_percent, Some(12));
        assert!(state.power_saver_active);
        assert!(state.is_metered_network);
    }

    #[test]
    fn plugged_in_battery_saver_still_reports_saver_flag() {
        let state = from_power_status_fields(1, 2, 80, 1, false);
        assert!(state.is_charging);
        assert_eq!(state.battery_percent, Some(80));
        assert!(state.power_saver_active);
    }

    #[test]
    fn unknown_battery_percent_is_none() {
        let state = from_power_status_fields(0, 1, 255, 0, false);
        assert!(!state.is_charging);
        assert_eq!(state.battery_percent, None);
        assert!(!state.power_saver_active);
    }
}
