use crate::{quartz, Frame, Pixfmt};
use std::{
    io,
    marker::PhantomData,
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc, Condvar, Mutex,
    },
    time::{Duration, Instant},
};

struct FrameSlot<T> {
    frame: Mutex<Option<T>>,
    ready: Condvar,
}

impl<T> FrameSlot<T> {
    fn new() -> Self {
        Self {
            frame: Mutex::new(None),
            ready: Condvar::new(),
        }
    }

    fn push(&self, frame: T) {
        let old = match self.frame.lock() {
            Ok(mut slot) => {
                let old = slot.replace(frame);
                self.ready.notify_one();
                old
            }
            Err(_) => Some(frame),
        };
        drop(old);
    }

    fn take(&self, timeout: Duration) -> io::Result<T> {
        let mut slot = self
            .frame
            .lock()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
        if let Some(frame) = slot.take() {
            return Ok(frame);
        }
        if timeout.is_zero() {
            return Err(io::ErrorKind::WouldBlock.into());
        }
        let deadline = Instant::now() + timeout;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(io::ErrorKind::WouldBlock.into());
            }
            let (next_slot, wait_res) = self
                .ready
                .wait_timeout(slot, remaining)
                .map_err(|_| io::Error::from(io::ErrorKind::Other))?;
            slot = next_slot;
            if let Some(frame) = slot.take() {
                return Ok(frame);
            }
            if wait_res.timed_out() {
                return Err(io::ErrorKind::WouldBlock.into());
            }
        }
    }
}

pub struct Capturer {
    inner: quartz::Capturer,
    frame: Arc<FrameSlot<quartz::Frame>>,
    source_updates: Arc<AtomicU32>,
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        let frame = Arc::new(FrameSlot::new());
        let source_updates = Arc::new(AtomicU32::new(0));

        let f = frame.clone();
        let updates = source_updates.clone();
        let inner = quartz::Capturer::new(
            display.0,
            display.width(),
            display.height(),
            quartz::PixelFormat::Argb8888,
            Default::default(),
            move |inner| {
                updates.fetch_add(1, Ordering::Relaxed);
                f.push(inner);
            },
        )
        .map_err(|_| io::Error::from(io::ErrorKind::Other))?;

        Ok(Capturer {
            inner,
            frame,
            source_updates,
        })
    }

    pub fn width(&self) -> usize {
        self.inner.width()
    }

    pub fn height(&self) -> usize {
        self.inner.height()
    }
}

impl crate::TraitCapturer for Capturer {
    fn take_source_updates(&mut self) -> u32 {
        self.source_updates.swap(0, Ordering::Relaxed)
    }

    fn frame<'a>(&'a mut self, timeout: Duration) -> io::Result<Frame<'a>> {
        let mut frame = self.frame.take(timeout)?;
        frame.surface_to_bgra(self.height());
        Ok(Frame::PixelBuffer(PixelBuffer {
            frame,
            data: PhantomData,
            width: self.width(),
            height: self.height(),
        }))
    }
}

pub struct PixelBuffer<'a> {
    frame: quartz::Frame,
    data: PhantomData<&'a [u8]>,
    width: usize,
    height: usize,
}

#[cfg(feature = "capture-diagnostics")]
impl PixelBuffer<'_> {
    pub fn capture_callback_elapsed(&self) -> Duration {
        self.frame.callback_at.elapsed()
    }
}

impl<'a> crate::TraitPixelBuffer for PixelBuffer<'a> {
    fn data(&self) -> &[u8] {
        &*self.frame
    }

    fn width(&self) -> usize {
        self.width
    }

    fn height(&self) -> usize {
        self.height
    }

    fn stride(&self) -> Vec<usize> {
        let mut v = Vec::new();
        v.push(self.frame.stride());
        v
    }

    fn pixfmt(&self) -> Pixfmt {
        Pixfmt::BGRA
    }
}

pub struct Display(quartz::Display);

impl Display {
    pub fn primary() -> io::Result<Display> {
        Ok(Display(quartz::Display::primary()))
    }

    pub fn all() -> io::Result<Vec<Display>> {
        Ok(quartz::Display::online()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?
            .into_iter()
            .map(Display)
            .collect())
    }

    pub fn width(&self) -> usize {
        self.0.width()
    }

    pub fn height(&self) -> usize {
        self.0.height()
    }

    pub fn scale(&self) -> f64 {
        self.0.scale()
    }

    pub fn name(&self) -> String {
        self.0.id().to_string()
    }

    pub fn is_online(&self) -> bool {
        self.0.is_online()
    }

    pub fn origin(&self) -> (i32, i32) {
        let o = self.0.bounds().origin;
        (o.x as _, o.y as _)
    }

    pub fn is_primary(&self) -> bool {
        self.0.is_primary()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frame_slot_wakes_waiter_and_keeps_latest_frame() {
        let slot = Arc::new(FrameSlot::new());
        assert_eq!(
            slot.take(Duration::ZERO).unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );

        let producer = slot.clone();
        let handle = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(10));
            producer.push(1usize);
        });
        let started = Instant::now();
        assert_eq!(slot.take(Duration::from_millis(300)).unwrap(), 1);
        assert!(started.elapsed() < Duration::from_millis(200));
        handle.join().unwrap();

        slot.push(2usize);
        slot.push(3usize);
        assert_eq!(slot.take(Duration::ZERO).unwrap(), 3);
    }
}
