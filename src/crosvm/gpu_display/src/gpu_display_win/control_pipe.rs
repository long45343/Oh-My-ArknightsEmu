// Copyright 2026 LongAndroidEmu Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use std::mem;
use std::ptr::null_mut;
use std::sync::atomic::AtomicBool;
use std::sync::atomic::Ordering;
use std::sync::mpsc::sync_channel;
use std::sync::mpsc::SyncSender;
use std::sync::Arc;
use std::thread;
use std::thread::JoinHandle;
use std::time::Duration;

use base::info;
use base::warn;
use serde::Deserialize;
use win_util::win32_wide_string;
use winapi::shared::minwindef::DWORD;
use winapi::shared::minwindef::FALSE;
use winapi::shared::sddl::ConvertSidToStringSidW;
use winapi::shared::sddl::ConvertStringSecurityDescriptorToSecurityDescriptorW;
use winapi::shared::sddl::SDDL_REVISION_1;
use winapi::shared::windef::HWND;
use winapi::shared::winerror::ERROR_PIPE_CONNECTED;
use winapi::um::errhandlingapi::GetLastError;
use winapi::um::fileapi::CreateFileW;
use winapi::um::fileapi::FlushFileBuffers;
use winapi::um::fileapi::ReadFile;
use winapi::um::fileapi::WriteFile;
use winapi::um::fileapi::OPEN_EXISTING;
use winapi::um::handleapi::CloseHandle;
use winapi::um::handleapi::INVALID_HANDLE_VALUE;
use winapi::um::minwinbase::SECURITY_ATTRIBUTES;
use winapi::um::namedpipeapi::ConnectNamedPipe;
use winapi::um::namedpipeapi::CreateNamedPipeW;
use winapi::um::namedpipeapi::DisconnectNamedPipe;
use winapi::um::processthreadsapi::GetCurrentProcess;
use winapi::um::processthreadsapi::OpenProcessToken;
use winapi::um::securitybaseapi::GetTokenInformation;
use winapi::um::winbase::LocalFree;
use winapi::um::winbase::PIPE_ACCESS_DUPLEX;
use winapi::um::winbase::PIPE_READMODE_BYTE;
use winapi::um::winbase::PIPE_TYPE_BYTE;
use winapi::um::winbase::PIPE_UNLIMITED_INSTANCES;
use winapi::um::winbase::PIPE_WAIT;
use winapi::um::winnt::GENERIC_READ;
use winapi::um::winnt::GENERIC_WRITE;
use winapi::um::winnt::HANDLE;
use winapi::um::winnt::LPWSTR;
use winapi::um::winnt::PSECURITY_DESCRIPTOR;
use winapi::um::winnt::TOKEN_QUERY;
use winapi::um::winnt::TOKEN_USER;
use winapi::um::winnt::TokenUser;
use winapi::um::winuser::PostMessageW;

use super::keymap_engine::KeymapProfile;
use super::window_message_processor::WM_USER_HANDLE_CONTROL_COMMAND_INTERNAL;

pub(crate) const DEFAULT_EXTERNAL_TOUCH_SLOT: i32 = 8;
pub(crate) const MIN_EXTERNAL_TOUCH_SLOT: i32 = 8;
pub(crate) const MAX_EXTERNAL_TOUCH_SLOT: i32 = 17;
const PIPE_BUF_BYTES: DWORD = 65536;
const REPLY_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
pub(crate) enum ControlCommand {
    Ping,
    Status,
    TouchDown {
        slot: Option<i32>,
        x: i32,
        y: i32,
    },
    TouchUp {
        slot: Option<i32>,
    },
    Key {
        code: u16,
        down: bool,
    },
    SetRect {
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        show: Option<bool>,
    },
    SetVisible {
        visible: bool,
    },
    GetKeymap,
    SetKeymap {
        profile: KeymapProfile,
    },
    LoadKeymap {
        path: String,
    },
    SetKeymapEnabled {
        enabled: bool,
    },
    Shutdown,
}

pub(crate) struct ControlRequest {
    pub cmd: ControlCommand,
    pub reply_tx: SyncSender<String>,
}

