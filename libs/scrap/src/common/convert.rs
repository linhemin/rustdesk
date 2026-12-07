#![allow(non_camel_case_types)]
#![allow(non_snake_case)]
#![allow(non_upper_case_globals)]
#![allow(improper_ctypes)]
#![allow(dead_code)]

include!(concat!(env!("OUT_DIR"), "/yuv_ffi.rs"));

use rayon::prelude::*;
use std::sync::{Mutex, OnceLock};

#[cfg(not(target_os = "ios"))]
use crate::PixelBuffer;
use crate::{generate_call_macro, EncodeYuvFormat, TraitPixelBuffer};
use hbb_common::{bail, log, ResultType};

generate_call_macro!(call_yuv, false);

pub(super) type PlanarToRgb = unsafe extern "C" fn(
    *const u8,
    i32,
    *const u8,
    i32,
    *const u8,
    i32,
    *mut u8,
    i32,
    i32,
    i32,
) -> i32;
pub(super) type BiplanarToRgb =
    unsafe extern "C" fn(*const u8, i32, *const u8, i32, *mut u8, i32, i32, i32) -> i32;

#[derive(Clone, Copy)]
pub(super) enum YuvToRgb {
    Planar(PlanarToRgb, bool),
    Nv12(BiplanarToRgb),
}

struct RgbSource {
    convert: YuvToRgb,
    planes: [*const u8; 3],
    stride: [i32; 3],
    width: i32,
    dst_stride: i32,
}

// The conversion borrows the input planes read-only and joins every stripe before returning.
unsafe impl Sync for RgbSource {}

impl RgbSource {
    unsafe fn rows(&self, dst: &mut [u8], first: usize, count: i32) -> i32 {
        let plane = |index: usize, row: usize| {
            if row == 0 {
                self.planes[index]
            } else {
                self.planes[index].offset(row as isize * self.stride[index] as isize)
            }
        };
        let y = plane(0, first);
        match self.convert {
            YuvToRgb::Planar(convert, subsampled) => {
                let chroma_row = if subsampled { first / 2 } else { first };
                convert(
                    y,
                    self.stride[0],
                    plane(1, chroma_row),
                    self.stride[1],
                    plane(2, chroma_row),
                    self.stride[2],
                    dst.as_mut_ptr(),
                    self.dst_stride,
                    self.width,
                    count,
                )
            }
            YuvToRgb::Nv12(convert) => convert(
                y,
                self.stride[0],
                plane(1, first / 2),
                self.stride[1],
                dst.as_mut_ptr(),
                self.dst_stride,
                self.width,
                count,
            ),
        }
    }

    unsafe fn convert(&self, dst: &mut [u8], height: i32, pool: Option<&rayon::ThreadPool>) -> i32 {
        let Some(pool) = pool else {
            return self.rows(dst, 0, height);
        };
        let stride = self.dst_stride as usize;
        // I420 and NV12 stripes must begin on whole chroma rows.
        let rows = (height as usize)
            .div_ceil(pool.current_num_threads())
            .next_multiple_of(2);
        pool.install(|| {
            dst[..stride * height as usize]
                .par_chunks_mut(stride * rows)
                .enumerate()
                .map(|(index, stripe)| {
                    self.rows(stripe, index * rows, (stripe.len() / stride) as i32)
                })
                .find_any(|result| *result != 0)
                .unwrap_or(0)
        })
    }
}

fn conversion_pool() -> Option<&'static rayon::ThreadPool> {
    static POOL: OnceLock<Option<rayon::ThreadPool>> = OnceLock::new();
    POOL.get_or_init(|| {
        let threads = crate::codec::realtime_codec_thread_num(4);
        if threads < 2 {
            return None;
        }
        match rayon::ThreadPoolBuilder::new().num_threads(threads).build() {
            Ok(pool) => Some(pool),
            Err(err) => {
                log::warn!("Could not start video conversion workers: {err}");
                None
            }
        }
    })
    .as_ref()
}

