// Copyright 2022 The ChromiumOS Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::cell::RefCell;
use std::collections::HashMap;
use std::io::ErrorKind;
use std::marker::PhantomPinned;
use std::os::raw::c_void;
use std::path::Path;
use std::pin::Pin;
use std::rc::Rc;
use std::time::Instant;
use std::ptr::null_mut;

use anyhow::bail;
use anyhow::Context;
use anyhow::Result;
use base::error;
use base::info;
use base::Event;
use base::Tube;
use cros_tracing::trace_event;
use linux_input_sys::virtio_input_event;
#[cfg(feature = "kiwi")]
use vm_control::ServiceSendToGpu;
use win_util::win32_wide_string;
use winapi::shared::minwindef::LRESULT;
use winapi::shared::windef::HWND;
use winapi::um::winuser::DefWindowProcW;
use winapi::um::winuser::GetForegroundWindow;
use winapi::um::winuser::IsChild;
use winapi::um::winuser::IsWindowVisible;
use winapi::um::winuser::PostQuitMessage;
use winapi::um::winuser::RemovePropW;
use winapi::um::winuser::SetWindowPos;
use winapi::um::winuser::ShowWindow;
use winapi::um::winuser::HRAWINPUT;
use winapi::um::winuser::SWP_HIDEWINDOW;
use winapi::um::winuser::SWP_NOACTIVATE;
use winapi::um::winuser::SWP_NOZORDER;
use winapi::um::winuser::SWP_SHOWWINDOW;
use winapi::um::winuser::SW_HIDE;
use winapi::um::winuser::SW_SHOWNA;
use winapi::um::winuser::WM_ACTIVATE;
use winapi::um::winuser::WM_CLOSE;
use winapi::um::winuser::WM_INPUT;
use winapi::um::winuser::WM_KEYDOWN;
use winapi::um::winuser::WM_KEYUP;
use winapi::um::winuser::WM_NCDESTROY;

use super::control_pipe::clamp_external_touch_slot;
use super::control_pipe::ControlCommand;
use super::control_pipe::ControlPipeServer;
use super::control_pipe::ControlRequest;
use super::gamepad_xinput::GamepadPoller;
use super::gamepad_xinput::KeymapTicker;
use super::keyboard_input_manager::KeyboardInputManager;
use super::keymap_engine::GamepadSnapshot;
use super::keymap_engine::KeymapAction;
use super::keymap_engine::KeymapEngine;
use super::window::BasicWindow;
use super::window::GuiWindow;
use super::window::MessageOnlyWindow;
use super::window::MessagePacket;
use super::window_message_processor::*;
use super::MouseMode;
use super::ObjectId;
use crate::EventDevice;
use crate::EventDeviceKind;

/// The pointer to dispatcher will be stored with HWND using `SetPropW()` with the following name.
pub(crate) const DISPATCHER_PROPERTY_NAME: &str = "PROP_WND_MSG_DISPATCHER";

/// Tracks the ids of all event devices in one kind. For each kind, we either have one event device
/// shared by all scanouts (guest displays), or one per scanout.
enum EventDeviceIds {
    GlobalDevice(ObjectId),
    PerScanoutDevices(Vec<ObjectId>),
}

/// This class is used to dispatch input events from the display to the guest input device. It is
/// also used to receive events from the input device (e.g. guest) on behalf of the window so they
/// can be routed back to the window for processing.
#[derive(Clone)]
pub struct DisplayEventDispatcher {
    event_devices: Rc<RefCell<HashMap<ObjectId, EventDevice>>>,
    event_device_ids: Rc<RefCell<HashMap<EventDeviceKind, EventDeviceIds>>>,
}

impl DisplayEventDispatcher {
    pub fn new() -> Self {
        Self {
            event_devices: Default::default(),
            event_device_ids: Default::default(),
        }
    }

    pub fn dispatch(
        &self,
        window: &GuiWindow,
        events: &[virtio_input_event],
        device_kind: EventDeviceKind,
    ) {
        if let Some(event_device_id) = self.find_event_device_id(device_kind, window.scanout_id()) {
            if let Some(event_device) = self.event_devices.borrow_mut().get_mut(&event_device_id) {
                if let Err(e) = event_device.send_report(events.iter().cloned()) {
                    error!("Failed to send events to event device: {}", e);
                }
            }
        }
    }

    pub fn read_from_device(
        &self,
        event_device_id: ObjectId,
    ) -> Option<(EventDeviceKind, virtio_input_event)> {
        if let Some(device) = self.event_devices.borrow_mut().get(&event_device_id) {
            match device.recv_event_encoded() {
                Ok(event) => return Some((device.kind(), event)),
                Err(e) if e.kind() == ErrorKind::WouldBlock => return None,
                Err(e) => error!(
                    "failed to read from event device {:?} (index: {}): {:?}",
                    device.kind(),
                    event_device_id,
                    e
                ),
            }
        } else {
            error!(
                "notified to read from event device {:?} but do not have a device with that ID",
                event_device_id
            );
        }
        None
    }