pub(crate) fn clamp_external_touch_slot(slot: Option<i32>) -> i32 {
    slot.unwrap_or(DEFAULT_EXTERNAL_TOUCH_SLOT)
        .clamp(MIN_EXTERNAL_TOUCH_SLOT, MAX_EXTERNAL_TOUCH_SLOT)
}

pub(crate) fn instance_id_from_env() -> i32 {
    std::env::var("LAE_INSTANCE_ID")
        .ok()
        .and_then(|v| v.trim().parse::<i32>().ok())
        .filter(|&v| v >= 0)
        .unwrap_or(0)
}

pub(crate) struct ControlPipeServer {
    instance_id: i32,
    pipe_name_wide: Vec<u16>,
    shutdown: Arc<AtomicBool>,
    accept_thread: Option<JoinHandle<()>>,
}

impl ControlPipeServer {
    pub fn start(message_router_hwnd: HWND) -> Option<Self> {
        if std::env::var("LAE_CTRL_DISABLE").as_deref() == Ok("1") {
            return None;
        }
        let instance_id = instance_id_from_env();
        let pipe_name = format!(r"\\.\pipe\lae-ctrl-{}", instance_id);
        let pipe_name_wide = win32_wide_string(&pipe_name);
        let shutdown = Arc::new(AtomicBool::new(false));
        let router_hwnd_raw = message_router_hwnd as usize;

        let thread_pipe_name = pipe_name_wide.clone();
        let thread_shutdown = Arc::clone(&shutdown);
        let accept_thread = match thread::Builder::new()
            .name(format!("lae-ctrl-pipe-{}", instance_id))
            .spawn(move || accept_loop(thread_pipe_name, router_hwnd_raw, thread_shutdown))
        {
            Ok(h) => h,
            Err(e) => {
                warn!("ControlPipeServer: failed to spawn accept thread: {}", e);
                return None;
            }
        };

        info!("ControlPipeServer listening on {}", pipe_name);
        Some(Self {
            instance_id,
            pipe_name_wide,
            shutdown,
            accept_thread: Some(accept_thread),
        })
    }

    pub fn instance_id(&self) -> i32 {
        self.instance_id
    }

    pub fn stop(&mut self) {
        if self.shutdown.swap(true, Ordering::SeqCst) {
            return;
        }
        // Open and immediately close a dummy connection to unblock ConnectNamedPipe().
        // SAFETY: `self.pipe_name_wide` is a valid NUL-terminated UTF-16 string.
        unsafe {
            let h = CreateFileW(
                self.pipe_name_wide.as_ptr(),
                GENERIC_READ | GENERIC_WRITE,
                0,
                null_mut(),
                OPEN_EXISTING,
                0,
                null_mut(),
            );
            if h != INVALID_HANDLE_VALUE {
                CloseHandle(h);
            }
        }
        if let Some(handle) = self.accept_thread.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for ControlPipeServer {
    fn drop(&mut self) {
        self.stop();
    }
}

struct PipeSecurityDescriptor {
    sd: PSECURITY_DESCRIPTOR,
}

impl PipeSecurityDescriptor {
    /// Builds a DACL granting full access to SYSTEM, Administrators, and the current user SID,
    /// with a Medium Mandatory Integrity Label so a non-elevated client (e.g. MAA) can connect
    /// to a pipe created by an elevated crosvm process.
    fn for_current_user_medium_il() -> Option<Self> {
        let sddl = match current_user_sid_string() {
            Some(sid) => format!("D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;{})S:(ML;;NW;;;ME)", sid),
            None => "D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;OW)(A;;GA;;;IU)S:(ML;;NW;;;ME)".to_string(),
        };
        let sddl_wide = win32_wide_string(&sddl);
        let mut sd: PSECURITY_DESCRIPTOR = null_mut();
        // SAFETY: `sddl_wide` is NUL-terminated and `sd` is freed in Drop via LocalFree.
        let ok = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                sddl_wide.as_ptr(),
                SDDL_REVISION_1 as DWORD,
                &mut sd,
                null_mut(),
            )
        };
        if ok == 0 || sd.is_null() {
            // SAFETY: trivially safe.
            let err = unsafe { GetLastError() };
            warn!(
                "ControlPipeServer: failed to build pipe security descriptor ({})",
                err
            );
            return None;
        }
        Some(Self { sd })
    }

