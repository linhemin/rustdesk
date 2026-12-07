use std::mem::size_of;
use winapi::{
    shared::windef::{HBITMAP, HDC},
    um::wingdi::{
        BitBlt,
        CreateCompatibleBitmap,
        CreateCompatibleDC,
        CreateDCW,
        DeleteDC,
        DeleteObject,
        GetDIBits,
        SelectObject,
        BITMAPINFO,
        BITMAPINFOHEADER,
        BI_RGB,
        CAPTUREBLT,
        DIB_RGB_COLORS, //CAPTUREBLT,
        HGDI_ERROR,
        RGBQUAD,
        SRCCOPY,
    },
};

const PIXEL_WIDTH: i32 = 4;

pub struct CapturerGDI {
    screen_dc: HDC,
    dc: HDC,
    bmp: HBITMAP,
    width: i32,
    height: i32,
}

impl CapturerGDI {
    pub fn new(name: &[u16], width: i32, height: i32) -> Result<Self, Box<dyn std::error::Error>> {
        /* or Enumerate monitors with EnumDisplayMonitors,
        https://stackoverflow.com/questions/34987695/how-can-i-get-an-hmonitor-handle-from-a-display-device-name
            #[no_mangle]
            pub extern "C" fn callback(m: HMONITOR, dc: HDC, rect: LPRECT, lp: LPARAM) -> BOOL {}
        */
        /*
        shared::windef::HMONITOR,
        winuser::{GetMonitorInfoW, GetSystemMetrics, MONITORINFOEXW},
        let mut mi: MONITORINFOEXW = std::mem::MaybeUninit::uninit().assume_init();
        mi.cbSize = size_of::<MONITORINFOEXW>() as _;
        if GetMonitorInfoW(m, &mut mi as *mut MONITORINFOEXW as _) == 0 {
            return Err(format!("Failed to get monitor information of: {:?}", m).into());
        }
        */
        unsafe {
            if name.is_empty() {
                return Err("Empty display name".into());
            }
            let screen_dc = CreateDCW(&name[0], 0 as _, 0 as _, 0 as _);
            if screen_dc.is_null() {
                return Err("Failed to create dc from monitor name".into());
            }

            // Create a Windows Bitmap, and copy the bits into it
            let dc = CreateCompatibleDC(screen_dc);
            if dc.is_null() {
                DeleteDC(screen_dc);
                return Err("Can't get a Windows display".into());
            }

            let bmp = CreateCompatibleBitmap(screen_dc, width, height);
            if bmp.is_null() {
                DeleteDC(screen_dc);
                DeleteDC(dc);
                return Err("Can't create a Windows buffer".into());
            }

            let res = SelectObject(dc, bmp as _);
            if res.is_null() || res == HGDI_ERROR {
                DeleteDC(screen_dc);
                DeleteDC(dc);
                DeleteObject(bmp as _);
                return Err("Can't select Windows buffer".into());
            }
            Ok(Self {
                screen_dc,
                dc,
                bmp,
                width,
                height,
            })
        }
    }

    pub fn frame(&self, data: &mut Vec<u8>) -> Result<(), Box<dyn std::error::Error>> {
        unsafe {
            let res = BitBlt(
                self.dc,
                0,
                0,
                self.width,
                self.height,
                self.screen_dc,
                0,
                0,
                bitblt_rop(dwm_composition_enabled()),
            );
            if res == 0 {
                return Err("Failed to copy screen to Windows buffer".into());
            }

            let stride = self.width * PIXEL_WIDTH;
            let size: usize = (stride * self.height) as usize;
            let mut data1: Vec<u8> = Vec::with_capacity(size);
            data1.set_len(size);
            data.resize(size, 0);

            let mut bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as _,
                    biWidth: self.width as _,
                    biHeight: self.height as _,
                    biPlanes: 1,
                    biBitCount: (8 * PIXEL_WIDTH) as _,
                    biCompression: BI_RGB,
                    biSizeImage: (self.width * self.height * PIXEL_WIDTH) as _,
                    biXPelsPerMeter: 0,
                    biYPelsPerMeter: 0,
                    biClrUsed: 0,
                    biClrImportant: 0,
                },
                bmiColors: [RGBQUAD {
                    rgbBlue: 0,
                    rgbGreen: 0,
                    rgbRed: 0,
                    rgbReserved: 0,
                }],
            };