pub(super) unsafe fn convert_yuv_to_rgb(
    convert: YuvToRgb,
    planes: [*const u8; 3],
    stride: [i32; 3],
    dst: &mut [u8],
    dst_stride: i32,
    width: i32,
    height: i32,
) -> i32 {
    static ACTIVE: Mutex<()> = Mutex::new(());
    let source = RgbSource {
        convert,
        planes,
        stride,
        width,
        dst_stride,
    };
    let can_split = width > 0
        && height >= 4
        && i64::from(width) * i64::from(height) >= 1920 * 1080
        && dst_stride > 0
        && (dst_stride as usize)
            .checked_mul(height as usize)
            .is_some_and(|len| len <= dst.len())
        && stride[0] > 0
        && stride[1] > 0
        && (matches!(convert, YuvToRgb::Nv12(_)) || stride[2] > 0);
    if can_split {
        // Concurrent sessions can convert on their own decoder thread while the pool is in use.
        if let Ok(_active) = ACTIVE.try_lock() {
            return source.convert(dst, height, conversion_pool());
        }
    }
    source.rows(dst, 0, height)
}

#[cfg(any(feature = "hwcodec", test))]
struct Nv12ToI420Job {
    src_y: *const u8,
    src_stride_y: i32,
    src_uv: *const u8,
    src_stride_uv: i32,
    dst_y: *mut u8,
    dst_stride_y: i32,
    dst_u: *mut u8,
    dst_stride_u: i32,
    dst_v: *mut u8,
    dst_stride_v: i32,
    width: i32,
}

// Each stripe writes disjoint even-aligned row ranges and joins before returning.
#[cfg(any(feature = "hwcodec", test))]
unsafe impl Sync for Nv12ToI420Job {}

#[cfg(any(feature = "hwcodec", test))]
impl Nv12ToI420Job {
    unsafe fn rows(&self, first: usize, count: i32) -> i32 {
        let chroma_row = first / 2;
        NV12ToI420(
            self.src_y.offset(first as isize * self.src_stride_y as isize),
            self.src_stride_y,
            self.src_uv
                .offset(chroma_row as isize * self.src_stride_uv as isize),
            self.src_stride_uv,
            self.dst_y.offset(first as isize * self.dst_stride_y as isize),
            self.dst_stride_y,
            self.dst_u
                .offset(chroma_row as isize * self.dst_stride_u as isize),
            self.dst_stride_u,
            self.dst_v
                .offset(chroma_row as isize * self.dst_stride_v as isize),
            self.dst_stride_v,
            self.width,
            count,
        )
    }

    unsafe fn convert(&self, height: i32, pool: Option<&rayon::ThreadPool>) -> i32 {
        let Some(pool) = pool else {
            return self.rows(0, height);
        };
        let height = height as usize;
        let rows = height.div_ceil(pool.current_num_threads()).next_multiple_of(2);
        let stripes = height.div_ceil(rows);
        pool.install(|| {
            (0..stripes)
                .into_par_iter()
                .map(|index| {
                    let first = index * rows;
                    let count = (height - first).min(rows) as i32;
                    self.rows(first, count)
                })
                .find_any(|result| *result != 0)
                .unwrap_or(0)
        })
    }
}

#[cfg(any(feature = "hwcodec", test))]
pub(super) unsafe fn convert_nv12_to_i420(
    src_y: *const u8,
    src_stride_y: i32,
    src_uv: *const u8,
    src_stride_uv: i32,
    dst_y: *mut u8,
    dst_stride_y: i32,
    dst_u: *mut u8,
    dst_stride_u: i32,
    dst_v: *mut u8,
    dst_stride_v: i32,
    width: i32,
    height: i32,
) -> i32 {
    static ACTIVE: Mutex<()> = Mutex::new(());
    let job = Nv12ToI420Job {
        src_y,
        src_stride_y,
        src_uv,
        src_stride_uv,
        dst_y,
        dst_stride_y,
        dst_u,
        dst_stride_u,
        dst_v,
        dst_stride_v,
        width,
    };
    let can_split = width > 0
        && height >= 4
        && i64::from(width) * i64::from(height) >= 1920 * 1080
        && src_stride_y > 0
        && src_stride_uv > 0
        && dst_stride_y > 0
        && dst_stride_u > 0
        && dst_stride_v > 0;
    if can_split {
        if let Ok(_active) = ACTIVE.try_lock() {
            return job.convert(height, conversion_pool());
        }
    }
    job.rows(0, height)
}

