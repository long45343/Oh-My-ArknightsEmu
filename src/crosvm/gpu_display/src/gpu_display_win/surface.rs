// Copyright 2022 The ChromiumOS Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::ops::ControlFlow;
use std::ops::Deref;
#[cfg(feature = "gfxstream_display")]
use std::os::raw::c_int;
#[cfg(feature = "gfxstream_display")]
use std::os::raw::c_void;
use std::rc::Rc;
use std::sync::Arc;
use std::sync::Weak;
use std::time::Instant;

use anyhow::Context;
use anyhow::Result;
use base::error;
use base::info;
use base::warn;
use base::Event;
use base::Tube;
use euclid::size2;
use euclid::Box2D;
use euclid::Size2D;
use metrics::sys::windows::Metrics;
use sync::Mutex;
use vm_control::gpu::DisplayMode;
use vm_control::gpu::DisplayParameters;
use win_util::keys_down;
use winapi::shared::minwindef::HIWORD;
use winapi::shared::minwindef::LOWORD;
use winapi::shared::minwindef::LPARAM;
use winapi::shared::minwindef::LRESULT;
use winapi::shared::minwindef::TRUE;
use winapi::shared::minwindef::WPARAM;
use winapi::shared::windef::RECT;
use winapi::um::winuser::SetFocus;
use winapi::um::winuser::VK_F4;
use winapi::um::winuser::VK_MENU;
use winapi::um::winuser::WMSZ_BOTTOM;
use winapi::um::winuser::WMSZ_BOTTOMLEFT;
use winapi::um::winuser::WMSZ_BOTTOMRIGHT;
use winapi::um::winuser::WMSZ_LEFT;
use winapi::um::winuser::WMSZ_RIGHT;
use winapi::um::winuser::WMSZ_TOP;
use winapi::um::winuser::WMSZ_TOPLEFT;
use winapi::um::winuser::WMSZ_TOPRIGHT;
use winapi::um::winuser::WM_CLOSE;

use super::keyboard_input_manager::KeyboardInputManager;
use super::math_util::Size;
use super::math_util::Size2DCheckedCast;
use super::math_util::SizeExtension;
use super::mouse_input_manager::MouseInputManager;
use super::virtual_display_manager::NoopVirtualDisplayManager as VirtualDisplayManager;
#[cfg(feature = "gfxstream_display")]
use super::window::BasicWindow;
use super::window::GuiWindow;
use super::window_manager::NoopWindowManager as WindowManager;
use super::window_message_processor::GeneralMessage;
use super::window_message_processor::SurfaceResources;
use super::window_message_processor::MouseMessage;
use super::window_message_processor::WindowMessage;
use super::window_message_processor::WindowPosMessage;
use super::window_message_processor::HANDLE_WINDOW_MESSAGE_TIMEOUT;
use super::HostDisplayWrapper;
use super::HostWindowSpace;
use super::MouseMode;
use crate::EventDeviceKind;

#[cfg(feature = "gfxstream_display")]
#[link(name = "gfxstream_backend")]
extern "C" {
    fn gfxstream_backend_setup_window(
        hwnd: *const c_void,
        window_x: c_int,
        window_y: c_int,
        window_width: c_int,
        window_height: c_int,
        fb_width: c_int,
        fb_height: c_int,
    );
}

// Updates the rectangle in the window's client area to which gfxstream renders.
fn update_virtual_display_projection(
    #[allow(unused)] host_display: impl Deref<Target = HostDisplayWrapper>,
    #[allow(unused)] window: &GuiWindow,
    #[allow(unused)] projection_box: &Box2D<i32, HostWindowSpace>,
) {
    #[cfg(feature = "vulkan_display")]
    if let HostDisplayWrapper::Initialized(ref host_display) = *host_display {
        if let Err(err) = host_display
            .move_window(&projection_box.cast_unit())
            .with_context(|| "move the subwindow")
        {
            error!("{:?}", err);
        }
        #[cfg(feature = "gfxstream_display")]
        return;
    }

    // Safe because `Window` object won't outlive the HWND.
    #[cfg(feature = "gfxstream_display")]
    unsafe {
        gfxstream_backend_setup_window(
            window.handle() as *const c_void,
            projection_box.min.x,
            projection_box.min.y,
            projection_box.width(),
            projection_box.height(),
            projection_box.width(),
            projection_box.height(),
        );
    }
}