            // copy bits into Vec
            let res = GetDIBits(
                self.dc,
                self.bmp,
                0,
                self.height as _,
                &mut data[0] as *mut u8 as _,
                &mut bmi as _,
                DIB_RGB_COLORS,
            );
            if res == 0 {
                return Err("GetDIBits failed".into());
            }
            crate::common::ARGBMirror(
                data.as_ptr(),
                stride,
                data1.as_mut_ptr(),
                stride,
                self.width,
                self.height,
            );
            crate::common::ARGBRotate(
                data1.as_ptr(),
                stride,
                data.as_mut_ptr(),
                stride,
                self.width,
                self.height,
                crate::RotationMode::kRotate180,
            );
            Ok(())
        }
    }
}

impl Drop for CapturerGDI {
    fn drop(&mut self) {
        unsafe {
            DeleteDC(self.screen_dc);
            DeleteDC(self.dc);
            DeleteObject(self.bmp as _);
        }
    }
}

// When DWM composition is enabled (always on Windows 8+), layered windows are already
// composited into the screen DC and passing CAPTUREBLT makes GDI hide and re-show the
// hardware cursor on every BitBlt, causing visible cursor flickering on the host.
#[inline]
fn bitblt_rop(dwm_enabled: bool) -> u32 {
    if dwm_enabled {
        SRCCOPY
    } else {
        SRCCOPY | CAPTUREBLT
    }
}

fn dwm_composition_enabled() -> bool {
    use std::{ptr, sync::OnceLock};
    use winapi::{
        shared::{
            minwindef::{BOOL, DWORD, FALSE},
            winerror::S_OK,
        },
        um::{
            libloaderapi::{FreeLibrary, GetProcAddress, LoadLibraryExA},
            winnt::HRESULT,
        },
    };

    type DwmIsCompositionEnabledFn = unsafe extern "system" fn(*mut BOOL) -> HRESULT;
    const LOAD_LIBRARY_SEARCH_SYSTEM32: DWORD = 0x0000_0800;

    static DWM_IS_COMPOSITION_ENABLED: OnceLock<Option<DwmIsCompositionEnabledFn>> =
        OnceLock::new();

    let func = *DWM_IS_COMPOSITION_ENABLED.get_or_init(|| unsafe {
        let module = LoadLibraryExA(
            b"dwmapi.dll\0".as_ptr() as _,
            ptr::null_mut(),
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        );
        if module.is_null() {
            return None;
        }
        let proc = GetProcAddress(module, b"DwmIsCompositionEnabled\0".as_ptr() as _);
        if proc.is_null() {
            FreeLibrary(module);
            return None;
        }
        Some(std::mem::transmute::<_, DwmIsCompositionEnabledFn>(proc))
    });

    let Some(func) = func else {
        return false;
    };
    let mut enabled: BOOL = FALSE;
    unsafe { func(&mut enabled) == S_OK && enabled != FALSE }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bitblt_rop_omits_captureblt_when_dwm_composition_is_enabled() {
        assert_eq!(bitblt_rop(true), SRCCOPY);
        assert_eq!(bitblt_rop(true) & CAPTUREBLT, 0);
    }

    #[test]
    fn bitblt_rop_keeps_captureblt_when_dwm_composition_is_disabled() {
        assert_eq!(bitblt_rop(false), SRCCOPY | CAPTUREBLT);
    }

    #[test]
    fn dwm_composition_enabled_is_true_on_modern_windows() {
        assert!(dwm_composition_enabled());
    }
}