#[cfg(not(target_os = "ios"))]
type RgbToPlanar = unsafe extern "C" fn(
    *const u8,
    i32,
    *mut u8,
    i32,
    *mut u8,
    i32,
    *mut u8,
    i32,
    i32,
    i32,
) -> i32;

#[cfg(not(target_os = "ios"))]
type RgbToNv12 =
    unsafe extern "C" fn(*const u8, i32, *mut u8, i32, *mut u8, i32, i32, i32) -> i32;

#[cfg(not(target_os = "ios"))]
#[derive(Clone, Copy)]
enum RgbToYuv {
    Planar(RgbToPlanar),
    Nv12(RgbToNv12),
}

#[cfg(not(target_os = "ios"))]
struct YuvDest {
    convert: RgbToYuv,
    src: *const u8,
    src_stride: i32,
    planes: [*mut u8; 3],
    stride: [i32; 3],
    width: i32,
}

// Each stripe writes disjoint even-aligned row ranges and joins before returning.
#[cfg(not(target_os = "ios"))]
unsafe impl Sync for YuvDest {}

#[cfg(not(target_os = "ios"))]
impl YuvDest {
    unsafe fn rows(&self, first: usize, count: i32) -> i32 {
        let src = self.src.offset(first as isize * self.src_stride as isize);
        let y = self.planes[0].offset(first as isize * self.stride[0] as isize);
        let chroma_row = first / 2;
        match self.convert {
            RgbToYuv::Planar(convert) => convert(
                src,
                self.src_stride,
                y,
                self.stride[0],
                self.planes[1].offset(chroma_row as isize * self.stride[1] as isize),
                self.stride[1],
                self.planes[2].offset(chroma_row as isize * self.stride[2] as isize),
                self.stride[2],
                self.width,
                count,
            ),
            RgbToYuv::Nv12(convert) => convert(
                src,
                self.src_stride,
                y,
                self.stride[0],
                self.planes[1].offset(chroma_row as isize * self.stride[1] as isize),
                self.stride[1],
                self.width,
                count,
            ),
        }
    }

    unsafe fn convert(&self, height: i32, pool: Option<&rayon::ThreadPool>) -> i32 {
        let Some(pool) = pool else {
            return self.rows(0, height);
        };
        let height = height as usize;
        let rows = height.div_ceil(pool.current_num_threads()).next_multiple_of(2);
        let stripes = height.div_ceil(rows);
        pool.install(|| {
            (0..stripes)
                .into_par_iter()
                .map(|index| {
                    let first = index * rows;
                    let count = (height - first).min(rows) as i32;
                    self.rows(first, count)
                })
                .find_any(|result| *result != 0)
                .unwrap_or(0)
        })
    }
}

