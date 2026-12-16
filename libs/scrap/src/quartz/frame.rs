use std::{ops, ptr, slice};

use super::ffi::*;

pub struct Frame {
    surface: IOSurfaceRef,
    inner: &'static [u8],
    bgra: &'static [u8],
    bgra_stride: usize,
    #[cfg(feature = "capture-diagnostics")]
    pub(crate) callback_at: std::time::Instant,
}

impl Frame {
    pub unsafe fn new(surface: IOSurfaceRef) -> Frame {
        #[cfg(feature = "capture-diagnostics")]
        let callback_at = std::time::Instant::now();
        CFRetain(surface);
        IOSurfaceIncrementUseCount(surface);

        IOSurfaceLock(surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

        let inner = slice::from_raw_parts(
            IOSurfaceGetBaseAddress(surface) as *const u8,
            IOSurfaceGetAllocSize(surface),
        );

        Frame {
            surface,
            inner,
            bgra: &[],
            bgra_stride: 0,
            #[cfg(feature = "capture-diagnostics")]
            callback_at,
        }
    }

    #[inline]
    pub fn inner(&self) -> &[u8] {
        self.inner
    }

    pub fn stride(&self) -> usize {
        self.bgra_stride
    }

    pub fn surface_to_bgra(&mut self, h: usize) {
        unsafe {
            let plane0 = IOSurfaceGetBaseAddressOfPlane(self.surface, 0) as *const u8;
            let stride = IOSurfaceGetBytesPerRowOfPlane(self.surface, 0);
            let len = stride
                .saturating_mul(h)
                .min(IOSurfaceGetAllocSize(self.surface));
            self.bgra_stride = stride;
            self.bgra = if plane0.is_null() || len == 0 {
                &[]
            } else {
                slice::from_raw_parts(plane0, len)
            };
        }
    }
}

impl ops::Deref for Frame {
    type Target = [u8];
    fn deref<'a>(&'a self) -> &'a [u8] {
        self.bgra
    }
}

impl Drop for Frame {
    fn drop(&mut self) {
        unsafe {
            IOSurfaceUnlock(self.surface, SURFACE_LOCK_READ_ONLY, ptr::null_mut());

            IOSurfaceDecrementUseCount(self.surface);
            CFRelease(self.surface);
        }
    }
}