#[allow(dead_code)]
#[derive(Clone)]
pub(crate) struct DisplayProperties {
    pub start_hidden: bool,
    pub is_fullscreen: bool,
    pub window_width: u32,
    pub window_height: u32,
}

impl From<&DisplayParameters> for DisplayProperties {
    fn from(params: &DisplayParameters) -> Self {
        let is_fullscreen = matches!(params.mode, DisplayMode::BorderlessFullScreen(_));
        let (window_width, window_height) = params.get_window_size();

        Self {
            start_hidden: params.hidden,
            is_fullscreen,
            window_width,
            window_height,
        }
    }
}

pub struct Surface {
    surface_id: u32,
    mouse_input: MouseInputManager,
    window_manager: WindowManager,
    virtual_display_manager: VirtualDisplayManager,
    #[allow(dead_code)]
    gpu_main_display_tube: Option<Rc<Tube>>,
    host_display: Arc<Mutex<HostDisplayWrapper>>,
    /// 运行期改分辨率（拖窗口改 guest 模式）已经废弃：分辨率只在启动时决定，拖窗口只做等比缩放。
    /// 字段保留是为了将来若恢复该功能时不必重新接一遍链路。
    #[allow(dead_code)]
    pending_resize: Arc<Mutex<Option<(u32, u32)>>>,
    /// 同上（运行期改分辨率已废弃）。切记：绝不能拿 close_requested_event 代替它，
    /// 那是「关窗」语义，signal 会让整个 VM 退出。
    #[allow(dead_code)]
    resize_event: Option<Event>,
    /// 窗口当前位置与外框尺寸 (x, y, w, h)；surface 重建时窗口会被隐藏并丢位置，得靠它恢复。
    last_window_rect: Arc<Mutex<Option<(i32, i32, i32, i32)>>>,
    /// 是否正处在拖拽缩放过程中。拖拽期间只更新视口状态、不重建 gfxstream 子窗口，
    /// 否则每一帧 WM_SIZE 都会重建交换链，实测会掉帧甚至闪黑。
    is_sizing: bool,
}

impl Surface {
    pub fn new(
        surface_id: u32,
        window: &GuiWindow,
        _metrics: Option<Weak<Metrics>>,
        display_params: &DisplayParameters,
        resources: SurfaceResources,
        host_display: Arc<Mutex<HostDisplayWrapper>>,
        pending_resize: Arc<Mutex<Option<(u32, u32)>>>,
        initial_pos_applied: Arc<Mutex<bool>>,
        resize_event: Option<Event>,
        last_window_rect: Arc<Mutex<Option<(i32, i32, i32, i32)>>>,
    ) -> Result<Self> {
        static CONTEXT_MESSAGE: &str = "When creating Surface";
        info!(
            "Creating surface {} to associate with scanout {}",
            surface_id,
            window.scanout_id()
        );

        // 宿主视口必须取窗口的真实客户区，不能从 display_params 猜：
        // surface 重建发生在 WM_SIZE 之后，新 Surface 收不到那次尺寸变化，
        // 用 display_params（重建时可能还是旧值）会让投影框和 gfxstream 子窗口停在旧尺寸，
        // 表现为画面偏右、左侧整块黑。
        let initial_host_viewport_size = match window.get_client_rect() {
            Ok(rect) if rect.size.width > 0 && rect.size.height > 0 => rect.size,
            _ => {
                // 首次创建或窗口被最小化到 0x0 时没有可信的客户区，退回显示参数。
                let (width, height) = display_params.get_virtual_display_size();
                size2(width as i32, height as i32)
            }
        };
        info!(
            "Host viewport from window client rect: {:?}",
            initial_host_viewport_size
        );
        let virtual_display_size = {
            let (width, height) = display_params.get_virtual_display_size();
            size2(width, height).checked_cast()
        };
        let virtual_display_manager =
            VirtualDisplayManager::new(&initial_host_viewport_size, &virtual_display_size);
        // This will make gfxstream initialize the child window to which it will render.
        update_virtual_display_projection(
            host_display.lock(),
            window,
            &virtual_display_manager.get_virtual_display_projection_box(),
        );

        let SurfaceResources {
            display_event_dispatcher,
            gpu_main_display_tube,
        } = resources;

        let mouse_input = MouseInputManager::new(
            window,
            *virtual_display_manager.get_host_to_guest_transform(),
            virtual_display_size.checked_cast(),
            display_event_dispatcher,
        );

        Ok(Surface {
            surface_id,
            mouse_input,
            window_manager: WindowManager::new(
                window,
                &display_params.into(),
                initial_host_viewport_size,
                gpu_main_display_tube.clone(),
                initial_pos_applied,
                last_window_rect.clone(),
            )
            .context(CONTEXT_MESSAGE)?,
            virtual_display_manager,
            gpu_main_display_tube,
            host_display,
            pending_resize,
            resize_event,
            last_window_rect,
            is_sizing: false,
        })
    }