    fn import_event_device(&mut self, event_device_id: ObjectId, event_device: EventDevice) {
        info!("Importing {:?} (ID: {:?})", event_device, event_device_id);
        let device_kind = event_device.kind();
        let same_kind_device_ids = match device_kind {
            EventDeviceKind::Touchscreen => {
                // Temporarily removing from `self.event_device_ids`. Will be reinserted after
                // adding `event_device_id`.
                let mut per_scanout_device_ids = self
                    .event_device_ids
                    .borrow_mut()
                    .remove(&device_kind)
                    .and_then(|imported_device_ids| match imported_device_ids {
                        EventDeviceIds::PerScanoutDevices(ids) => Some(ids),
                        _ => unreachable!(),
                    })
                    .unwrap_or_default();
                per_scanout_device_ids.push(event_device_id);
                EventDeviceIds::PerScanoutDevices(per_scanout_device_ids)
            }
            _ => EventDeviceIds::GlobalDevice(event_device_id),
        };
        self.event_device_ids
            .borrow_mut()
            .insert(device_kind, same_kind_device_ids);
        self.event_devices
            .borrow_mut()
            .insert(event_device_id, event_device);
    }

    fn find_event_device_id(
        &self,
        device_kind: EventDeviceKind,
        scanout_id: u32,
    ) -> Option<ObjectId> {
        self.event_device_ids
            .borrow()
            .get(&device_kind)
            .and_then(|same_kind_device_ids| match same_kind_device_ids {
                EventDeviceIds::GlobalDevice(event_device_id) => Some(*event_device_id),
                EventDeviceIds::PerScanoutDevices(event_device_ids) => {
                    event_device_ids.get(scanout_id as usize).cloned()
                }
            })
    }
}

impl Default for DisplayEventDispatcher {
    fn default() -> Self {
        Self::new()
    }
}

/// This struct is used for dispatching window messages. Note that messages targeting the WndProc
/// thread itself shouldn't be posted using `PostThreadMessageW()`, but posted as window messages to
/// `message_router_window`, so that they won't get lost when the modal loop is running.
///
/// This struct should be created before the WndProc thread enters the message loop. Once all
/// windows tracked by it are destroyed, it will signal exiting the message loop, and then it can be
/// dropped.
pub(crate) struct WindowMessageDispatcher {
    message_router_window: Option<MessageOnlyWindow>,
    vacant_gui_windows: HashMap<HWND, WindowResources>,
    in_use_gui_windows: HashMap<HWND, WindowMessageProcessor>,
    // We have a one-to-one mapping between virtio-gpu scanouts and GUI window surfaces. The index
    // of the GUI window in this Vec will be the same as the associated scanout's id.
    // These handles are only used for hashmap queries. Do not directly call Windows APIs on them.
    gui_window_handles: Vec<HWND>,
    keyboard_input_manager: KeyboardInputManager,
    display_event_dispatcher: DisplayEventDispatcher,
    gpu_main_display_tube: Option<Rc<Tube>>,
    close_requested_event: Event,
    control_pipe: Option<ControlPipeServer>,
    keymap_engine: KeymapEngine,
    gamepad_poller: Option<GamepadPoller>,
    keymap_ticker: Option<KeymapTicker>,
    virtual_touch_slots: u32,
    // The dispatcher is pinned so that its address in the memory won't change, and it is always
    // safe to use the pointer to it stored in the window.
    _pinned_marker: PhantomPinned,
}

impl WindowMessageDispatcher {
    /// This function should only be called once from the WndProc thread. It will take the ownership
    /// of the `GuiWindow` objects, and drop them before the underlying windows are completely gone.
    /// TODO(b/238680252): This should be good enough for supporting multi-windowing, but we should
    /// revisit it if we also want to manage some child windows of the crosvm window.
    pub fn new(
        message_router_window: MessageOnlyWindow,
        gui_windows: Vec<GuiWindow>,
        gpu_main_display_tube: Option<Rc<Tube>>,
        close_requested_event: Event,
    ) -> Result<Pin<Box<Self>>> {
        static CONTEXT_MESSAGE: &str = "When creating WindowMessageDispatcher";
        let display_event_dispatcher = DisplayEventDispatcher::new();
        let gui_window_handles = gui_windows
            .iter()
            .map(|window| {
                // SAFETY:
                // Safe because we will only use these handles to query hashmaps.
                unsafe { window.handle() }
            })
            .collect();
        let mut dispatcher = Box::pin(Self {
            message_router_window: Some(message_router_window),
            vacant_gui_windows: Default::default(), // To be updated.
            in_use_gui_windows: Default::default(),
            gui_window_handles,
            keyboard_input_manager: KeyboardInputManager::new(display_event_dispatcher.clone()),
            display_event_dispatcher,
            gpu_main_display_tube,
            close_requested_event,
            control_pipe: None,
            keymap_engine: KeymapEngine::new(),
            gamepad_poller: None,
            keymap_ticker: None,
            virtual_touch_slots: 0,
            _pinned_marker: PhantomPinned,
        });
        dispatcher
            .as_mut()
            .attach_thread_message_router()
            .context(CONTEXT_MESSAGE)?;
        dispatcher
            .as_mut()
            .create_window_resources(gui_windows)
            .context(CONTEXT_MESSAGE)?;
        // SAFETY: we only update internal fields without moving the pinned dispatcher.
        unsafe {
            let this = dispatcher.as_mut().get_unchecked_mut();
            if let Ok(path) = std::env::var("LAE_KEYMAP_PATH") {
                if !path.trim().is_empty() {
                    match this.keymap_engine.load_from_file(Path::new(path.trim())) {
                        Ok(_) => info!(
                            "Loaded keymap profile {:?} ({} bindings)",
                            this.keymap_engine.profile().name,
                            this.keymap_engine.profile().bindings.len()
                        ),
                        Err(e) => base::warn!("Failed to load LAE_KEYMAP_PATH={:?}: {:#}", path, e),
                    }
                }
            }
            if let Some(router_hwnd) = this.message_router_window.as_ref().map(|r| r.handle()) {
                this.control_pipe = ControlPipeServer::start(router_hwnd);
                this.gamepad_poller = GamepadPoller::start(router_hwnd);
                this.keymap_ticker = KeymapTicker::start(router_hwnd);
            }
        }
        Ok(dispatcher)
    }

