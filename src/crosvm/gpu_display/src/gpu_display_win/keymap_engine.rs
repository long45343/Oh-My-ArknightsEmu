// Copyright 2026 LongAndroidEmu Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::collections::HashMap;
use std::path::Path;
use std::time::Duration;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use serde::Deserialize;
use serde::Serialize;

pub(crate) const MIN_KEYMAP_SLOT: i32 = 1;
pub(crate) const MAX_KEYMAP_SLOT: i32 = 7;
const STICK_DEADZONE: f32 = 0.18;
const DEFAULT_SWIPE_DURATION_MS: u32 = 180;
const DEFAULT_SWIPE_STEPS: u32 = 8;
const DEFAULT_REPEAT_INTERVAL_MS: u32 = 100;

fn default_version() -> u32 {
    1
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub(crate) struct KeymapProfile {
    #[serde(default = "default_version")]
    pub version: u32,
    pub name: String,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default)]
    pub toggle_key: Option<String>,
    #[serde(default)]
    pub bindings: Vec<KeymapBinding>,
}

impl Default for KeymapProfile {
    fn default() -> Self {
        Self {
            version: 1,
            name: "empty".to_string(),
            enabled: false,
            toggle_key: None,
            bindings: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum GamepadStick {
    #[serde(alias = "LeftStick")]
    LeftStick,
    #[serde(alias = "RightStick")]
    RightStick,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum KeymapBinding {
    Tap {
        id: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        key: Option<String>,
        #[serde(default)]
        gamepad: Option<String>,
        x: f32,
        y: f32,
    },
    Dpad {
        id: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        up: Option<String>,
        #[serde(default)]
        down: Option<String>,
        #[serde(default)]
        left: Option<String>,
        #[serde(default)]
        right: Option<String>,
        #[serde(default)]
        gamepad_stick: Option<GamepadStick>,
        x: f32,
        y: f32,
        radius: f32,
    },
    Swipe {
        id: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        key: Option<String>,
        #[serde(default)]
        gamepad: Option<String>,
        x1: f32,
        y1: f32,
        x2: f32,
        y2: f32,
        #[serde(default)]
        duration_ms: Option<u32>,
        #[serde(default)]
        steps: Option<u32>,
    },
    RepeatTap {
        id: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        key: Option<String>,
        #[serde(default)]
        gamepad: Option<String>,
        x: f32,
        y: f32,
        #[serde(default)]
        interval_ms: Option<u32>,
    },
    KeyRemap {
        id: String,
        #[serde(default)]
        label: Option<String>,
        #[serde(default)]
        key: Option<String>,
        #[serde(default)]
        gamepad: Option<String>,
        linux_code: u16,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u32)]
pub(crate) enum GamepadButton {
    A = 0,
    B = 1,
    X = 2,
    Y = 3,
    LB = 4,
    RB = 5,
    Back = 6,
    Start = 7,
    LS = 8,
    RS = 9,
    DPadUp = 10,
    DPadDown = 11,
    DPadLeft = 12,
    DPadRight = 13,
    LT = 14,
    RT = 15,
}

impl GamepadButton {
    pub const fn mask(self) -> u32 {
        1u32 << (self as u32)
    }

    pub const ALL: [GamepadButton; 16] = [
        Self::A,
        Self::B,
        Self::X,
        Self::Y,
        Self::LB,
        Self::RB,
        Self::Back,
        Self::Start,
        Self::LS,
        Self::RS,
        Self::DPadUp,
        Self::DPadDown,
        Self::DPadLeft,
        Self::DPadRight,
        Self::LT,
        Self::RT,
    ];
}

#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub(crate) struct GamepadSnapshot {
    pub connected: bool,
    pub buttons: u32,
    pub lx: f32,
    pub ly: f32,
    pub rx: f32,
    pub ry: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum KeymapAction {
    TouchDown { slot: i32, x: i32, y: i32 },
    TouchUp { slot: i32 },
    GuestKey { code: u16, down: bool },
}

pub(crate) fn parse_vk_name(name: &str) -> Option<u32> {
    let t = name.trim();
    if t.is_empty() {
        return None;
    }
    if let Some(hex) = t.strip_prefix("0x").or_else(|| t.strip_prefix("0X")) {
        return u32::from_str_radix(hex, 16).ok();
    }
    let upper = t.to_ascii_uppercase();
    if upper.len() == 1 {
        let ch = upper.as_bytes()[0];
        if ch.is_ascii_uppercase() || ch.is_ascii_digit() {
            return Some(ch as u32);
        }
    }
    match upper.as_str() {
        "F1" => Some(0x70),
        "F2" => Some(0x71),
        "F3" => Some(0x72),
        "F4" => Some(0x73),
        "F5" => Some(0x74),
        "F6" => Some(0x75),
        "F7" => Some(0x76),
        "F8" => Some(0x77),
        "F9" => Some(0x78),
        "F10" => Some(0x79),
        "F11" => Some(0x7A),
        "F12" => Some(0x7B),
        "SPACE" => Some(0x20),
        "TAB" => Some(0x09),
        "ENTER" | "RETURN" => Some(0x0D),
        "ESC" | "ESCAPE" => Some(0x1B),
        "BACKSPACE" | "BS" => Some(0x08),
        "LEFT" => Some(0x25),
        "UP" => Some(0x26),
        "RIGHT" => Some(0x27),
        "DOWN" => Some(0x28),
        "SHIFT" => Some(0x10),
        "LSHIFT" => Some(0xA0),
        "RSHIFT" => Some(0xA1),
        "CTRL" | "CONTROL" => Some(0x11),
        "LCTRL" => Some(0xA2),
        "RCTRL" => Some(0xA3),
        "ALT" => Some(0x12),
        "LALT" => Some(0xA4),
        "RALT" => Some(0xA5),
        "MINUS" => Some(0xBD),
        "EQUAL" => Some(0xBB),
        "LBRACKET" => Some(0xDB),
        "RBRACKET" => Some(0xDD),
        "GRAVE" | "TILDE" => Some(0xC0),
        "COMMA" => Some(0xBC),
        "PERIOD" => Some(0xBE),
        "SLASH" => Some(0xBF),
        "SEMICOLON" => Some(0xBA),
        "QUOTE" => Some(0xDE),
        _ => None,
    }
}

pub(crate) fn parse_gamepad_button(name: &str) -> Option<GamepadButton> {
    match name.trim().to_ascii_uppercase().as_str() {
        "A" => Some(GamepadButton::A),
        "B" => Some(GamepadButton::B),
        "X" => Some(GamepadButton::X),
        "Y" => Some(GamepadButton::Y),
        "LB" => Some(GamepadButton::LB),
        "RB" => Some(GamepadButton::RB),
        "BACK" | "VIEW" | "SELECT" => Some(GamepadButton::Back),
        "START" | "MENU" => Some(GamepadButton::Start),
        "LS" | "L3" => Some(GamepadButton::LS),
        "RS" | "R3" => Some(GamepadButton::RS),
        "DPADUP" | "DPAD_UP" => Some(GamepadButton::DPadUp),
        "DPADDOWN" | "DPAD_DOWN" => Some(GamepadButton::DPadDown),
        "DPADLEFT" | "DPAD_LEFT" => Some(GamepadButton::DPadLeft),
        "DPADRIGHT" | "DPAD_RIGHT" => Some(GamepadButton::DPadRight),
        "LT" => Some(GamepadButton::LT),
        "RT" => Some(GamepadButton::RT),
        _ => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DpadDir {
    Up,
    Down,
    Left,
    Right,
}

#[derive(Debug, Clone, Copy)]
struct DpadRuntime {
    up: bool,
    down: bool,
    left: bool,
    right: bool,
    slot: Option<i32>,
    last_x: i32,
    last_y: i32,
}

impl DpadRuntime {
    fn new() -> Self {
        Self {
            up: false,
            down: false,
            left: false,
            right: false,
            slot: None,
            last_x: 0,
            last_y: 0,
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct ActiveSwipe {
    binding_idx: usize,
    slot: i32,
    start: Instant,
    duration: Duration,
    steps: u32,
    x1: f32,
    y1: f32,
    x2: f32,
    y2: f32,
    last_step: u32,
}

#[derive(Debug, Clone, Copy)]
struct ActiveRepeat {
    slot: i32,
    x: f32,
    y: f32,
    half_period: Duration,
    next_toggle: Instant,
    is_down: bool,
}

fn norm_to_px(nx: f32, ny: f32, guest_w: u32, guest_h: u32) -> (i32, i32) {
    let max_x = guest_w.saturating_sub(1) as f32;
    let max_y = guest_h.saturating_sub(1) as f32;
    let x = (nx.clamp(0.0, 1.0) * max_x).round() as i32;
    let y = (ny.clamp(0.0, 1.0) * max_y).round() as i32;
    (x, y)
}

fn apply_circular_deadzone(x: f32, y: f32, deadzone: f32) -> (f32, f32) {
    let mag = (x * x + y * y).sqrt();
    if mag <= deadzone {
        return (0.0, 0.0);
    }
    let scaled = ((mag - deadzone) / (1.0 - deadzone)).clamp(0.0, 1.0);
    (x / mag * scaled, y / mag * scaled)
}

pub(crate) struct KeymapEngine {
    profile: KeymapProfile,
    enabled: bool,
    toggle_vk: Option<u32>,
    vk_to_binding: HashMap<u32, usize>,
    vk_to_dpad: HashMap<u32, (usize, DpadDir)>,
    gp_to_binding: HashMap<GamepadButton, usize>,
    stick_dpads: Vec<(usize, GamepadStick)>,
    prev_gamepad: GamepadSnapshot,
    slot_used: [bool; (MAX_KEYMAP_SLOT - MIN_KEYMAP_SLOT + 1) as usize],
    active_taps: HashMap<usize, i32>,
    active_dpads: HashMap<usize, DpadRuntime>,
    active_swipes: Vec<ActiveSwipe>,
    active_repeats: HashMap<usize, ActiveRepeat>,
    active_remaps: HashMap<usize, u16>,
}

impl Default for KeymapEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl KeymapEngine {
    pub fn new() -> Self {
        Self {
            profile: KeymapProfile::default(),
            enabled: false,
            toggle_vk: None,
            vk_to_binding: HashMap::new(),
            vk_to_dpad: HashMap::new(),
            gp_to_binding: HashMap::new(),
            stick_dpads: Vec::new(),
            prev_gamepad: GamepadSnapshot::default(),
            slot_used: [false; (MAX_KEYMAP_SLOT - MIN_KEYMAP_SLOT + 1) as usize],
            active_taps: HashMap::new(),
            active_dpads: HashMap::new(),
            active_swipes: Vec::new(),
            active_repeats: HashMap::new(),
            active_remaps: HashMap::new(),
        }
    }

    pub fn profile(&self) -> &KeymapProfile {
        &self.profile
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled
    }

    pub fn needs_tick(&self) -> bool {
        !self.active_swipes.is_empty() || !self.active_repeats.is_empty()
    }

    fn alloc_slot(&mut self) -> Option<i32> {
        for (i, used) in self.slot_used.iter_mut().enumerate() {
            if !*used {
                *used = true;
                return Some(MIN_KEYMAP_SLOT + i as i32);
            }
        }
        None
    }

    fn free_slot(&mut self, slot: i32) {
        if (MIN_KEYMAP_SLOT..=MAX_KEYMAP_SLOT).contains(&slot) {
            self.slot_used[(slot - MIN_KEYMAP_SLOT) as usize] = false;
        }
    }

    pub fn load_profile(&mut self, profile: KeymapProfile) -> Vec<KeymapAction> {
        let mut actions = self.release_all();
        self.vk_to_binding.clear();
        self.vk_to_dpad.clear();
        self.gp_to_binding.clear();
        self.stick_dpads.clear();
        self.active_dpads.clear();

        self.toggle_vk = profile.toggle_key.as_deref().and_then(parse_vk_name);
        self.enabled = profile.enabled;

        for (idx, binding) in profile.bindings.iter().enumerate() {
            match binding {
                KeymapBinding::Tap { key, gamepad, .. }
                | KeymapBinding::Swipe { key, gamepad, .. }
                | KeymapBinding::RepeatTap { key, gamepad, .. }
                | KeymapBinding::KeyRemap { key, gamepad, .. } => {
                    if let Some(vk) = key.as_deref().and_then(parse_vk_name) {
                        self.vk_to_binding.insert(vk, idx);
                    }
                    if let Some(btn) = gamepad.as_deref().and_then(parse_gamepad_button) {
                        self.gp_to_binding.insert(btn, idx);
                    }
                }
                KeymapBinding::Dpad {
                    up,
                    down,
                    left,
                    right,
                    gamepad_stick,
                    ..
                } => {
                    if let Some(vk) = up.as_deref().and_then(parse_vk_name) {
                        self.vk_to_dpad.insert(vk, (idx, DpadDir::Up));
                    }
                    if let Some(vk) = down.as_deref().and_then(parse_vk_name) {
                        self.vk_to_dpad.insert(vk, (idx, DpadDir::Down));
                    }
                    if let Some(vk) = left.as_deref().and_then(parse_vk_name) {
                        self.vk_to_dpad.insert(vk, (idx, DpadDir::Left));
                    }
                    if let Some(vk) = right.as_deref().and_then(parse_vk_name) {
                        self.vk_to_dpad.insert(vk, (idx, DpadDir::Right));
                    }
                    if let Some(stick) = gamepad_stick {
                        self.stick_dpads.push((idx, *stick));
                    }
                    self.active_dpads.insert(idx, DpadRuntime::new());
                }
            }
        }

        self.profile = profile;
        actions.shrink_to_fit();
        actions
    }

    pub fn load_from_file(&mut self, path: &Path) -> Result<Vec<KeymapAction>> {
        let text = std::fs::read_to_string(path)
            .with_context(|| format!("failed to read keymap file {:?}", path))?;
        let profile: KeymapProfile = serde_json::from_str(&text)
            .with_context(|| format!("failed to parse keymap JSON {:?}", path))?;
        Ok(self.load_profile(profile))
    }

    pub fn set_enabled(&mut self, enabled: bool) -> Vec<KeymapAction> {
        self.enabled = enabled;
        self.profile.enabled = enabled;
        if !enabled {
            self.release_all()
        } else {
            Vec::new()
        }
    }

    pub fn release_all(&mut self) -> Vec<KeymapAction> {
        let mut actions = Vec::new();

        for (_, slot) in self.active_taps.drain() {
            actions.push(KeymapAction::TouchUp { slot });
        }

        for dpad in self.active_dpads.values_mut() {
            dpad.up = false;
            dpad.down = false;
            dpad.left = false;
            dpad.right = false;
            if let Some(slot) = dpad.slot.take() {
                actions.push(KeymapAction::TouchUp { slot });
            }
        }

        for swipe in self.active_swipes.drain(..) {
            actions.push(KeymapAction::TouchUp { slot: swipe.slot });
        }

        for (_, rep) in self.active_repeats.drain() {
            if rep.is_down {
                actions.push(KeymapAction::TouchUp { slot: rep.slot });
            }
        }

        self.slot_used = [false; (MAX_KEYMAP_SLOT - MIN_KEYMAP_SLOT + 1) as usize];

        for (_, code) in self.active_remaps.drain() {
            actions.push(KeymapAction::GuestKey { code, down: false });
        }

        actions
    }

    pub fn handle_key(
        &mut self,
        vk: u32,
        is_down: bool,
        is_repeat: bool,
        guest_w: u32,
        guest_h: u32,
        now: Instant,
    ) -> (bool, Vec<KeymapAction>) {
        if self.toggle_vk == Some(vk) {
            if is_down && !is_repeat {
                let actions = self.set_enabled(!self.enabled);
                return (true, actions);
            }
            return (true, Vec::new());
        }

        if !self.enabled {
            return (false, Vec::new());
        }

        if let Some(&(idx, dir)) = self.vk_to_dpad.get(&vk) {
            if is_down && is_repeat {
                return (true, Vec::new());
            }
            if let Some(dpad) = self.active_dpads.get_mut(&idx) {
                match dir {
                    DpadDir::Up => dpad.up = is_down,
                    DpadDir::Down => dpad.down = is_down,
                    DpadDir::Left => dpad.left = is_down,
                    DpadDir::Right => dpad.right = is_down,
                }
            }
            let actions = self.update_dpad(idx, guest_w, guest_h);
            return (true, actions);
        }

        if let Some(&idx) = self.vk_to_binding.get(&vk) {
            if is_down && is_repeat {
                return (true, Vec::new());
            }
            let actions = self.trigger_binding(idx, is_down, guest_w, guest_h, now);
            return (true, actions);
        }

        (false, Vec::new())
    }

    pub fn handle_gamepad_state(
        &mut self,
        state: &GamepadSnapshot,
        guest_w: u32,
        guest_h: u32,
        now: Instant,
    ) -> Vec<KeymapAction> {
        if !self.enabled {
            self.prev_gamepad = *state;
            return Vec::new();
        }

        let mut actions = Vec::new();
        if !state.connected {
            if self.prev_gamepad.connected {
                actions.extend(self.release_all());
            }
            self.prev_gamepad = *state;
            return actions;
        }

        let prev_buttons = self.prev_gamepad.buttons;
        let cur_buttons = state.buttons;
        let diff = prev_buttons ^ cur_buttons;
        if diff != 0 {
            for btn in GamepadButton::ALL {
                let m = btn.mask();
                if diff & m != 0 {
                    if let Some(&idx) = self.gp_to_binding.get(&btn) {
                        let is_down = (cur_buttons & m) != 0;
                        actions.extend(self.trigger_binding(idx, is_down, guest_w, guest_h, now));
                    }
                }
            }
        }

        self.prev_gamepad = *state;

        let stick_dpads = self.stick_dpads.clone();
        for (idx, _) in stick_dpads {
            actions.extend(self.update_dpad(idx, guest_w, guest_h));
        }

        actions
    }

    pub fn tick(&mut self, guest_w: u32, guest_h: u32, now: Instant) -> Vec<KeymapAction> {
        let mut actions = Vec::new();
        if guest_w == 0 || guest_h == 0 {
            return actions;
        }

        let mut i = 0;
        while i < self.active_swipes.len() {
            let mut finished = false;
            let swipe = &mut self.active_swipes[i];
            let dur_secs = swipe.duration.as_secs_f32().max(0.001);
            let t = (now.saturating_duration_since(swipe.start).as_secs_f32() / dur_secs)
                .clamp(0.0, 1.0);
            let target_step = (t * swipe.steps as f32).floor() as u32;
            if target_step > swipe.last_step && target_step < swipe.steps {
                let frac = target_step as f32 / swipe.steps as f32;
                let nx = swipe.x1 + (swipe.x2 - swipe.x1) * frac;
                let ny = swipe.y1 + (swipe.y2 - swipe.y1) * frac;
                let (px, py) = norm_to_px(nx, ny, guest_w, guest_h);
                actions.push(KeymapAction::TouchDown {
                    slot: swipe.slot,
                    x: px,
                    y: py,
                });
                swipe.last_step = target_step;
            }
            if t >= 1.0 {
                let (px, py) = norm_to_px(swipe.x2, swipe.y2, guest_w, guest_h);
                actions.push(KeymapAction::TouchDown {
                    slot: swipe.slot,
                    x: px,
                    y: py,
                });
                actions.push(KeymapAction::TouchUp { slot: swipe.slot });
                finished = true;
            }
            if finished {
                let done = self.active_swipes.remove(i);
                self.free_slot(done.slot);
            } else {
                i += 1;
            }
        }

        for rep in self.active_repeats.values_mut() {
            if now >= rep.next_toggle {
                rep.is_down = !rep.is_down;
                if rep.is_down {
                    let (px, py) = norm_to_px(rep.x, rep.y, guest_w, guest_h);
                    actions.push(KeymapAction::TouchDown {
                        slot: rep.slot,
                        x: px,
                        y: py,
                    });
                } else {
                    actions.push(KeymapAction::TouchUp { slot: rep.slot });
                }
                rep.next_toggle = now + rep.half_period;
            }
        }

        actions
    }

    fn trigger_binding(
        &mut self,
        idx: usize,
        is_down: bool,
        guest_w: u32,
        guest_h: u32,
        now: Instant,
    ) -> Vec<KeymapAction> {
        let mut actions = Vec::new();
        let binding = match self.profile.bindings.get(idx) {
            Some(b) => b.clone(),
            None => return actions,
        };

        match binding {
            KeymapBinding::Tap { x, y, .. } => {
                if is_down {
                    if !self.active_taps.contains_key(&idx) && guest_w > 0 && guest_h > 0 {
                        if let Some(slot) = self.alloc_slot() {
                            let (px, py) = norm_to_px(x, y, guest_w, guest_h);
                            self.active_taps.insert(idx, slot);
                            actions.push(KeymapAction::TouchDown { slot, x: px, y: py });
                        }
                    }
                } else if let Some(slot) = self.active_taps.remove(&idx) {
                    actions.push(KeymapAction::TouchUp { slot });
                    self.free_slot(slot);
                }
            }
            KeymapBinding::Swipe {
                x1,
                y1,
                x2,
                y2,
                duration_ms,
                steps,
                ..
            } => {
                if is_down
                    && guest_w > 0
                    && guest_h > 0
                    && !self.active_swipes.iter().any(|s| s.binding_idx == idx)
                {
                    if let Some(slot) = self.alloc_slot() {
                        let dur = Duration::from_millis(
                            duration_ms.unwrap_or(DEFAULT_SWIPE_DURATION_MS).max(16) as u64,
                        );
                        let step_count = steps.unwrap_or(DEFAULT_SWIPE_STEPS).max(1);
                        let (px, py) = norm_to_px(x1, y1, guest_w, guest_h);
                        self.active_swipes.push(ActiveSwipe {
                            binding_idx: idx,
                            slot,
                            start: now,
                            duration: dur,
                            steps: step_count,
                            x1,
                            y1,
                            x2,
                            y2,
                            last_step: 0,
                        });
                        actions.push(KeymapAction::TouchDown { slot, x: px, y: py });
                    }
                }
            }
            KeymapBinding::RepeatTap {
                x, y, interval_ms, ..
            } => {
                if is_down {
                    if !self.active_repeats.contains_key(&idx) && guest_w > 0 && guest_h > 0 {
                        if let Some(slot) = self.alloc_slot() {
                            let interval = interval_ms.unwrap_or(DEFAULT_REPEAT_INTERVAL_MS);
                            let half_period = Duration::from_millis((interval / 2).max(20) as u64);
                            let (px, py) = norm_to_px(x, y, guest_w, guest_h);
                            self.active_repeats.insert(
                                idx,
                                ActiveRepeat {
                                    slot,
                                    x,
                                    y,
                                    half_period,
                                    next_toggle: now + half_period,
                                    is_down: true,
                                },
                            );
                            actions.push(KeymapAction::TouchDown { slot, x: px, y: py });
                        }
                    }
                } else if let Some(rep) = self.active_repeats.remove(&idx) {
                    if rep.is_down {
                        actions.push(KeymapAction::TouchUp { slot: rep.slot });
                    }
                    self.free_slot(rep.slot);
                }
            }
            KeymapBinding::KeyRemap { linux_code, .. } => {
                if is_down {
                    if !self.active_remaps.contains_key(&idx) {
                        self.active_remaps.insert(idx, linux_code);
                        actions.push(KeymapAction::GuestKey {
                            code: linux_code,
                            down: true,
                        });
                    }
                } else if let Some(code) = self.active_remaps.remove(&idx) {
                    actions.push(KeymapAction::GuestKey { code, down: false });
                }
            }
            KeymapBinding::Dpad { .. } => {}
        }

        actions
    }

    fn update_dpad(&mut self, idx: usize, guest_w: u32, guest_h: u32) -> Vec<KeymapAction> {
        let mut actions = Vec::new();
        let (cx_norm, cy_norm, radius, stick_opt) = match self.profile.bindings.get(idx) {
            Some(KeymapBinding::Dpad {
                x,
                y,
                radius,
                gamepad_stick,
                ..
            }) => (*x, *y, *radius, *gamepad_stick),
            _ => return actions,
        };

        let (dx, dy, existing_slot, last_x, last_y) = {
            let dpad = match self.active_dpads.get(&idx) {
                Some(d) => d,
                None => return actions,
            };
            let (sx, sy) = match stick_opt {
                Some(GamepadStick::LeftStick) if self.prev_gamepad.connected => {
                    apply_circular_deadzone(
                        self.prev_gamepad.lx,
                        self.prev_gamepad.ly,
                        STICK_DEADZONE,
                    )
                }
                Some(GamepadStick::RightStick) if self.prev_gamepad.connected => {
                    apply_circular_deadzone(
                        self.prev_gamepad.rx,
                        self.prev_gamepad.ry,
                        STICK_DEADZONE,
                    )
                }
                _ => (0.0, 0.0),
            };

            let (dx, dy) = if sx != 0.0 || sy != 0.0 {
                (sx, sy)
            } else {
                let kx = (dpad.right as i32 - dpad.left as i32) as f32;
                let ky = (dpad.down as i32 - dpad.up as i32) as f32;
                let mag = (kx * kx + ky * ky).sqrt();
                if mag > 0.0 {
                    (kx / mag, ky / mag)
                } else {
                    (0.0, 0.0)
                }
            };
            (dx, dy, dpad.slot, dpad.last_x, dpad.last_y)
        };

        if dx == 0.0 && dy == 0.0 {
            if let Some(slot) = existing_slot {
                if let Some(dpad) = self.active_dpads.get_mut(&idx) {
                    dpad.slot = None;
                }
                actions.push(KeymapAction::TouchUp { slot });
                self.free_slot(slot);
            }
            return actions;
        }

        if guest_w == 0 || guest_h == 0 {
            return actions;
        }

        let (cx, cy) = norm_to_px(cx_norm, cy_norm, guest_w, guest_h);
        let radius_px = radius.max(0.0) * guest_h as f32;
        let tx = (cx as f32 + dx * radius_px)
            .round()
            .clamp(0.0, guest_w.saturating_sub(1) as f32) as i32;
        let ty = (cy as f32 + dy * radius_px)
            .round()
            .clamp(0.0, guest_h.saturating_sub(1) as f32) as i32;

        if let Some(slot) = existing_slot {
            if tx != last_x || ty != last_y {
                if let Some(dpad) = self.active_dpads.get_mut(&idx) {
                    dpad.last_x = tx;
                    dpad.last_y = ty;
                }
                actions.push(KeymapAction::TouchDown { slot, x: tx, y: ty });
            }
        } else if let Some(slot) = self.alloc_slot() {
            if let Some(dpad) = self.active_dpads.get_mut(&idx) {
                dpad.slot = Some(slot);
                dpad.last_x = tx;
                dpad.last_y = ty;
            }
            actions.push(KeymapAction::TouchDown { slot, x: cx, y: cy });
            actions.push(KeymapAction::TouchDown { slot, x: tx, y: ty });
        }

        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn profile_json_round_trip_all_kinds() {
        let json = r#"{
            "version": 1,
            "name": "test",
            "enabled": true,
            "toggle_key": "F1",
            "bindings": [
                { "kind": "tap", "id": "pause", "label": "Pause", "key": "Space", "gamepad": "Start", "x": 0.9, "y": 0.1 },
                { "kind": "dpad", "id": "move", "up": "W", "down": "S", "left": "A", "right": "D", "gamepad_stick": "left_stick", "x": 0.2, "y": 0.7, "radius": 0.15 },
                { "kind": "swipe", "id": "deploy", "key": "R", "x1": 0.2, "y1": 0.9, "x2": 0.5, "y2": 0.5, "duration_ms": 100, "steps": 4 },
                { "kind": "repeat_tap", "id": "spam", "key": "F", "x": 0.5, "y": 0.5, "interval_ms": 60 },
                { "kind": "key_remap", "id": "back", "key": "Esc", "gamepad": "B", "linux_code": 158 }
            ]
        }"#;
        let profile: KeymapProfile = serde_json::from_str(json).unwrap();
        assert_eq!(profile.bindings.len(), 5);
        let serialized = serde_json::to_string(&profile).unwrap();
        let reparsed: KeymapProfile = serde_json::from_str(&serialized).unwrap();
        assert_eq!(profile, reparsed);
    }

    #[test]
    fn tap_press_repeat_suppression_and_release() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "tap".into(),
            enabled: true,
            toggle_key: None,
            bindings: vec![KeymapBinding::Tap {
                id: "t1".into(),
                label: None,
                key: Some("Space".into()),
                gamepad: None,
                x: 0.5,
                y: 0.5,
            }],
        });
        let now = Instant::now();
        let (c1, a1) = engine.handle_key(0x20, true, false, 1600, 900, now);
        assert!(c1);
        assert_eq!(
            a1,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 800,
                y: 450
            }]
        );

        let (c2, a2) = engine.handle_key(0x20, true, true, 1600, 900, now);
        assert!(c2);
        assert!(a2.is_empty());

        let (c3, a3) = engine.handle_key(0x20, false, false, 1600, 900, now);
        assert!(c3);
        assert_eq!(a3, vec![KeymapAction::TouchUp { slot: 1 }]);
    }

    #[test]
    fn dpad_single_axis_diagonal_and_release() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "dpad".into(),
            enabled: true,
            toggle_key: None,
            bindings: vec![KeymapBinding::Dpad {
                id: "m".into(),
                label: None,
                up: Some("W".into()),
                down: Some("S".into()),
                left: Some("A".into()),
                right: Some("D".into()),
                gamepad_stick: Some(GamepadStick::LeftStick),
                x: 0.5,
                y: 0.5,
                radius: 0.2,
            }],
        });
        let now = Instant::now();
        let (_, a_right) = engine.handle_key(b'D' as u32, true, false, 1600, 900, now);
        assert_eq!(a_right.len(), 2);
        assert_eq!(
            a_right[0],
            KeymapAction::TouchDown {
                slot: 1,
                x: 800,
                y: 450
            }
        );
        // radius_px = 0.2 * 900 = 180
        assert_eq!(
            a_right[1],
            KeymapAction::TouchDown {
                slot: 1,
                x: 980,
                y: 450
            }
        );

        let (_, a_diag) = engine.handle_key(b'W' as u32, true, false, 1600, 900, now);
        assert_eq!(a_diag.len(), 1);
        if let KeymapAction::TouchDown { slot, x, y } = a_diag[0] {
            assert_eq!(slot, 1);
            let dist = (((x - 800) as f32).powi(2) + ((y - 450) as f32).powi(2)).sqrt();
            assert!((dist - 180.0).abs() <= 1.5, "dist={}", dist);
        } else {
            panic!("expected TouchDown");
        }

        let (_, a_up_w) = engine.handle_key(b'W' as u32, false, false, 1600, 900, now);
        assert_eq!(
            a_up_w,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 980,
                y: 450
            }]
        );
        let (_, a_up_d) = engine.handle_key(b'D' as u32, false, false, 1600, 900, now);
        assert_eq!(a_up_d, vec![KeymapAction::TouchUp { slot: 1 }]);
    }

    #[test]
    fn swipe_interpolates_and_auto_releases() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "swipe".into(),
            enabled: true,
            toggle_key: None,
            bindings: vec![KeymapBinding::Swipe {
                id: "s1".into(),
                label: None,
                key: Some("R".into()),
                gamepad: None,
                x1: 0.0,
                y1: 0.0,
                x2: 1.0,
                y2: 0.0,
                duration_ms: Some(100),
                steps: Some(4),
            }],
        });
        let t0 = Instant::now();
        let (_, start_actions) = engine.handle_key(b'R' as u32, true, false, 1001, 501, t0);
        assert_eq!(
            start_actions,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 0,
                y: 0
            }]
        );
        assert!(engine.needs_tick());

        let mid = engine.tick(1001, 501, t0 + Duration::from_millis(50));
        assert_eq!(
            mid,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 500,
                y: 0
            }]
        );

        let end = engine.tick(1001, 501, t0 + Duration::from_millis(120));
        assert_eq!(
            end,
            vec![
                KeymapAction::TouchDown {
                    slot: 1,
                    x: 1000,
                    y: 0
                },
                KeymapAction::TouchUp { slot: 1 }
            ]
        );
        assert!(!engine.needs_tick());
    }

    #[test]
    fn repeat_tap_toggles_and_releases_cleanly() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "rep".into(),
            enabled: true,
            toggle_key: None,
            bindings: vec![KeymapBinding::RepeatTap {
                id: "r1".into(),
                label: None,
                key: Some("F".into()),
                gamepad: None,
                x: 0.5,
                y: 0.5,
                interval_ms: Some(60),
            }],
        });
        let t0 = Instant::now();
        let (_, down) = engine.handle_key(b'F' as u32, true, false, 1001, 1001, t0);
        assert_eq!(
            down,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 500,
                y: 500
            }]
        );
        let up_tick = engine.tick(1001, 1001, t0 + Duration::from_millis(35));
        assert_eq!(up_tick, vec![KeymapAction::TouchUp { slot: 1 }]);
        let down_tick = engine.tick(1001, 1001, t0 + Duration::from_millis(70));
        assert_eq!(
            down_tick,
            vec![KeymapAction::TouchDown {
                slot: 1,
                x: 500,
                y: 500
            }]
        );
        let (_, release) = engine.handle_key(b'F' as u32, false, false, 1001, 1001, t0);
        assert_eq!(release, vec![KeymapAction::TouchUp { slot: 1 }]);
        assert!(!engine.needs_tick());
    }

    #[test]
    fn toggle_key_and_release_all() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "toggle".into(),
            enabled: true,
            toggle_key: Some("F1".into()),
            bindings: vec![
                KeymapBinding::Tap {
                    id: "t".into(),
                    label: None,
                    key: Some("E".into()),
                    gamepad: None,
                    x: 0.5,
                    y: 0.5,
                },
                KeymapBinding::KeyRemap {
                    id: "b".into(),
                    label: None,
                    key: Some("Esc".into()),
                    gamepad: None,
                    linux_code: 158,
                },
            ],
        });
        let now = Instant::now();
        engine.handle_key(b'E' as u32, true, false, 1600, 900, now);
        engine.handle_key(0x1B, true, false, 1600, 900, now);

        let (consumed, actions) = engine.handle_key(0x70, true, false, 1600, 900, now);
        assert!(consumed);
        assert!(!engine.is_enabled());
        assert_eq!(actions.len(), 2);

        let (consumed_disabled, _) = engine.handle_key(b'E' as u32, true, false, 1600, 900, now);
        assert!(!consumed_disabled);
    }

    #[test]
    fn gamepad_buttons_and_stick_deadzone() {
        let mut engine = KeymapEngine::new();
        engine.load_profile(KeymapProfile {
            version: 1,
            name: "gp".into(),
            enabled: true,
            toggle_key: None,
            bindings: vec![
                KeymapBinding::Tap {
                    id: "a".into(),
                    label: None,
                    key: None,
                    gamepad: Some("A".into()),
                    x: 0.8,
                    y: 0.8,
                },
                KeymapBinding::Dpad {
                    id: "ls".into(),
                    label: None,
                    up: None,
                    down: None,
                    left: None,
                    right: None,
                    gamepad_stick: Some(GamepadStick::LeftStick),
                    x: 0.5,
                    y: 0.5,
                    radius: 0.2,
                },
            ],
        });
        let now = Instant::now();
        let small = GamepadSnapshot {
            connected: true,
            buttons: 0,
            lx: 0.1,
            ly: -0.05,
            ..Default::default()
        };
        assert!(engine
            .handle_gamepad_state(&small, 1600, 900, now)
            .is_empty());

        let active = GamepadSnapshot {
            connected: true,
            buttons: GamepadButton::A.mask(),
            lx: 1.0,
            ly: 0.0,
            ..Default::default()
        };
        let a1 = engine.handle_gamepad_state(&active, 1600, 900, now);
        assert!(a1.iter().any(|a| matches!(a, KeymapAction::TouchDown { x: 1279, y: 719, .. })));
        assert!(a1.iter().any(|a| matches!(a, KeymapAction::TouchDown { x: 980, y: 450, .. })));

        let disconnected = GamepadSnapshot::default();
        let a2 = engine.handle_gamepad_state(&disconnected, 1600, 900, now);
        assert_eq!(a2.len(), 2);
        assert!(a2.iter().all(|a| matches!(a, KeymapAction::TouchUp { .. })));
    }
}