    pub fn surface_id(&self) -> u32 {
        self.surface_id
    }

    pub fn virtual_display_size(&self) -> (u32, u32) {
        let size = self.virtual_display_manager.get_virtual_display_size();
        (size.width.max(0) as u32, size.height.max(0) as u32)
    }

    fn handle_key_event(
        &mut self,
        window: &GuiWindow,
        _key_down: bool,
        w_param: WPARAM,
        _l_param: LPARAM,
    ) {
        // Since we handle WM_SYSKEYDOWN we have to handle Alt-F4 ourselves.
        if (w_param == VK_MENU as usize || w_param == VK_F4 as usize)
            && keys_down(&[VK_MENU, VK_F4])
        {
            info!("Got alt-F4 w_param={}, posting WM_CLOSE", w_param);
            if let Err(e) =
                window.post_message(WM_CLOSE, /* w_param */ 0, /* l_param */ 0)
            {
                error!("Failed to post WM_CLOSE: {:?}", e);
            }
        }
    }

    fn set_mouse_mode(&mut self, window: &GuiWindow, mouse_mode: MouseMode) {
        self.mouse_input
            .handle_change_mouse_mode_request(window, mouse_mode);
    }

    fn update_host_viewport_size(
        &mut self,
        window: &GuiWindow,
        host_viewport_size: &Size2D<i32, HostWindowSpace>,
        apply_projection: bool,
    ) {
        let start = Instant::now();

        self.virtual_display_manager
            .update_host_guest_transforms(host_viewport_size);
        self.mouse_input.update_host_to_guest_transform(
            *self.virtual_display_manager.get_host_to_guest_transform(),
        );

        // 拖拽期间延后重建 gfxstream 子窗口：每一帧都重建交换链会掉帧、甚至闪黑。
        // 松手时再一次性应用最终尺寸。
        if !apply_projection {
            return;
        }

        let virtual_display_projection_box = self
            .virtual_display_manager
            .get_virtual_display_projection_box();
        info!(
            "Updating host viewport size to {:?}, projecting to {:?} (letterbox if different)",
            host_viewport_size, virtual_display_projection_box
        );
        update_virtual_display_projection(
            self.host_display.lock(),
            window,
            &virtual_display_projection_box,
        );

        let elapsed = start.elapsed();
        let elapsed_millis = elapsed.as_millis();
        if elapsed < HANDLE_WINDOW_MESSAGE_TIMEOUT {
            info!(
                "Finished updating host viewport size in {}ms",
                elapsed_millis
            );
        } else {
            warn!(
                "Window might have been hung since updating host viewport size took \
                        too long ({}ms)!",
                elapsed_millis
            );
        }
    }

    /// Called once when it is safe to assume all future messages targeting `window` will be
    /// dispatched to this `Surface`.
    fn on_message_dispatcher_attached(&mut self, window: &GuiWindow) {
        // `WindowManager` relies on window messages to properly set initial window pos.
        // We might see a suboptimal UI if any error occurs here, such as having black bars. Instead
        // of crashing the emulator, we would just log the error and still allow the user to
        // experience the app.
        if let Err(e) = self.window_manager.set_initial_window_pos(window) {
            error!("Failed to set initial window pos: {:#?}", e);
        }
    }

    /// Called whenever any window message is retrieved. Returns None if `DefWindowProcW()` should
    /// be called after our processing.
    #[inline]
    pub fn handle_window_message(
        &mut self,
        window: &GuiWindow,
        message: WindowMessage,
    ) -> Option<LRESULT> {
        if window.is_child()
            && matches!(
                message,
                WindowMessage::Mouse(MouseMessage::LeftMouseButton { is_down: true, .. })
            )
        {
            // SAFETY: `window` is alive for the duration of this message handler.
            unsafe {
                SetFocus(window.handle());
            }
        }
        if let ControlFlow::Break(ret) = self.mouse_input.handle_window_message(window, &message) {
            return ret;
        }

        // Just return 0 for most of the messages we processed.
        let mut ret: Option<LRESULT> = Some(0);
        match message {
            WindowMessage::Key {
                is_sys_key: _,
                is_down,
                w_param,
                l_param,
            } => self.handle_key_event(window, is_down, w_param, l_param),
            WindowMessage::WindowPos(window_pos_msg) => {
                ret = self.handle_window_pos_message(window, window_pos_msg)
            }
            WindowMessage::DisplayChange => self.window_manager.handle_display_change(window),
            WindowMessage::HostViewportChange { l_param } => {
                self.on_host_viewport_change(window, l_param)
            }
            // The following messages are handled by other modules.
            WindowMessage::WindowActivate { .. }
            | WindowMessage::Mouse(_)
            | WindowMessage::KeyboardFocus => (),
            WindowMessage::Other(..) => {
                // Request default processing for messages that we don't explicitly handle.
                ret = None;
            }
        }
        ret
    }