#[cfg(not(target_os = "ios"))]
unsafe fn convert_rgb_to_yuv(
    convert: RgbToYuv,
    src: *const u8,
    src_stride: i32,
    planes: [*mut u8; 3],
    stride: [i32; 3],
    width: i32,
    height: i32,
) -> i32 {
    static ACTIVE: Mutex<()> = Mutex::new(());
    let dest = YuvDest {
        convert,
        src,
        src_stride,
        planes,
        stride,
        width,
    };
    let can_split = width > 0
        && height >= 4
        && i64::from(width) * i64::from(height) >= 1920 * 1080
        && src_stride > 0
        && stride[0] > 0
        && stride[1] > 0
        && (matches!(convert, RgbToYuv::Nv12(_)) || stride[2] > 0);
    if can_split {
        if let Ok(_active) = ACTIVE.try_lock() {
            return dest.convert(height, conversion_pool());
        }
    }
    dest.rows(0, height)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parallel_yuv_conversion_preserves_chroma_and_padded_rgb_rows() {
        let (width, height, stride, rgb_stride) = (1921, 1081, 1984, 7744);
        let plane = |stride: i32, rows: i32, offset: usize| {
            (0..(stride * rows) as usize)
                .map(|i| (16 + (i / 7 + offset) % 220) as u8)
                .collect::<Vec<_>>()
        };
        let y = plane(stride, height, 0);
        let u = plane(stride, height, 60);
        let v = plane(stride, height, 140);
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(4)
            .build()
            .unwrap();
        for convert in [
            YuvToRgb::Planar(I420ToABGR, true),
            YuvToRgb::Planar(I444ToARGB, false),
            YuvToRgb::Nv12(NV12ToARGB),
        ] {
            let source = RgbSource {
                convert,
                planes: [y.as_ptr(), u.as_ptr(), v.as_ptr()],
                stride: [stride; 3],
                width,
                dst_stride: rgb_stride,
            };
            let mut serial = vec![0xCC; (rgb_stride * height) as usize];
            let mut parallel = serial.clone();
            unsafe {
                assert_eq!(source.convert(&mut serial, height, None), 0);
                assert_eq!(source.convert(&mut parallel, height, Some(&pool)), 0);
            }
            assert!(parallel == serial);
        }
    }

    #[cfg(not(target_os = "ios"))]
    #[test]
    fn parallel_rgb_to_yuv_preserves_chroma_and_padded_strides() {
        let (width, height, src_stride, y_stride, uv_stride) = (1921, 1081, 7744, 1984, 1984);
        let chroma_h = (height + 1) / 2;
        let src = (0..(src_stride * height) as usize)
            .map(|i| ((i * 31 + 17) % 251) as u8)
            .collect::<Vec<_>>();
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(4)
            .build()
            .unwrap();
        for convert in [
            RgbToYuv::Nv12(ARGBToNV12),
            RgbToYuv::Nv12(ABGRToNV12),
            RgbToYuv::Planar(ARGBToI420),
        ] {
            let mut y_s = vec![0xAA; (y_stride * height) as usize];
            let mut u_s = vec![0xBB; (uv_stride * chroma_h) as usize];
            let mut v_s = vec![0xCC; (uv_stride * chroma_h) as usize];
            let mut y_p = y_s.clone();
            let mut u_p = u_s.clone();
            let mut v_p = v_s.clone();
            let serial = YuvDest {
                convert,
                src: src.as_ptr(),
                src_stride,
                planes: [y_s.as_mut_ptr(), u_s.as_mut_ptr(), v_s.as_mut_ptr()],
                stride: [y_stride, uv_stride, uv_stride],
                width,
            };
            let parallel = YuvDest {
                convert,
                src: src.as_ptr(),
                src_stride,
                planes: [y_p.as_mut_ptr(), u_p.as_mut_ptr(), v_p.as_mut_ptr()],
                stride: [y_stride, uv_stride, uv_stride],
                width,
            };
            unsafe {
                assert_eq!(serial.convert(height, None), 0);
                assert_eq!(parallel.convert(height, Some(&pool)), 0);
            }
            assert!(y_p == y_s);
            assert!(u_p == u_s);
            assert!(v_p == v_s);
        }
    }

    #[test]
    fn parallel_nv12_to_i420_preserves_chroma_and_padded_strides() {
        let (width, height, stride, chroma_stride) = (1921, 1081, 1984, 1024);
        let chroma_h = (height + 1) / 2;
        let src_y = (0..(stride * height) as usize)
            .map(|i| (16 + (i / 5) % 220) as u8)
            .collect::<Vec<_>>();
        let src_uv = (0..(stride * chroma_h) as usize)
            .map(|i| (16 + (i / 3 + 40) % 220) as u8)
            .collect::<Vec<_>>();
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(4)
            .build()
            .unwrap();
        let mut y_s = vec![0xAA; (stride * height) as usize];
        let mut u_s = vec![0xBB; (chroma_stride * chroma_h) as usize];
        let mut v_s = vec![0xCC; (chroma_stride * chroma_h) as usize];
        let mut y_p = y_s.clone();
        let mut u_p = u_s.clone();
        let mut v_p = v_s.clone();
        let serial = Nv12ToI420Job {
            src_y: src_y.as_ptr(),
            src_stride_y: stride,
            src_uv: src_uv.as_ptr(),
            src_stride_uv: stride,
            dst_y: y_s.as_mut_ptr(),
            dst_stride_y: stride,
            dst_u: u_s.as_mut_ptr(),
            dst_stride_u: chroma_stride,
            dst_v: v_s.as_mut_ptr(),
            dst_stride_v: chroma_stride,
            width,
        };
        let parallel = Nv12ToI420Job {
            src_y: src_y.as_ptr(),
            src_stride_y: stride,
            src_uv: src_uv.as_ptr(),
            src_stride_uv: stride,
            dst_y: y_p.as_mut_ptr(),
            dst_stride_y: stride,
            dst_u: u_p.as_mut_ptr(),
            dst_stride_u: chroma_stride,
            dst_v: v_p.as_mut_ptr(),
            dst_stride_v: chroma_stride,
            width,
        };
        unsafe {
            assert_eq!(serial.convert(height, None), 0);
            assert_eq!(parallel.convert(height, Some(&pool)), 0);
        }
        assert!(y_p == y_s);
        assert!(u_p == u_s);
        assert!(v_p == v_s);
    }
}

