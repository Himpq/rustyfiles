//! Removable drive notifications, received on a private window thread.

use std::collections::BTreeMap;
use std::sync::{Arc, atomic::{AtomicBool, Ordering}, mpsc};

use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Storage::FileSystem::{GetDriveTypeW, GetLogicalDrives, GetVolumeInformationW};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DBT_DEVICEARRIVAL, DBT_DEVNODES_CHANGED, DBT_DEVICEREMOVECOMPLETE, DefWindowProcW,
    DestroyWindow, DispatchMessageW, GetMessageW, KillTimer, PostMessageW, PostQuitMessage, RegisterClassW,
    SetTimer, TranslateMessage, WM_CLOSE, WM_DEVICECHANGE, WM_TIMER, WNDCLASSW, WS_EX_TOOLWINDOW, WS_POPUP,
};
use windows::core::{PCWSTR, w};

const TIMER: usize = 1;
type Volumes = BTreeMap<char, String>;

/// Stops the listener when dropped. The window and its thread close asynchronously.
pub struct Watch {
    hwnd: isize,
    stopped: Arc<AtomicBool>,
}

impl Drop for Watch {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::Release);
        unsafe { let _ = PostMessageW(Some(HWND(self.hwnd as *mut _)), WM_CLOSE, WPARAM(0), LPARAM(0)); }
    }
}

/// Watch USB disks and memory cards. Existing drives are recorded silently.
/// Calls the callback on the listener thread with the letter, label and whether the drive arrived.
pub fn watch(callback: impl Fn(char, String, bool) + Send + 'static) -> Option<Watch> {
    let (ready, window) = mpsc::sync_channel(1);
    let stopped = Arc::new(AtomicBool::new(false));
    let stop = stopped.clone();
    std::thread::Builder::new().name("rf-drive-events".into()).spawn(move || unsafe {
        let instance = GetModuleHandleW(None).unwrap_or_default();
        let class = w!("rustyfiles.DriveEvents");
        let wc = WNDCLASSW { lpfnWndProc: Some(window_proc), hInstance: instance.into(), lpszClassName: class, ..Default::default() };
        RegisterClassW(&wc);
        // Volume broadcasts go to top-level windows, including hidden ones.
        let Ok(hwnd) = CreateWindowExW(WS_EX_TOOLWINDOW, class, w!(""), WS_POPUP, 0, 0, 0, 0, None, None, Some(instance.into()), None) else {
            log::warn!("drive events: could not create the notification window");
            let _ = ready.send(None);
            return;
        };
        if ready.send(Some(hwnd.0 as isize)).is_err() {
            let _ = DestroyWindow(hwnd);
            return;
        }
        let mut volumes = scan();
        let mut msg = Default::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            if msg.message == WM_TIMER && msg.wParam.0 == TIMER {
                let _ = KillTimer(Some(hwnd), TIMER);
                let Some(next) = scan() else { continue };
                if let Some(before) = volumes.as_ref() {
                    for (letter, label, arrived) in changes(before, &next) {
                        if stop.load(Ordering::Acquire) { break; }
                        callback(letter, label, arrived);
                    }
                }
                volumes = Some(next);
            } else {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        if !stop.load(Ordering::Acquire) {
            log::warn!("drive events: notification window stopped");
        }
    }).ok()?;
    window.recv().ok().flatten().map(|hwnd| Watch { hwnd, stopped })
}

unsafe extern "system" fn window_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_DEVICECHANGE if matches!(wp.0 as u32, DBT_DEVICEARRIVAL | DBT_DEVICEREMOVECOMPLETE | DBT_DEVNODES_CHANGED) => {
            // A disk can send several broadcasts while its volumes are being mounted.
            unsafe { SetTimer(Some(hwnd), TIMER, 400, None); }
            LRESULT(0)
        }
        WM_CLOSE => {
            unsafe { let _ = DestroyWindow(hwnd); PostQuitMessage(0); }
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

/// Read labels without retaining handles, so safe removal is never held up by this listener.
fn scan() -> Option<Volumes> {
    let mask = unsafe { GetLogicalDrives() };
    if mask == 0 { return None; }
    let mut volumes = BTreeMap::new();
    for letter in 'A'..='Z' {
        if mask & (1 << (letter as u8 - b'A')) == 0 { continue; }
        let root = crate::wide::wide(format!("{letter}:\\"));
        // Windows calls external hard disks fixed. Check the storage bus for both kinds,
        // so network shares, optical drives and virtual disks are left out.
        if !matches!(unsafe { GetDriveTypeW(PCWSTR(root.as_ptr())) }, 2 | 3) || !crate::drives::external_bus(letter) { continue; }
        let mut label = [0u16; 261];
        if unsafe { GetVolumeInformationW(PCWSTR(root.as_ptr()), Some(&mut label), None, None, None, None) }.is_ok() {
            volumes.insert(letter, crate::wide::from_wide(&label));
        }
    }
    Some(volumes)
}

/// A letter that remains present can have its label changed without a new insertion.
fn changes(before: &Volumes, after: &Volumes) -> Vec<(char, String, bool)> {
    let mut events = Vec::new();
    for (&letter, label) in before {
        if !after.contains_key(&letter) { events.push((letter, label.clone(), false)); }
    }
    for (&letter, label) in after {
        if !before.contains_key(&letter) { events.push((letter, label.clone(), true)); }
    }
    events
}

#[cfg(test)]
mod tests {
    use super::{changes, Volumes};

    fn volumes(entries: &[(char, &str)]) -> Volumes {
        entries.iter().map(|&(letter, name)| (letter, name.to_string())).collect()
    }

    #[test]
    fn remembers_the_label_after_removal() {
        let before = volumes(&[('E', "Photos"), ('F', "Backup")]);
        let after = volumes(&[('F', "Backup"), ('G', "Card")]);
        assert_eq!(changes(&before, &after), vec![('E', "Photos".into(), false), ('G', "Card".into(), true)]);
    }

    #[test]
    fn changing_a_label_does_not_announce_a_new_drive() {
        assert!(changes(&volumes(&[('E', "Old")]), &volumes(&[('E', "New")])).is_empty());
    }
}
