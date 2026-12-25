// Copyright 2026 LongAndroidEmu Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::ffi::CString;
use std::ptr::null_mut;
use std::sync::atomic::AtomicBool;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::sync::Condvar;
use std::sync::Mutex;
use std::thread;
use std::thread::JoinHandle;
use std::time::Duration;

use base::info;
use win_util::win32_wide_string;
use winapi::shared::minwindef::DWORD;
use winapi::shared::windef::HWND;
use winapi::um::libloaderapi::GetProcAddress;
use winapi::um::libloaderapi::LoadLibraryW;
use winapi::um::winuser::PostMessageW;

use super::keymap_engine::GamepadButton;
use super::keymap_engine::GamepadSnapshot;
use super::window_message_processor::WM_USER_HANDLE_GAMEPAD_STATE_INTERNAL;
use super::window_message_processor::WM_USER_HANDLE_KEYMAP_TICK_INTERNAL;

#[repr(C)]
#[derive(Copy, Clone, Default)]
struct XInputGamepad {
    buttons: u16,
    left_trigger: u8,
    right_trigger: u8,
    thumb_lx: i16,
    thumb_ly: i16,
    thumb_rx: i16,
    thumb_ry: i16,
}

#[repr(C)]
#[derive(Copy, Clone, Default)]
struct XInputState {
    packet_number: u32,
    gamepad: XInputGamepad,
}

type FnXInputGetState = unsafe extern "system" fn(DWORD, *mut XInputState) -> DWORD;

const ERROR_SUCCESS: DWORD = 0;
const TRIGGER_THRESHOLD: u8 = 64;
const XINPUT_GAMEPAD_DPAD_UP: u16 = 0x0001;
const XINPUT_GAMEPAD_DPAD_DOWN: u16 = 0x0002;
const XINPUT_GAMEPAD_DPAD_LEFT: u16 = 0x0004;
const XINPUT_GAMEPAD_DPAD_RIGHT: u16 = 0x0008;
const XINPUT_GAMEPAD_START: u16 = 0x0010;
const XINPUT_GAMEPAD_BACK: u16 = 0x0020;
const XINPUT_GAMEPAD_LEFT_THUMB: u16 = 0x0040;
const XINPUT_GAMEPAD_RIGHT_THUMB: u16 = 0x0080;
const XINPUT_GAMEPAD_LEFT_SHOULDER: u16 = 0x0100;
const XINPUT_GAMEPAD_RIGHT_SHOULDER: u16 = 0x0200;
const XINPUT_GAMEPAD_A: u16 = 0x1000;
const XINPUT_GAMEPAD_B: u16 = 0x2000;
const XINPUT_GAMEPAD_X: u16 = 0x4000;
const XINPUT_GAMEPAD_Y: u16 = 0x8000;

fn load_xinput_get_state() -> Option<FnXInputGetState> {
    let sym = CString::new("XInputGetState").ok()?;
    for dll in ["xinput1_4.dll", "xinput9_1_0.dll"] {
        let wide = win32_wide_string(dll);
        // SAFETY: loads standard system XInput DLL and looks up `XInputGetState`.
        unsafe {
            let hmod = LoadLibraryW(wide.as_ptr());
            if !hmod.is_null() {
                let proc = GetProcAddress(hmod, sym.as_ptr());
                if !proc.is_null() {
                    info!("GamepadPoller loaded XInputGetState from {}", dll);
                    return Some(std::mem::transmute::<_, FnXInputGetState>(proc));
                }
            }
        }
    }
    None
}

fn normalize_axis(v: i16) -> f32 {
    if v >= 0 {
        v as f32 / 32767.0
    } else {
        v as f32 / 32768.0
    }
}

fn to_snapshot(raw: &XInputGamepad) -> GamepadSnapshot {
    let mut buttons = 0u32;
    let b = raw.buttons;
    if b & XINPUT_GAMEPAD_A != 0 {
        buttons |= GamepadButton::A.mask();
    }
    if b & XINPUT_GAMEPAD_B != 0 {
        buttons |= GamepadButton::B.mask();
    }
    if b & XINPUT_GAMEPAD_X != 0 {
        buttons |= GamepadButton::X.mask();
    }
    if b & XINPUT_GAMEPAD_Y != 0 {
        buttons |= GamepadButton::Y.mask();
    }
    if b & XINPUT_GAMEPAD_LEFT_SHOULDER != 0 {
        buttons |= GamepadButton::LB.mask();
    }
    if b & XINPUT_GAMEPAD_RIGHT_SHOULDER != 0 {
        buttons |= GamepadButton::RB.mask();
    }
    if b & XINPUT_GAMEPAD_BACK != 0 {
        buttons |= GamepadButton::Back.mask();
    }
    if b & XINPUT_GAMEPAD_START != 0 {
        buttons |= GamepadButton::Start.mask();
    }
    if b & XINPUT_GAMEPAD_LEFT_THUMB != 0 {
        buttons |= GamepadButton::LS.mask();
    }
    if b & XINPUT_GAMEPAD_RIGHT_THUMB != 0 {
        buttons |= GamepadButton::RS.mask();
    }
    if b & XINPUT_GAMEPAD_DPAD_UP != 0 {
        buttons |= GamepadButton::DPadUp.mask();
    }
    if b & XINPUT_GAMEPAD_DPAD_DOWN != 0 {
        buttons |= GamepadButton::DPadDown.mask();
    }
    if b & XINPUT_GAMEPAD_DPAD_LEFT != 0 {
        buttons |= GamepadButton::DPadLeft.mask();
    }
    if b & XINPUT_GAMEPAD_DPAD_RIGHT != 0 {
        buttons |= GamepadButton::DPadRight.mask();
    }
    if raw.left_trigger > TRIGGER_THRESHOLD {
        buttons |= GamepadButton::LT.mask();
    }
    if raw.right_trigger > TRIGGER_THRESHOLD {
        buttons |= GamepadButton::RT.mask();
    }

    GamepadSnapshot {
        connected: true,
        buttons,
        lx: normalize_axis(raw.thumb_lx),
        // Invert Y so pushing stick UP produces negative screen-space delta (upwards).
        ly: -normalize_axis(raw.thumb_ly),
        rx: normalize_axis(raw.thumb_rx),
        ry: -normalize_axis(raw.thumb_ry),
    }
}