    fn as_security_attributes(&self) -> SECURITY_ATTRIBUTES {
        SECURITY_ATTRIBUTES {
            nLength: mem::size_of::<SECURITY_ATTRIBUTES>() as DWORD,
            lpSecurityDescriptor: self.sd,
            bInheritHandle: FALSE,
        }
    }
}

impl Drop for PipeSecurityDescriptor {
    fn drop(&mut self) {
        if !self.sd.is_null() {
            // SAFETY: `self.sd` was allocated by ConvertStringSecurityDescriptorToSecurityDescriptorW.
            unsafe {
                LocalFree(self.sd);
            }
            self.sd = null_mut();
        }
    }
}

fn current_user_sid_string() -> Option<String> {
    let mut token: HANDLE = null_mut();
    // SAFETY: queries current process token handle for read-only inspection.
    if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) } == 0 {
        return None;
    }

    let mut needed: DWORD = 0;
    // SAFETY: probes required buffer length.
    unsafe {
        GetTokenInformation(token, TokenUser, null_mut(), 0, &mut needed);
    }
    if needed == 0 {
        // SAFETY: closes owned token handle.
        unsafe { CloseHandle(token) };
        return None;
    }

    let mut buf = vec![0u8; needed as usize];
    // SAFETY: `buf` holds `needed` writable bytes.
    let ok = unsafe {
        GetTokenInformation(
            token,
            TokenUser,
            buf.as_mut_ptr() as *mut _,
            needed,
            &mut needed,
        )
    };
    // SAFETY: closes owned token handle.
    unsafe { CloseHandle(token) };
    if ok == 0 {
        return None;
    }

    // SAFETY: `buf` was successfully populated with a TOKEN_USER structure by GetTokenInformation.
    let token_user = unsafe { &*(buf.as_ptr() as *const TOKEN_USER) };
    let mut sid_wstr: LPWSTR = null_mut();
    // SAFETY: `token_user.User.Sid` points inside `buf` and `sid_wstr` is freed via LocalFree.
    if unsafe { ConvertSidToStringSidW(token_user.User.Sid, &mut sid_wstr) } == 0
        || sid_wstr.is_null()
    {
        return None;
    }

    let mut len = 0usize;
    // SAFETY: `ConvertSidToStringSidW` returns a NUL-terminated UTF-16 string.
    unsafe {
        while *sid_wstr.add(len) != 0 {
            len += 1;
        }
        let slice = std::slice::from_raw_parts(sid_wstr, len);
        let result = String::from_utf16_lossy(slice);
        LocalFree(sid_wstr as *mut _);
        Some(result)
    }
}

fn accept_loop(pipe_name_wide: Vec<u16>, router_hwnd_raw: usize, shutdown: Arc<AtomicBool>) {
    let pipe_sd = PipeSecurityDescriptor::for_current_user_medium_il();
    while !shutdown.load(Ordering::SeqCst) {
        let mut sa = pipe_sd.as_ref().map(|sd| sd.as_security_attributes());
        let sa_ptr = match sa.as_mut() {
            Some(s) => s as *mut SECURITY_ATTRIBUTES,
            None => null_mut(),
        };
        // SAFETY: `pipe_name_wide` is NUL-terminated and `sa_ptr` is either null or valid for the call.
        let pipe = unsafe {
            CreateNamedPipeW(
                pipe_name_wide.as_ptr(),
                PIPE_ACCESS_DUPLEX,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
                PIPE_UNLIMITED_INSTANCES,
                PIPE_BUF_BYTES,
                PIPE_BUF_BYTES,
                0,
                sa_ptr,
            )
        };
        if pipe == INVALID_HANDLE_VALUE {
            // SAFETY: trivially safe.
            let err = unsafe { GetLastError() };
            warn!("ControlPipeServer: CreateNamedPipeW failed ({})", err);
            thread::sleep(Duration::from_millis(50));
            continue;
        }

        // SAFETY: `pipe` is a valid newly created named pipe server handle.
        let connected = unsafe {
            let res = ConnectNamedPipe(pipe, null_mut());
            res != 0 || GetLastError() == ERROR_PIPE_CONNECTED
        };
        if !connected || shutdown.load(Ordering::SeqCst) {
            // SAFETY: `pipe` is owned by this loop and not shared yet.
            unsafe { CloseHandle(pipe) };
            if shutdown.load(Ordering::SeqCst) {
                break;
            }
            continue;
        }

        let pipe_raw = pipe as usize;
        let client_shutdown = Arc::clone(&shutdown);
        let _ = thread::Builder::new()
            .name("lae-ctrl-client".to_string())
            .spawn(move || handle_client(pipe_raw as HANDLE, router_hwnd_raw, client_shutdown));
    }
}