    #[inline]
    pub fn handle_general_message(
        &mut self,
        window: &GuiWindow,
        message: &GeneralMessage,
        keyboard_input_manager: &KeyboardInputManager,
    ) {
        match message {
            GeneralMessage::MessageDispatcherAttached => {
                self.on_message_dispatcher_attached(window)
            }
            GeneralMessage::RawInputEvent(raw_input) => {
                self.mouse_input.handle_raw_input_event(window, *raw_input)
            }
            GeneralMessage::GuestEvent {
                event_device_kind,
                event,
            } => {
                if let EventDeviceKind::Keyboard = event_device_kind {
                    keyboard_input_manager.handle_guest_event(window, *event);
                }
            }
            GeneralMessage::SetMouseMode(mode) => self.set_mouse_mode(window, *mode),
        }
    }

    /// Returns None if `DefWindowProcW()` should be called after our processing.
    #[inline]
    fn handle_window_pos_message(
        &mut self,
        window: &GuiWindow,
        message: WindowPosMessage,
    ) -> Option<LRESULT> {
        self.window_manager
            .handle_window_pos_message(window, &message);
        match message {
            WindowPosMessage::WindowPosChanged { .. } => {
                // Request default processing, otherwise `WM_SIZE` and `WM_MOVE` won't be sent.
                // https://learn.microsoft.com/en-us/windows/win32/winmsg/wm-windowposchanged#remarks
                return None;
            }
            // "An application should return TRUE if it processes this message."
            WindowPosMessage::WindowSizeChanging { w_param, l_param } => {
                // 拖边框时按住 guest 的宽高比，窗口和画面永远不会错位。
                self.enforce_aspect_ratio_on_sizing(window, w_param, l_param);
                return Some(TRUE as LRESULT);
            }
            // 窗口尺寸变了：只更新视口状态。拖拽过程中不重建 gfxstream 子窗口（节流）。
            //
            // 尺寸直接读客户区，不用 WM_SIZE 的 lParam：两者在 DPI 缩放下可能差 1 px，
            // 而 gfxstream 子窗口就按这个值摆放，差 1 px 就是一条能看见的细黑边。
            WindowPosMessage::WindowSizeChanged { .. } => {
                if let Ok(client_rect) = window.get_client_rect() {
                    if client_rect.width() > 0 && client_rect.height() > 0 {
                        self.update_host_viewport_size(window, &client_rect.size, !self.is_sizing);
                    }
                }
            }
            WindowPosMessage::EnterSizeMove => {
                self.is_sizing = true;
            }
            // 拖拽结束：记住窗口位置，并把最终尺寸一次性应用给 gfxstream。
            WindowPosMessage::ExitSizeMove => {
                self.is_sizing = false;
                if let Ok(window_rect) = window.get_window_rect() {
                    *self.last_window_rect.lock() = Some((
                        window_rect.origin.x,
                        window_rect.origin.y,
                        window_rect.size.width,
                        window_rect.size.height,
                    ));
                }
                if let Ok(client_rect) = window.get_client_rect() {
                    let size = client_rect.size;
                    if size.width > 0 && size.height > 0 {
                        self.update_host_viewport_size(window, &size, true);
                    }
                }
            }
            _ => (),
        }
        Some(0)
    }

    /// guest 分辨率的宽高比；窗口尚未拿到有效尺寸时返回 0，表示不做约束。
    fn aspect_ratio(&self, _window: &GuiWindow) -> f32 {
        let size = self.virtual_display_manager.get_virtual_display_size();
        if size.width > 0 && size.height > 0 {
            size.width as f32 / size.height as f32
        } else {
            0.0
        }
    }