    /// # Safety
    /// The caller must not use the handle after the message loop terminates.
    pub unsafe fn message_router_handle(&self) -> Option<HWND> {
        self.message_router_window
            .as_ref()
            .map(|router| router.handle())
    }

    #[cfg(feature = "kiwi")]
    pub fn process_service_message(self: Pin<&mut Self>, message: &ServiceSendToGpu) {
        if matches!(message, ServiceSendToGpu::Shutdown) {
            info!("Processing ShutdownRequest from service");
            // Safe because we won't move the dispatcher out of the returned mutable reference.
            unsafe { self.get_unchecked_mut().request_shutdown_gpu_display() };
            return;
        }

        // TODO(b/306024335): `ServiceSendToGpu` should specify the targeted display id.
        // Safe because we won't move the dispatcher out of the returned mutable reference.
        let primary_window_handle = self.primary_window_handle();
        match unsafe {
            self.get_unchecked_mut()
                .in_use_gui_windows
                .get_mut(&primary_window_handle)
        } {
            Some(processor) => processor.handle_service_message(message),
            None => error!("Cannot handle service message because primary window is not in-use!"),
        }
    }

    /// Returns `Some` if the message is processed by the targeted window.
    pub fn dispatch_window_message(
        &mut self,
        hwnd: HWND,
        packet: &MessagePacket,
    ) -> Option<LRESULT> {
        // First, check if the message is targeting the wndproc thread itself.
        if let Some(router) = &self.message_router_window {
            if router.is_same_window(hwnd) {
                return if packet.msg == WM_INPUT {
                    // The message router window is the sink for all WM_INPUT messages targeting
                    // this application. We would reroute WM_INPUT to the current foreground window.
                    // SAFETY: trivially safe
                    let foreground_hwnd = unsafe { GetForegroundWindow() };
                    let target_hwnd = if self.in_use_gui_windows.contains_key(&foreground_hwnd) {
                        Some(foreground_hwnd)
                    } else {
                        // When embedded as WS_CHILD, the top-level host window is foreground.
                        self.in_use_gui_windows.keys().copied().find(|&gui_hwnd| {
                            // SAFETY: both HWNDs are queried read-only via IsChild.
                            unsafe { IsChild(foreground_hwnd, gui_hwnd) != 0 }
                        })
                    };
                    if let Some(gui_hwnd) = target_hwnd {
                        if let Some(processor) = self.in_use_gui_windows.get_mut(&gui_hwnd) {
                            processor.process_general_message(
                                GeneralMessage::RawInputEvent(packet.l_param as HRAWINPUT),
                                &self.keyboard_input_manager,
                            );
                        }
                    }
                    // Always do default processing "so the system can perform cleanup".
                    // https://learn.microsoft.com/en-us/windows/win32/inputdev/wm-input#parameters
                    router.default_process_message(packet);
                    Some(0)
                } else {
                    Some(self.process_simulated_thread_message(hwnd, packet))
                };
            }
        }

        // Second, check if this message indicates any lifetime events of GUI windows.
        if let Some(ret) = self.handle_gui_window_lifetime_message(hwnd, packet) {
            return Some(ret);
        }

        // Release any keymap-held virtual touches/keys when the window loses activation.
        if packet.msg == WM_ACTIVATE && packet.w_param == 0 {
            let actions = self.keymap_engine.release_all();
            self.apply_keymap_actions(actions);
            self.sync_keymap_ticker();
        }

        // Intercept regular key presses/releases (NOT WM_SYSKEYDOWN/UP) for the keymap engine.
        if (packet.msg == WM_KEYDOWN || packet.msg == WM_KEYUP)
            && self.in_use_gui_windows.contains_key(&hwnd)
        {
            let (gw, gh) = self
                .in_use_gui_windows
                .get(&hwnd)
                .map(|p| p.virtual_display_size())
                .unwrap_or((0, 0));
            let vk = packet.w_param as u32;
            let is_down = packet.msg == WM_KEYDOWN;
            let is_repeat = is_down && (((packet.l_param >> 30) & 1) == 1);
            let (consumed, actions) =
                self.keymap_engine
                    .handle_key(vk, is_down, is_repeat, gw, gh, Instant::now());
            if !actions.is_empty() {
                self.apply_keymap_actions(actions);
            }
            self.sync_keymap_ticker();
            if consumed {
                return Some(0);
            }
        }

        // Third, check if the message is targeting an in-use GUI window.
        self.in_use_gui_windows
            .get_mut(&hwnd)
            .map(|processor| processor.process_window_message(packet, &self.keyboard_input_manager))
    }