pub(crate) struct GamepadPoller {
    shutdown: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl GamepadPoller {
    pub fn start(router_hwnd: HWND) -> Option<Self> {
        let get_state = load_xinput_get_state()?;
        let shutdown = Arc::new(AtomicBool::new(false));
        let thread_shutdown = Arc::clone(&shutdown);
        let router_hwnd_raw = router_hwnd as usize;
        let get_state_raw = get_state as usize;

        let thread = thread::Builder::new()
            .name("lae-xinput-poll".to_string())
            .spawn(move || {
                // SAFETY: reconstructed from valid function pointer loaded from system DLL.
                let func: FnXInputGetState = unsafe { std::mem::transmute(get_state_raw) };
                let mut last = GamepadSnapshot::default();
                let mut was_connected = false;

                while !thread_shutdown.load(Ordering::SeqCst) {
                    let mut state = XInputState::default();
                    // SAFETY: `state` is valid stack storage.
                    let rc = unsafe { func(0, &mut state) };
                    let snap = if rc == ERROR_SUCCESS {
                        to_snapshot(&state.gamepad)
                    } else {
                        GamepadSnapshot::default()
                    };

                    if snap != last || (snap.connected && !was_connected) {
                        last = snap;
                        was_connected = snap.connected;
                        let ptr = Box::into_raw(Box::new(snap));
                        // SAFETY: receiver takes ownership when PostMessageW succeeds.
                        let ok = unsafe {
                            PostMessageW(
                                router_hwnd_raw as HWND,
                                WM_USER_HANDLE_GAMEPAD_STATE_INTERNAL,
                                0,
                                ptr as isize,
                            )
                        };
                        if ok == 0 {
                            // SAFETY: reclaim allocation if message post failed.
                            let _ = unsafe { Box::from_raw(ptr) };
                        }
                    }

                    let sleep_dur = if snap.connected {
                        Duration::from_millis(8)
                    } else {
                        Duration::from_millis(500)
                    };
                    thread::sleep(sleep_dur);
                }
            })
            .ok()?;

        Some(Self {
            shutdown,
            thread: Some(thread),
        })
    }

    pub fn stop(&mut self) {
        if self.shutdown.swap(true, Ordering::SeqCst) {
            return;
        }
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for GamepadPoller {
    fn drop(&mut self) {
        self.stop();
    }
}

#[derive(Default)]
struct TickerState {
    active: bool,
    shutdown: bool,
}

pub(crate) struct KeymapTicker {
    state: Arc<(Mutex<TickerState>, Condvar)>,
    thread: Option<JoinHandle<()>>,
}

impl KeymapTicker {
    pub fn start(router_hwnd: HWND) -> Option<Self> {
        let state = Arc::new((Mutex::new(TickerState::default()), Condvar::new()));
        let thread_state = Arc::clone(&state);
        let router_hwnd_raw = router_hwnd as usize;

        let thread = thread::Builder::new()
            .name("lae-keymap-ticker".to_string())
            .spawn(move || {
                let (lock, cv) = &*thread_state;
                let mut guard = match lock.lock() {
                    Ok(g) => g,
                    Err(_) => return,
                };
                while !guard.shutdown {
                    if !guard.active {
                        guard = match cv.wait(guard) {
                            Ok(g) => g,
                            Err(_) => return,
                        };
                        continue;
                    }
                    let (new_guard, _) = match cv.wait_timeout(guard, Duration::from_millis(10)) {
                        Ok(res) => res,
                        Err(_) => return,
                    };
                    guard = new_guard;
                    if guard.shutdown || !guard.active {
                        continue;
                    }
                    drop(guard);
                    // SAFETY: posts notification message to router HWND on WndProc thread.
                    unsafe {
                        let _ = PostMessageW(
                            router_hwnd_raw as HWND,
                            WM_USER_HANDLE_KEYMAP_TICK_INTERNAL,
                            0,
                            null_mut::<()>() as isize,
                        );
                    }
                    guard = match lock.lock() {
                        Ok(g) => g,
                        Err(_) => return,
                    };
                }
            })
            .ok()?;

        Some(Self {
            state,
            thread: Some(thread),
        })
    }

    pub fn set_active(&self, active: bool) {
        let (lock, cv) = &*self.state;
        if let Ok(mut guard) = lock.lock() {
            if guard.active != active {
                guard.active = active;
                cv.notify_all();
            }
        }
    }

    pub fn stop(&mut self) {
        {
            let (lock, cv) = &*self.state;
            if let Ok(mut guard) = lock.lock() {
                if guard.shutdown {
                    return;
                }
                guard.shutdown = true;
                guard.active = false;
                cv.notify_all();
            }
        }
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for KeymapTicker {
    fn drop(&mut self) {
        self.stop();
    }
}