#[cfg(not(target_os = "ios"))]
pub fn convert_to_yuv(
    captured: &PixelBuffer,
    dst_fmt: EncodeYuvFormat,
    dst: &mut Vec<u8>,
    mid_data: &mut Vec<u8>,
) -> ResultType<()> {
    let src = captured.data();
    let src_stride = captured.stride();
    let src_pixfmt = captured.pixfmt();
    let src_width = captured.width();
    let src_height = captured.height();
    if src_width > dst_fmt.w || src_height > dst_fmt.h {
        bail!(
            "src rect > dst rect: ({src_width}, {src_height}) > ({},{})",
            dst_fmt.w,
            dst_fmt.h
        );
    }
    if src_pixfmt == crate::Pixfmt::BGRA
        || src_pixfmt == crate::Pixfmt::RGBA
        || src_pixfmt == crate::Pixfmt::RGB565LE
    {
        // stride is calculated, not real, so we need to check it
        if src_stride[0] < src_width * src_pixfmt.bytes_per_pixel() {
            bail!(
                "src_stride too small: {} < {}",
                src_stride[0],
                src_width * src_pixfmt.bytes_per_pixel()
            );
        }
        if src.len() < src_stride[0] * src_height {
            bail!(
                "wrong src len, {} < {} * {}",
                src.len(),
                src_stride[0],
                src_height
            );
        }
    }
    let align = |x: usize| (x + 63) / 64 * 64;
    let unsupported = format!(
        "unsupported pixfmt conversion: {src_pixfmt:?} -> {:?}",
        dst_fmt.pixfmt
    );

    match (src_pixfmt, dst_fmt.pixfmt) {
        (crate::Pixfmt::BGRA, crate::Pixfmt::I420)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::I420)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::I420) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_uv = dst_fmt.stride[1];
            dst.resize(dst_fmt.h * dst_stride_y * 2, 0); // waste some memory to ensure memory safety
            let dst_y = dst.as_mut_ptr();
            let dst_u = dst[dst_fmt.u..].as_mut_ptr();
            let dst_v = dst[dst_fmt.v..].as_mut_ptr();
            let f = match src_pixfmt {
                crate::Pixfmt::BGRA => ARGBToI420,
                crate::Pixfmt::RGBA => ABGRToI420,
                crate::Pixfmt::RGB565LE => RGB565ToI420,
                _ => bail!(unsupported),
            };
            call_yuv!(convert_rgb_to_yuv(
                RgbToYuv::Planar(f),
                src.as_ptr(),
                src_stride[0] as _,
                [dst_y, dst_u, dst_v],
                [dst_stride_y as _, dst_stride_uv as _, dst_stride_uv as _],
                src_width as _,
                src_height as _,
            ));
        }
        (crate::Pixfmt::BGRA, crate::Pixfmt::NV12)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::NV12)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::NV12) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_uv = dst_fmt.stride[1];
            dst.resize(
                align(dst_fmt.h) * (align(dst_stride_y) + align(dst_stride_uv / 2)),
                0,
            );
            let dst_y = dst.as_mut_ptr();
            let dst_uv = dst[dst_fmt.u..].as_mut_ptr();
            let (input, input_stride) = match src_pixfmt {
                crate::Pixfmt::BGRA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGBA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGB565LE => {
                    let mid_stride = src_width * 4;
                    mid_data.resize(mid_stride * src_height, 0);
                    call_yuv!(RGB565ToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        mid_stride as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), mid_stride)
                }
                _ => bail!(unsupported),
            };
            let f = match src_pixfmt {
                crate::Pixfmt::BGRA => ARGBToNV12,
                crate::Pixfmt::RGBA => ABGRToNV12,
                crate::Pixfmt::RGB565LE => ARGBToNV12,
                _ => bail!(unsupported),
            };
            call_yuv!(convert_rgb_to_yuv(
                RgbToYuv::Nv12(f),
                input,
                input_stride as _,
                [dst_y, dst_uv, std::ptr::null_mut()],
                [dst_stride_y as _, dst_stride_uv as _, 0],
                src_width as _,
                src_height as _,
            ));
        }
        (crate::Pixfmt::BGRA, crate::Pixfmt::I444)
        | (crate::Pixfmt::RGBA, crate::Pixfmt::I444)
        | (crate::Pixfmt::RGB565LE, crate::Pixfmt::I444) => {
            let dst_stride_y = dst_fmt.stride[0];
            let dst_stride_u = dst_fmt.stride[1];
            let dst_stride_v = dst_fmt.stride[2];
            dst.resize(
                align(dst_fmt.h)
                    * (align(dst_stride_y) + align(dst_stride_u) + align(dst_stride_v)),
                0,
            );
            let dst_y = dst.as_mut_ptr();
            let dst_u = dst[dst_fmt.u..].as_mut_ptr();
            let dst_v = dst[dst_fmt.v..].as_mut_ptr();
            let (input, input_stride) = match src_pixfmt {
                crate::Pixfmt::BGRA => (src.as_ptr(), src_stride[0]),
                crate::Pixfmt::RGBA => {
                    mid_data.resize(src.len(), 0);
                    call_yuv!(ABGRToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        src_stride[0] as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), src_stride[0])
                }
                crate::Pixfmt::RGB565LE => {
                    let mid_stride = src_width * 4;
                    mid_data.resize(mid_stride * src_height, 0);
                    call_yuv!(RGB565ToARGB(
                        src.as_ptr(),
                        src_stride[0] as _,
                        mid_data.as_mut_ptr(),
                        mid_stride as _,
                        src_width as _,
                        src_height as _,
                    ));
                    (mid_data.as_ptr(), mid_stride)
                }
                _ => bail!(unsupported),
            };

            call_yuv!(ARGBToI444(
                input,
                input_stride as _,
                dst_y,
                dst_stride_y as _,
                dst_u,
                dst_stride_u as _,
                dst_v,
                dst_stride_v as _,
                src_width as _,
                src_height as _,
            ));
        }
        _ => {
            bail!(unsupported);
        }
    }
    Ok(())
}

#[cfg(not(target_os = "ios"))]
pub fn convert(captured: &PixelBuffer, pixfmt: crate::Pixfmt, dst: &mut Vec<u8>) -> ResultType<()> {
    if captured.pixfmt() == pixfmt {
        dst.extend_from_slice(captured.data());
        return Ok(());
    }

    let src = captured.data();
    let src_stride = captured.stride();
    let src_pixfmt = captured.pixfmt();
    let src_width = captured.width();
    let src_height = captured.height();

    let unsupported = format!(
        "unsupported pixfmt conversion: {src_pixfmt:?} -> {:?}",
        pixfmt
    );

    match (src_pixfmt, pixfmt) {
        (crate::Pixfmt::BGRA, crate::Pixfmt::RGBA) | (crate::Pixfmt::RGBA, crate::Pixfmt::BGRA) => {
            dst.resize(src.len(), 0);
            call_yuv!(ABGRToARGB(
                src.as_ptr(),
                src_stride[0] as _,
                dst.as_mut_ptr(),
                src_stride[0] as _,
                src_width as _,
                src_height as _,
            ));
        }
        _ => {
            bail!(unsupported);
        }
    }
    Ok(())
}