    // TODO(b/306407787): We won't need this once we have full support for multi-window.
    fn primary_window_handle(&self) -> HWND {
        self.gui_window_handles[0]
    }

    fn attach_thread_message_router(self: Pin<&mut Self>) -> Result<()> {
        let dispatcher_ptr = &*self as *const Self;
        // SAFETY:
        // Safe because we won't move the dispatcher out of it.
        match unsafe { &self.get_unchecked_mut().message_router_window } {
            // SAFETY:
            // Safe because we guarantee the dispatcher outlives the thread message router.
            Some(router) => unsafe { Self::store_pointer_in_window(dispatcher_ptr, router) },
            None => bail!("Thread message router not found, cannot associate with dispatcher!"),
        }
    }

    fn create_window_resources(self: Pin<&mut Self>, windows: Vec<GuiWindow>) -> Result<()> {
        // SAFETY:
        // because we won't move the dispatcher out of it.
        let pinned_dispatcher = unsafe { self.get_unchecked_mut() };
        for window in windows.into_iter() {
            if !window.is_valid() {
                // SAFETY:
                // Safe because we are just logging the handle value.
                bail!("Window {:p} is invalid!", unsafe { window.handle() });
            }

            // SAFETY:
            // because we guarantee the dispatcher outlives our GUI windows.
            unsafe { Self::store_pointer_in_window(&*pinned_dispatcher, &window)? };

            pinned_dispatcher.vacant_gui_windows.insert(
                // SAFETY:
                // Safe because this handle is only used as the hashmap kay.
                unsafe { window.handle() },
                // SAFETY:
                // Safe the dispatcher will take care of the lifetime of the window.
                unsafe { WindowResources::new(window) },
            );
        }
        Ok(())
    }

    /// Processes messages targeting the WndProc thread itself. Note that these messages are not
    /// posted using `PostThreadMessageW()`, but posted to `message_router_window` as window
    /// messages (hence "simulated"), so they won't get lost if the modal loop is running.
    fn process_simulated_thread_message(
        &mut self,
        message_router_hwnd: HWND,
        packet: &MessagePacket,
    ) -> LRESULT {
        let MessagePacket {
            msg,
            w_param,
            l_param,
        } = *packet;
        match msg {
            WM_USER_HANDLE_DISPLAY_MESSAGE_INTERNAL => {
                let _trace_event =
                    trace_event!(gpu_display, "WM_USER_HANDLE_DISPLAY_MESSAGE_INTERNAL");
                // SAFETY:
                // Safe because the sender gives up the ownership and expects the receiver to
                // destruct the message.
                let message = unsafe { Box::from_raw(l_param as *mut DisplaySendToWndProc) };
                self.handle_display_message(*message);
            }
            WM_USER_HANDLE_CONTROL_COMMAND_INTERNAL => {
                // SAFETY: ownership transferred from ControlPipeServer::dispatch_line.
                let req = unsafe { Box::from_raw(l_param as *mut ControlRequest) };
                self.handle_control_request(*req);
            }
            WM_USER_HANDLE_GAMEPAD_STATE_INTERNAL => {
                // SAFETY: ownership transferred from GamepadPoller thread.
                let snap = unsafe { Box::from_raw(l_param as *mut GamepadSnapshot) };
                let (gw, gh) = self.primary_guest_size();
                let actions = self
                    .keymap_engine
                    .handle_gamepad_state(&snap, gw, gh, Instant::now());
                if !actions.is_empty() {
                    self.apply_keymap_actions(actions);
                }
                self.sync_keymap_ticker();
            }
            WM_USER_HANDLE_KEYMAP_TICK_INTERNAL => {
                let (gw, gh) = self.primary_guest_size();
                let actions = self.keymap_engine.tick(gw, gh, Instant::now());
                if !actions.is_empty() {
                    self.apply_keymap_actions(actions);
                }
                self.sync_keymap_ticker();
            }
            WM_USER_SHUTDOWN_WNDPROC_THREAD_INTERNAL => {
                let _trace_event =
                    trace_event!(gpu_display, "WM_USER_SHUTDOWN_WNDPROC_THREAD_INTERNAL");
                self.shutdown();
            }
            _ => {
                let _trace_event =
                    trace_event!(gpu_display, "WM_OTHER_MESSAGE_ROUTER_WINDOW_MESSAGE");
                // SAFETY:
                // Safe because we are processing a message targeting the message router window.
                return unsafe { DefWindowProcW(message_router_hwnd, msg, w_param, l_param) };
            }
        }
        0
    }

    fn handle_display_message(&mut self, message: DisplaySendToWndProc) {
        match message {
            DisplaySendToWndProc::CreateSurface {
                scanout_id,
                function,
                callback,
            } => {
                callback(self.create_surface(scanout_id, function));
            }
            DisplaySendToWndProc::ReleaseSurface { surface_id } => self.release_surface(surface_id),
            DisplaySendToWndProc::ImportEventDevice {
                event_device_id,
                event_device,
            } => {
                self.display_event_dispatcher
                    .import_event_device(event_device_id, event_device);
            }
            DisplaySendToWndProc::HandleEventDevice(event_device_id) => {
                self.handle_event_device(event_device_id)
            }
            DisplaySendToWndProc::SetMouseMode {
                surface_id,
                mouse_mode,
            } => self.set_mouse_mode(surface_id, mouse_mode),
        }
    }

