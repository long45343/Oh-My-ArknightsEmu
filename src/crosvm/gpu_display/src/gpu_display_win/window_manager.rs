// Copyright 2023 The ChromiumOS Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::rc::Rc;
use std::sync::Arc;

use anyhow::Result;
use base::info;
use base::Tube;
use euclid::point2;
use euclid::size2;
use sync::Mutex;
use winapi::shared::windef::RECT;
use winapi::um::winuser::AdjustWindowRectEx;
use winapi::um::winuser::GetClientRect;
use winapi::um::winuser::GetWindowLongW;
use winapi::um::winuser::GWL_EXSTYLE;
use winapi::um::winuser::GWL_STYLE;
use winapi::um::winuser::SWP_NOACTIVATE;
use winapi::um::winuser::SWP_NOMOVE;
use winapi::um::winuser::SWP_NOSIZE;
use winapi::um::winuser::SWP_NOZORDER;
use winapi::um::winuser::SWP_SHOWWINDOW;

use super::math_util::Rect;
use super::math_util::Size;
use super::surface::DisplayProperties;
use super::window::BasicWindow;
use super::window::GuiWindow;
use super::window_message_processor::WindowPosMessage;

pub(crate) struct NoopWindowManager {
    // 本地修改：保存显示参数，用于给窗口设置合适尺寸并显示出来。
    display_properties: DisplayProperties,
    /// 顶层窗口是否已经做过初始定位。Surface 会随分辨率变化反复重建，
    /// 但窗口只有一个；靠这个标志把「首次定位」和「重建」区分开，重建时不再挪窗口。
    /// 不能用 IsWindowVisible 判断：窗口最小化时客户区是 0x0，会被误判成首次。
    initial_pos_applied: Arc<Mutex<bool>>,
    /// 用户把窗口拖到的位置与外框尺寸 (x, y, w, h)；surface 重建时窗口会被隐藏并丢位置，
    /// 而重建用的 display_params 可能还是旧值，所以尺寸也必须从这里取。
    last_window_rect: Arc<Mutex<Option<(i32, i32, i32, i32)>>>,
}

impl NoopWindowManager {
    /// If initialized in fullscreen mode, we would use 16:9 aspect ratio when switching to windowed
    /// mode. Note that the caller should call `set_initial_window_pos()` after window messages can
    /// be routed to `WindowManager`.
    pub fn new(
        _window: &GuiWindow,
        display_properties: &DisplayProperties,
        _initial_host_viewport_size: Size,
        _gpu_main_display_tube: Option<Rc<Tube>>,
        initial_pos_applied: Arc<Mutex<bool>>,
        last_window_rect: Arc<Mutex<Option<(i32, i32, i32, i32)>>>,
    ) -> Result<Self> {
        Ok(Self {
            display_properties: display_properties.clone(),
            initial_pos_applied,
            last_window_rect,
        })
    }

    /// This should be called only after window messages can be routed to `WindowManager`, since we
    /// rely on them to properly set the host viewport size after resizing the window.
    pub fn set_initial_window_pos(&mut self, window: &GuiWindow) -> Result<()> {
        let client_w = self.display_properties.window_width as i32;
        let client_h = self.display_properties.window_height as i32;

        // SAFETY:
        // Safe because `GuiWindow` object won't outlive the HWND.
        let hwnd = unsafe { window.handle() };
        // SAFETY:
        // Safe because `hwnd` is a valid window handle.
        let style = unsafe { GetWindowLongW(hwnd, GWL_STYLE) } as u32;
        // SAFETY:
        // Safe because `hwnd` is a valid window handle.
        let ex_style = unsafe { GetWindowLongW(hwnd, GWL_EXSTYLE) } as u32;

        let mut r = RECT {
            left: 0,
            top: 0,
            right: client_w,
            bottom: client_h,
        };
        // SAFETY:
        // Safe because `r` points to a valid RECT and the styles are valid.
        unsafe { AdjustWindowRectEx(&mut r, style, 0, ex_style) };
        let window_w = r.right - r.left;
        let window_h = r.bottom - r.top;

        if window.is_child() {
            *self.initial_pos_applied.lock() = true;
            let current = window.get_client_rect()?;
            if current.size.width <= 1 || current.size.height <= 1 {
                let mut pr = RECT {
                    left: 0,
                    top: 0,
                    right: client_w,
                    bottom: client_h,
                };
                // SAFETY: `window.parent_hwnd()` was validated with `IsWindow` on creation.
                unsafe {
                    GetClientRect(window.parent_hwnd(), &mut pr);
                }
                let pw = (pr.right - pr.left).max(1);
                let ph = (pr.bottom - pr.top).max(1);
                window.set_pos(
                    &Rect::new(point2(0, 0), size2(pw, ph)),
                    SWP_SHOWWINDOW | SWP_NOZORDER | SWP_NOACTIVATE,
                )?;
            } else {
                window.set_pos(
                    &Rect::new(point2(0, 0), current.size),
                    SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW | SWP_NOZORDER | SWP_NOACTIVATE,
                )?;
            }
            return Ok(());
        }

        let first_time = {
            let mut applied = self.initial_pos_applied.lock();
            let first_time = !*applied;
            *applied = true;
            first_time
        };

        if !first_time {
            // surface 重建：位置要用用户拖到的地方，尺寸跟着新的显示参数，
            // 并且必须重新 set_pos —— 释放旧 surface 时窗口被隐藏，位置也被丢掉，
            // 只 show() 不重设位置，窗口会停在屏幕外（用户看到的就是「闪退」）。
            let saved = *self.last_window_rect.lock();
            let (x, y, w, h) = saved.unwrap_or((100, 100, window_w, window_h));
            info!(
                "Reusing window rect ({}, {}, {}x{}); display_params says client {}x{}",
                x, y, w, h, client_w, client_h
            );
            window.set_pos(
                &Rect::new(point2(x, y), size2(w, h)),
                SWP_SHOWWINDOW | SWP_NOZORDER,
            )?;
            return Ok(());
        }

        info!(
            "Setting initial window pos: client {}x{}, window {}x{}, hidden={}",
            client_w, client_h, window_w, window_h, self.display_properties.start_hidden
        );
        if !self.display_properties.start_hidden {
            let window_rect = Rect::new(point2(100, 100), size2(window_w, window_h));
            window.set_pos(&window_rect, SWP_SHOWWINDOW | SWP_NOZORDER)?;
        }
        Ok(())
    }

    pub fn handle_display_change(&mut self, _window: &GuiWindow) {}

    pub fn handle_window_pos_message(&mut self, _window: &GuiWindow, _message: &WindowPosMessage) {}
}