fn write_line(pipe: HANDLE, json: &str) -> bool {
    let mut data = Vec::with_capacity(json.len() + 1);
    data.extend_from_slice(json.as_bytes());
    if !data.ends_with(b"\n") {
        data.push(b'\n');
    }
    let mut written: DWORD = 0;
    // SAFETY: `pipe` is valid for writing and `data` outlives the call.
    let ok = unsafe {
        WriteFile(
            pipe,
            data.as_ptr() as *const _,
            data.len() as DWORD,
            &mut written,
            null_mut(),
        )
    };
    if ok == 0 || written as usize != data.len() {
        return false;
    }
    // SAFETY: `pipe` is valid.
    unsafe {
        FlushFileBuffers(pipe);
    }
    true
}

fn handle_client(pipe: HANDLE, router_hwnd_raw: usize, shutdown: Arc<AtomicBool>) {
    let mut pending: Vec<u8> = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];

    while !shutdown.load(Ordering::SeqCst) {
        let mut bytes_read: DWORD = 0;
        // SAFETY: `pipe` is valid and `chunk` is a writable stack buffer.
        let ok = unsafe {
            ReadFile(
                pipe,
                chunk.as_mut_ptr() as *mut _,
                chunk.len() as DWORD,
                &mut bytes_read,
                null_mut(),
            )
        };
        if ok == 0 || bytes_read == 0 {
            break;
        }
        pending.extend_from_slice(&chunk[..bytes_read as usize]);

        while let Some(pos) = pending.iter().position(|&b| b == b'\n') {
            let line_bytes: Vec<u8> = pending.drain(..=pos).collect();
            let line = match std::str::from_utf8(&line_bytes) {
                Ok(s) => s.trim(),
                Err(_) => {
                    if !write_line(pipe, r#"{"ok":false,"error":"invalid_utf8"}"#) {
                        break;
                    }
                    continue;
                }
            };
            if line.is_empty() {
                continue;
            }
            let reply = dispatch_line(line, router_hwnd_raw);
            if !write_line(pipe, &reply) {
                // SAFETY: clean disconnect and close on write failure.
                unsafe {
                    DisconnectNamedPipe(pipe);
                    CloseHandle(pipe);
                }
                return;
            }
        }
    }

    // SAFETY: `pipe` is exclusively owned by this client thread.
    unsafe {
        DisconnectNamedPipe(pipe);
        CloseHandle(pipe);
    }
}