    fn handle_event_device(&mut self, event_device_id: ObjectId) {
        // TODO(b/306407787): Events should be routed to the correct window.
        match self
            .in_use_gui_windows
            .get_mut(&self.primary_window_handle())
        {
            Some(processor) => {
                if let Some((event_device_kind, event)) = self
                    .display_event_dispatcher
                    .read_from_device(event_device_id)
                {
                    processor.process_general_message(
                        GeneralMessage::GuestEvent {
                            event_device_kind,
                            event,
                        },
                        &self.keyboard_input_manager,
                    );
                }
            }
            None => {
                error!("Cannot handle event device because primary window is not in-use!")
            }
        }
    }

    fn set_mouse_mode(&mut self, surface_id: u32, mouse_mode: MouseMode) {
        match self
            .in_use_gui_windows
            .iter_mut()
            .find(|(_, processor)| processor.surface_id() == surface_id)
        {
            Some(iter) => iter.1.process_general_message(
                GeneralMessage::SetMouseMode(mouse_mode),
                &self.keyboard_input_manager,
            ),
            None => error!(
                "Can't set mouse mode for surface {} because it is not in-use!",
                surface_id
            ),
        }
    }

    /// Returns true if the surface is created successfully.
    fn create_surface(
        &mut self,
        scanout_id: u32,
        create_surface_func: CreateSurfaceFunction,
    ) -> bool {
        // virtio-gpu prefers to use the lowest available scanout id when creating a new surface, so
        // here we implictly prefer the primary window (associated with scanout 0).
        let hwnd = match self.gui_window_handles.get(scanout_id as usize) {
            Some(hwnd) => *hwnd,
            None => {
                error!("Invalid scanout id {}!", scanout_id);
                return false;
            }
        };
        let window_resources = match self.vacant_gui_windows.remove(&hwnd) {
            Some(resources) => resources,
            None => {
                error!(
                    "GUI window associated with scanout {} is not vacant!",
                    scanout_id
                );
                return false;
            }
        };
        let surface_resources = SurfaceResources {
            display_event_dispatcher: self.display_event_dispatcher.clone(),
            gpu_main_display_tube: self.gpu_main_display_tube.clone(),
        };
        // SAFETY:
        // Safe because the dispatcher will take care of the lifetime of the window.
        match unsafe {
            WindowMessageProcessor::new(create_surface_func, surface_resources, window_resources)
        } {
            Ok(processor) => {
                self.in_use_gui_windows.insert(hwnd, processor);
                self.in_use_gui_windows
                    .get_mut(&hwnd)
                    .expect("It is just inserted")
                    .process_general_message(
                        GeneralMessage::MessageDispatcherAttached,
                        &self.keyboard_input_manager,
                    );
                true
            }
            Err(e) => {
                error!("Failed to create surface: {:?}", e);
                false
            }
        }
    }

    fn release_surface(&mut self, surface_id: u32) {
        match self
            .in_use_gui_windows
            .iter()
            .find(|(_, processor)| processor.surface_id() == surface_id)
        {
            Some(iter) => {
                self.try_release_surface_and_dissociate_gui_window(*iter.0);
            }
            None => error!(
                "Can't release surface {} because there is no window associated with it!",
                surface_id
            ),
        }
    }

    /// Returns true if `hwnd` points to an in-use GUI window.
    fn try_release_surface_and_dissociate_gui_window(&mut self, hwnd: HWND) -> bool {
        if let Some(processor) = self.in_use_gui_windows.remove(&hwnd) {
            // SAFETY:
            // Safe because the dispatcher will take care of the lifetime of the window.
            self.vacant_gui_windows.insert(hwnd, unsafe {
                processor.release_surface_and_take_window_resources()
            });
            return true;
        }
        false
    }

    /// # Safety
    /// The caller is responsible for keeping the pointer valid until it is removed from the window.
    unsafe fn store_pointer_in_window(
        pointer: *const Self,
        window: &dyn BasicWindow,
    ) -> Result<()> {
        window
            .set_property(DISPATCHER_PROPERTY_NAME, pointer as *mut c_void)
            .context("When storing message dispatcher pointer")
    }