    /// 处理 `WM_SIZING`：按 guest 宽高比修正窗口矩形，保证拖边框时窗口不会变形。
    ///
    /// 关键点：比例必须按**客户区**算。直接用整窗矩形会把标题栏和边框的固定开销
    /// 算进比例里，结果就是画面和窗口始终差几十像素（表现为边缘黑边）。
    fn enforce_aspect_ratio_on_sizing(&self, window: &GuiWindow, w_param: WPARAM, l_param: LPARAM) {
        let aspect_ratio = self.aspect_ratio(window);
        if aspect_ratio <= 0.0 {
            return;
        }
        let rect_ptr = l_param as *mut RECT;
        if rect_ptr.is_null() {
            return;
        }
        // SAFETY: Windows 在 WM_SIZING 里传入一个指向可修改 RECT 的指针。
        let window_rect = unsafe { &mut *rect_ptr };

        // 非客户区开销 = 整窗尺寸 - 客户区尺寸（边框 + 标题栏）。
        // 这里必须用真实的差值：拿整窗尺寸当开销会让客户区被算成 1x1，比例彻底失真，
        // 实测会把窗口拉成一万多像素宽。
        let (Ok(current_window_rect), Ok(current_client_rect)) =
            (window.get_window_rect(), window.get_client_rect())
        else {
            return;
        };
        let nc_width = (current_window_rect.width() - current_client_rect.width()).max(0);
        let nc_height = (current_window_rect.height() - current_client_rect.height()).max(0);

        // 客户区最小短边，避免拖到 0 之后比例算不出来、窗口开始漂移。
        const MIN_CLIENT_SHORT_EDGE: i32 = 320;

        let client_width = (window_rect.right - window_rect.left - nc_width).max(1);
        let client_height = (window_rect.bottom - window_rect.top - nc_height).max(1);

        // 拖上下边时以高定宽；拖左右边和四角时以宽定高。
        let should_adjust_width = matches!(w_param as u32, WMSZ_TOP | WMSZ_BOTTOM);
        let min_client_width = (MIN_CLIENT_SHORT_EDGE as f32 * aspect_ratio).round() as i32;
        let min_client_height = MIN_CLIENT_SHORT_EDGE;

        let mut target_client = Size::create_and_enforce_aspect_ratio(
            &Size::new(client_width, client_height),
            aspect_ratio,
            should_adjust_width,
        );
        target_client.width = target_client.width.max(min_client_width);
        target_client.height = target_client.height.max(min_client_height);
        // 最小尺寸会把比例顶歪，按同一比例再算一次。
        let target_client = Size::create_and_enforce_aspect_ratio(
            &target_client,
            aspect_ratio,
            should_adjust_width,
        );

        let target_window_width = target_client.width + nc_width;
        let target_window_height = target_client.height + nc_height;

        match w_param as u32 {
            WMSZ_LEFT => {
                window_rect.left = window_rect.right - target_window_width;
                window_rect.bottom = window_rect.top + target_window_height;
            }
            WMSZ_RIGHT => {
                window_rect.right = window_rect.left + target_window_width;
                window_rect.bottom = window_rect.top + target_window_height;
            }
            WMSZ_TOP => {
                window_rect.top = window_rect.bottom - target_window_height;
                window_rect.right = window_rect.left + target_window_width;
            }
            WMSZ_BOTTOM => {
                window_rect.bottom = window_rect.top + target_window_height;
                window_rect.right = window_rect.left + target_window_width;
            }
            WMSZ_TOPLEFT => {
                window_rect.left = window_rect.right - target_window_width;
                window_rect.top = window_rect.bottom - target_window_height;
            }
            WMSZ_TOPRIGHT => {
                window_rect.right = window_rect.left + target_window_width;
                window_rect.top = window_rect.bottom - target_window_height;
            }
            WMSZ_BOTTOMLEFT => {
                window_rect.left = window_rect.right - target_window_width;
                window_rect.bottom = window_rect.top + target_window_height;
            }
            WMSZ_BOTTOMRIGHT => {
                window_rect.right = window_rect.left + target_window_width;
                window_rect.bottom = window_rect.top + target_window_height;
            }
            _ => (),
        }
    }

    #[inline]
    fn on_host_viewport_change(&mut self, window: &GuiWindow, l_param: LPARAM) {
        let new_size = size2(LOWORD(l_param as u32) as i32, HIWORD(l_param as u32) as i32);
        self.update_host_viewport_size(window, &new_size, true);
    }
}