fn dispatch_line(line: &str, router_hwnd_raw: usize) -> String {
    let cmd: ControlCommand = match serde_json::from_str(line) {
        Ok(c) => c,
        Err(e) => {
            return serde_json::json!({
                "ok": false,
                "error": format!("parse_error: {}", e),
            })
            .to_string();
        }
    };

    let (reply_tx, reply_rx) = sync_channel(1);
    let raw_req = Box::into_raw(Box::new(ControlRequest { cmd, reply_tx }));
    // SAFETY: ownership of `raw_req` transfers to the WndProc thread if PostMessageW succeeds;
    // on failure we immediately reclaim it below.
    let posted = unsafe {
        PostMessageW(
            router_hwnd_raw as HWND,
            WM_USER_HANDLE_CONTROL_COMMAND_INTERNAL,
            0,
            raw_req as isize,
        )
    };
    if posted == 0 {
        // SAFETY: PostMessageW failed so the receiver never received `raw_req`.
        let _ = unsafe { Box::from_raw(raw_req) };
        return r#"{"ok":false,"error":"window_unavailable"}"#.to_string();
    }

    match reply_rx.recv_timeout(REPLY_TIMEOUT) {
        Ok(reply) => reply,
        Err(_) => r#"{"ok":false,"error":"timeout"}"#.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_all_control_commands() {
        let ping: ControlCommand = serde_json::from_str(r#"{"cmd":"ping"}"#).unwrap();
        assert_eq!(ping, ControlCommand::Ping);

        let status: ControlCommand = serde_json::from_str(r#"{"cmd":"status"}"#).unwrap();
        assert_eq!(status, ControlCommand::Status);

        let td: ControlCommand =
            serde_json::from_str(r#"{"cmd":"touch_down","slot":9,"x":123,"y":456}"#).unwrap();
        assert_eq!(
            td,
            ControlCommand::TouchDown {
                slot: Some(9),
                x: 123,
                y: 456
            }
        );

        let td_default: ControlCommand =
            serde_json::from_str(r#"{"cmd":"touch_down","x":10,"y":20}"#).unwrap();
        assert_eq!(
            td_default,
            ControlCommand::TouchDown {
                slot: None,
                x: 10,
                y: 20
            }
        );

        let tu: ControlCommand = serde_json::from_str(r#"{"cmd":"touch_up","slot":8}"#).unwrap();
        assert_eq!(tu, ControlCommand::TouchUp { slot: Some(8) });

        let key: ControlCommand =
            serde_json::from_str(r#"{"cmd":"key","code":57,"down":true}"#).unwrap();
        assert_eq!(key, ControlCommand::Key { code: 57, down: true });

        let sr: ControlCommand =
            serde_json::from_str(r#"{"cmd":"set_rect","x":0,"y":36,"w":1280,"h":720,"show":true}"#)
                .unwrap();
        assert_eq!(
            sr,
            ControlCommand::SetRect {
                x: 0,
                y: 36,
                w: 1280,
                h: 720,
                show: Some(true)
            }
        );

        let sv: ControlCommand =
            serde_json::from_str(r#"{"cmd":"set_visible","visible":false}"#).unwrap();
        assert_eq!(sv, ControlCommand::SetVisible { visible: false });

        let sd: ControlCommand = serde_json::from_str(r#"{"cmd":"shutdown"}"#).unwrap();
        assert_eq!(sd, ControlCommand::Shutdown);
    }

    #[test]
    fn slot_clamping_avoids_mouse_and_keymap_slots() {
        assert_eq!(clamp_external_touch_slot(None), 8);
        assert_eq!(clamp_external_touch_slot(Some(-5)), 8);
        assert_eq!(clamp_external_touch_slot(Some(0)), 8);
        assert_eq!(clamp_external_touch_slot(Some(3)), 8);
        assert_eq!(clamp_external_touch_slot(Some(8)), 8);
        assert_eq!(clamp_external_touch_slot(Some(17)), 17);
        assert_eq!(clamp_external_touch_slot(Some(99)), 17);
    }

    #[test]
    fn parse_keymap_control_commands() {
        let gk: ControlCommand = serde_json::from_str(r#"{"cmd":"get_keymap"}"#).unwrap();
        assert_eq!(gk, ControlCommand::GetKeymap);

        let lk: ControlCommand =
            serde_json::from_str(r#"{"cmd":"load_keymap","path":"E:/p.json"}"#).unwrap();
        assert_eq!(
            lk,
            ControlCommand::LoadKeymap {
                path: "E:/p.json".into()
            }
        );

        let en: ControlCommand =
            serde_json::from_str(r#"{"cmd":"set_keymap_enabled","enabled":false}"#).unwrap();
        assert_eq!(en, ControlCommand::SetKeymapEnabled { enabled: false });

        let sk: ControlCommand = serde_json::from_str(
            r#"{"cmd":"set_keymap","profile":{"name":"ark","enabled":true,"bindings":[]}}"#,
        )
        .unwrap();
        assert!(matches!(sk, ControlCommand::SetKeymap { .. }));
    }

    #[test]
    fn pipe_security_descriptor_builds_for_current_user() {
        let sid = current_user_sid_string();
        assert!(sid.as_deref().is_some_and(|s| s.starts_with("S-1-")));
        let sd = PipeSecurityDescriptor::for_current_user_medium_il();
        assert!(sd.is_some());
    }
}