    /// Returns Some if this is a GUI window lifetime related message and if we have handled it.
    fn handle_gui_window_lifetime_message(
        &mut self,
        hwnd: HWND,
        packet: &MessagePacket,
    ) -> Option<LRESULT> {
        // Windows calls WndProc as a subroutine when we call `DestroyWindow()`. So, when handling
        // WM_DESTROY/WM_NCDESTROY for one window, we would avoid calling `DestroyWindow()` on
        // another window to avoid recursively mutably borrowing self. Instead, we do
        // `DestroyWindow()` and clean up all associated resources on WM_CLOSE. The long-term fix is
        // tracked by b/314379499.
        match packet.msg {
            WM_CLOSE => {
                // Graceful guest shutdown (Android / custom VMs):
                // If CROSVM_WINDOW_CLOSE_CMD is set (e.g. "adb -s 127.0.0.1:6520 shell setprop
                // sys.powerctl shutdown"), run it instead of tearing the VM down immediately, and
                // keep this window (and its Surface) alive so the guest can flush disks and power
                // off cleanly. Only after CROSVM_WINDOW_CLOSE_TIMEOUT_SECS (default 60) do we fall
                // back to the old behavior and force the VM to exit.
                //
                // NOTE: we intentionally do NOT release the surface or DestroyWindow() here: the
                // guest's ShutdownThread keeps drawing and waiting on present fences, and losing
                // the host surface mid-shutdown can hang it on virtgpu waits.
                static GRACEFUL_SHUTDOWN_REQUESTED: std::sync::atomic::AtomicBool =
                    std::sync::atomic::AtomicBool::new(false);
                if let Ok(close_cmd) = std::env::var("CROSVM_WINDOW_CLOSE_CMD") {
                    if !close_cmd.is_empty()
                        && !GRACEFUL_SHUTDOWN_REQUESTED
                            .swap(true, std::sync::atomic::Ordering::SeqCst)
                    {
                        info!(
                            "WM_CLOSE: requesting graceful guest shutdown via {:?}",
                            close_cmd
                        );
                        let cmd_line = close_cmd.clone();
                        std::thread::spawn(move || {
                            use std::os::windows::process::CommandExt;
                            const CREATE_NO_WINDOW: u32 = 0x08000000;
                            match std::process::Command::new("cmd")
                                .raw_arg(format!("/C \"{}\"", cmd_line))
                                .creation_flags(CREATE_NO_WINDOW)
                                .output()
                            {
                                Ok(out) => {
                                    if !out.status.success() {
                                        error!(
                                            "WM_CLOSE: shutdown command exited {:?}: stdout={:?} stderr={:?}",
                                            out.status.code(),
                                            String::from_utf8_lossy(&out.stdout).trim(),
                                            String::from_utf8_lossy(&out.stderr).trim()
                                        );
                                    } else {
                                        info!("WM_CLOSE: shutdown command completed successfully");
                                    }
                                }
                                Err(e) => {
                                    error!("WM_CLOSE: failed to run shutdown command: {}", e);
                                }
                            }
                        });
                        if let Ok(evt) = self.close_requested_event.try_clone() {
                            let secs: u64 = std::env::var("CROSVM_WINDOW_CLOSE_TIMEOUT_SECS")
                                .ok()
                                .and_then(|v| v.parse().ok())
                                .unwrap_or(60);
                            std::thread::spawn(move || {
                                std::thread::sleep(std::time::Duration::from_secs(secs));
                                info!(
                                    "WM_CLOSE: guest did not shut down within {}s, forcing exit",
                                    secs
                                );
                                let _ = evt.signal();
                            });
                        }
                        return Some(0);
                    }
                }
                // If the window is in-use, return it to the vacant window pool.
                // TODO(b/314309389): This only frees the `Surface` in WndProc thread, while the
                // corresponding guest display isn't unplugged. We might need to figure out a way to
                // inform `gpu_control_tube` to remove that display.
                if self.try_release_surface_and_dissociate_gui_window(hwnd) {
                    // If the service isn't connnected (e.g. when debugging the emulator alone), we
                    // would request shutdown if no window is in-use anymore.
                    if self.gpu_main_display_tube.is_none() && self.in_use_gui_windows.is_empty() {
                        self.request_shutdown_gpu_display();
                    }
                    return Some(0);
                }
            }
            // Don't use any reference to `self` when handling WM_DESTROY/WM_NCDESTROY, since it is
            // likely already mutably borrowed when handling WM_CLOSE on the same stack.
            WM_NCDESTROY => {
                info!("Window {:p} destroyed", hwnd);
                // We don't care if removing the dispatcher pointer succeeds, since this window will
                // be completely gone right after this function returns.
                let property = win32_wide_string(DISPATCHER_PROPERTY_NAME);
                // SAFETY:
                // Safe because `hwnd` is valid, and `property` lives longer than the function call.
                unsafe { RemovePropW(hwnd, property.as_ptr()) };
                // Safety net: if an embedded child window was torn down externally (e.g. parent
                // host closed/crashed while surface was still active), ask crosvm to shut down.
                if self.gui_window_handles.contains(&hwnd)
                    && self.in_use_gui_windows.contains_key(&hwnd)
                {
                    info!(
                        "WM_NCDESTROY: active GUI window {:p} destroyed externally; signaling shutdown",
                        hwnd
                    );
                    self.request_shutdown_gpu_display();
                }
                return Some(0);
            }
            _ => (),
        }
        None
    }

    /// Signals GpuDisplay to close. This is not going to release any resources right away, but the
    /// closure of GpuDisplay will trigger shutting down the entire VM, and all resources will be
    /// released by then.
    fn request_shutdown_gpu_display(&self) {
        if let Err(e) = self.close_requested_event.signal() {
            error!("Failed to signal close requested event: {}", e);
        }
    }

    fn primary_guest_size(&self) -> (u32, u32) {
        self.gui_window_handles
            .first()
            .and_then(|h| self.in_use_gui_windows.get(h))
            .map(|p| p.virtual_display_size())
            .unwrap_or((0, 0))
    }

    fn sync_keymap_ticker(&self) {
        if let Some(ticker) = &self.keymap_ticker {
            ticker.set_active(self.keymap_engine.needs_tick());
        }
    }

    fn apply_keymap_actions(&mut self, actions: Vec<KeymapAction>) {
        if actions.is_empty() {
            return;
        }
        let primary_hwnd = match self.gui_window_handles.first().copied() {
            Some(h) => h,
            None => return,
        };
        let proc = match self.in_use_gui_windows.get(&primary_hwnd) {
            Some(p) => p,
            None => return,
        };
        let window = proc.window();
        for action in actions {
            match action {
                KeymapAction::TouchDown { slot, x, y } => {
                    self.virtual_touch_slots |= 1u32 << slot;
                    self.display_event_dispatcher.dispatch(
                        window,
                        &[
                            virtio_input_event::multitouch_slot(slot),
                            virtio_input_event::multitouch_tracking_id(slot),
                            virtio_input_event::multitouch_absolute_x(x),
                            virtio_input_event::multitouch_absolute_y(y),
                            virtio_input_event::touch(true),
                        ],
                        EventDeviceKind::Touchscreen,
                    );
                }
                KeymapAction::TouchUp { slot } => {
                    self.virtual_touch_slots &= !(1u32 << slot);
                    if self.virtual_touch_slots == 0 {
                        self.display_event_dispatcher.dispatch(
                            window,
                            &[
                                virtio_input_event::multitouch_slot(slot),
                                virtio_input_event::multitouch_tracking_id(-1),
                                virtio_input_event::touch(false),
                            ],
                            EventDeviceKind::Touchscreen,
                        );
                    } else {
                        self.display_event_dispatcher.dispatch(
                            window,
                            &[
                                virtio_input_event::multitouch_slot(slot),
                                virtio_input_event::multitouch_tracking_id(-1),
                            ],
                            EventDeviceKind::Touchscreen,
                        );
                    }
                }
                KeymapAction::GuestKey { code, down } => {
                    self.display_event_dispatcher.dispatch(
                        window,
                        &[virtio_input_event::key(code, down, false)],
                        EventDeviceKind::Keyboard,
                    );
                }
            }
        }
    }

    fn handle_control_request(&mut self, req: ControlRequest) {
        let primary_hwnd = match self.gui_window_handles.first().copied() {
            Some(h) => h,
            None => {
                let _ = req
                    .reply_tx
                    .send(r#"{"ok":false,"error":"no_window"}"#.to_string());
                return;
            }
        };

        let instance_id = self
            .control_pipe
            .as_ref()
            .map(|p| p.instance_id())
            .unwrap_or(0);

        let reply = match req.cmd {
            ControlCommand::Ping | ControlCommand::Status => {
                let (surface_ready, guest_w, guest_h, window_opt) =
                    if let Some(proc) = self.in_use_gui_windows.get(&primary_hwnd) {
                        let (gw, gh) = proc.virtual_display_size();
                        (true, gw, gh, Some(proc.window()))
                    } else if let Some(res) = self.vacant_gui_windows.get(&primary_hwnd) {
                        (false, 0, 0, Some(res.window()))
                    } else {
                        (false, 0, 0, None)
                    };
                let (client_w, client_h, minimized, parent_hwnd) = match window_opt {
                    Some(w) => {
                        let cr = w
                            .get_client_rect()
                            .map(|r| (r.size.width, r.size.height))
                            .unwrap_or((0, 0));
                        (cr.0, cr.1, w.is_minimized(), w.parent_hwnd() as usize)
                    }
                    None => (0, 0, false, 0),
                };
                // SAFETY: `IsWindowVisible` safely inspects the HWND.
                let visible = unsafe { IsWindowVisible(primary_hwnd) != 0 };
                serde_json::json!({
                    "ok": true,
                    "instance_id": instance_id,
                    "pid": std::process::id(),
                    "hwnd": primary_hwnd as usize,
                    "parent_hwnd": parent_hwnd,
                    "guest_w": guest_w,
                    "guest_h": guest_h,
                    "client_w": client_w,
                    "client_h": client_h,
                    "visible": visible,
                    "minimized": minimized,
                    "surface_ready": surface_ready,
                    "keymap_enabled": self.keymap_engine.is_enabled(),
                })
                .to_string()
            }
            ControlCommand::TouchDown { slot, x, y } => {
                if let Some(proc) = self.in_use_gui_windows.get(&primary_hwnd) {
                    let (gw, gh) = proc.virtual_display_size();
                    if gw == 0 || gh == 0 {
                        r#"{"ok":false,"error":"display_not_ready"}"#.to_string()
                    } else {
                        let s = clamp_external_touch_slot(slot);
                        let cx = x.clamp(0, (gw as i32 - 1).max(0));
                        let cy = y.clamp(0, (gh as i32 - 1).max(0));
                        self.apply_keymap_actions(vec![KeymapAction::TouchDown {
                            slot: s,
                            x: cx,
                            y: cy,
                        }]);
                        r#"{"ok":true}"#.to_string()
                    }
                } else {
                    r#"{"ok":false,"error":"surface_not_ready"}"#.to_string()
                }
            }
            ControlCommand::TouchUp { slot } => {
                if self.in_use_gui_windows.contains_key(&primary_hwnd) {
                    let s = clamp_external_touch_slot(slot);
                    self.apply_keymap_actions(vec![KeymapAction::TouchUp { slot: s }]);
                    r#"{"ok":true}"#.to_string()
                } else {
                    r#"{"ok":false,"error":"surface_not_ready"}"#.to_string()
                }
            }
            ControlCommand::Key { code, down } => {
                if self.in_use_gui_windows.contains_key(&primary_hwnd) {
                    self.apply_keymap_actions(vec![KeymapAction::GuestKey { code, down }]);
                    r#"{"ok":true}"#.to_string()
                } else {
                    r#"{"ok":false,"error":"surface_not_ready"}"#.to_string()
                }
            }
            ControlCommand::GetKeymap => serde_json::json!({
                "ok": true,
                "enabled": self.keymap_engine.is_enabled(),
                "profile": self.keymap_engine.profile(),
            })
            .to_string(),
            ControlCommand::SetKeymap { profile } => {
                let actions = self.keymap_engine.load_profile(profile);
                self.apply_keymap_actions(actions);
                self.sync_keymap_ticker();
                serde_json::json!({
                    "ok": true,
                    "enabled": self.keymap_engine.is_enabled(),
                    "bindings": self.keymap_engine.profile().bindings.len(),
                })
                .to_string()
            }
            ControlCommand::LoadKeymap { path } => {
                match self.keymap_engine.load_from_file(Path::new(&path)) {
                    Ok(actions) => {
                        self.apply_keymap_actions(actions);
                        self.sync_keymap_ticker();
                        serde_json::json!({
                            "ok": true,
                            "name": self.keymap_engine.profile().name,
                            "enabled": self.keymap_engine.is_enabled(),
                            "bindings": self.keymap_engine.profile().bindings.len(),
                        })
                        .to_string()
                    }
                    Err(e) => serde_json::json!({
                        "ok": false,
                        "error": format!("{:#}", e),
                    })
                    .to_string(),
                }
            }
            ControlCommand::SetKeymapEnabled { enabled } => {
                let actions = self.keymap_engine.set_enabled(enabled);
                self.apply_keymap_actions(actions);
                self.sync_keymap_ticker();
                serde_json::json!({
                    "ok": true,
                    "enabled": self.keymap_engine.is_enabled(),
                })
                .to_string()
            }
            ControlCommand::SetRect { x, y, w, h, show } => {
                let mut flags = SWP_NOZORDER | SWP_NOACTIVATE;
                if show == Some(true) {
                    flags |= SWP_SHOWWINDOW;
                } else if show == Some(false) {
                    flags |= SWP_HIDEWINDOW;
                }
                // SAFETY: `primary_hwnd` is managed by this dispatcher on the WndProc thread.
                let ok = unsafe {
                    SetWindowPos(primary_hwnd, null_mut(), x, y, w.max(1), h.max(1), flags) != 0
                };
                if ok {
                    r#"{"ok":true}"#.to_string()
                } else {
                    r#"{"ok":false,"error":"set_window_pos_failed"}"#.to_string()
                }
            }
            ControlCommand::SetVisible { visible } => {
                // SAFETY: `primary_hwnd` is managed by this dispatcher on the WndProc thread.
                unsafe {
                    ShowWindow(primary_hwnd, if visible { SW_SHOWNA } else { SW_HIDE });
                }
                r#"{"ok":true}"#.to_string()
            }
            ControlCommand::Shutdown => {
                // SAFETY: `primary_hwnd` is managed by this dispatcher.
                unsafe {
                    winapi::um::winuser::PostMessageW(primary_hwnd, WM_CLOSE, 0, 0);
                }
                r#"{"ok":true}"#.to_string()
            }
        };

        let _ = req.reply_tx.send(reply);
    }

    /// Destroys all GUI windows and the message router window, and requests exiting message loop.
    fn shutdown(&mut self) {
        info!("Shutting down all windows and message loop");

        // Stop background IPC/input threads before tearing down any windows.
        if let Some(mut pipe) = self.control_pipe.take() {
            pipe.stop();
        }
        if let Some(mut poller) = self.gamepad_poller.take() {
            poller.stop();
        }
        if let Some(mut ticker) = self.keymap_ticker.take() {
            ticker.stop();
        }

        // Destroy all GUI windows.
        // Note that Windows calls WndProc as a subroutine when we call `DestroyWindow()`, we have
        // to store window handles in a Vec and query the hashmaps every time rather than simply
        // iterating through the hashmaps.
        let in_use_handles: Vec<HWND> = self.in_use_gui_windows.keys().cloned().collect();
        for hwnd in in_use_handles.iter() {
            if let Some(processor) = self.in_use_gui_windows.remove(hwnd) {
                // SAFETY:
                // Safe because we are dropping the `WindowResources` before the window is gone.
                let resources = unsafe { processor.release_surface_and_take_window_resources() };
                if let Err(e) = resources.window().destroy() {
                    error!("Failed to destroy in-use GUI window: {:?}", e);
                }
            }
        }

        let vacant_handles: Vec<HWND> = self.vacant_gui_windows.keys().cloned().collect();
        for hwnd in vacant_handles.iter() {
            if let Some(resources) = self.vacant_gui_windows.remove(hwnd) {
                if let Err(e) = resources.window().destroy() {
                    error!("Failed to destroy vacant GUI window: {:?}", e);
                }
            }
        }

        // Destroy the message router window.
        if let Some(window) = self.message_router_window.take() {
            if let Err(e) = window.destroy() {
                error!("Failed to destroy thread message router: {:?}", e);
            }
        }

        // Exit the message loop.
        //
        // SAFETY:
        // Safe because this function takes in no memory managed by us, and it always succeeds.
        unsafe {
            PostQuitMessage(0);
        }
    }
}
