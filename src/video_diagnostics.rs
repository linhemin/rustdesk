use base::message_proto::{
    video_frame::Union, TestDelay, VideoDiagnosticSample, VideoDiagnostics, VideoFrame,
};
use hbb_common::{lazy_static, log, ResultType};
use std::{
    collections::HashMap,
    io::ErrorKind,
    mem,
    sync::{
        atomic::{AtomicU64, Ordering::Relaxed},
        Mutex,
    },
    time::{Duration, Instant},
};

const SAMPLE_MAX_AGE: Duration = Duration::from_secs(3);
const SAMPLE_MAX_BYTES: usize = 2048;

lazy_static::lazy_static! {
    static ref CAPTURE_SAMPLES: Mutex<HashMap<usize, Sample>> = Default::default();
}

struct Sample {
    at: Instant,
    report: VideoDiagnosticSample,
}

impl Sample {
    fn new(metrics: String) -> Self {
        log::info!("video_diag_v1 {metrics}");
        Self {
            at: Instant::now(),
            report: VideoDiagnosticSample {
                time_unix_ms: hbb_common::get_time(),
                metrics,
                ..Default::default()
            },
        }
    }

    fn fresh(&self) -> Option<VideoDiagnosticSample> {
        (self.at.elapsed() <= SAMPLE_MAX_AGE).then(|| self.report.clone())
    }
}

pub(crate) fn peer_report(display: usize, send: &SendStats) -> Option<VideoDiagnostics> {
    let capture = CAPTURE_SAMPLES
        .lock()
        .unwrap()
        .get(&display)
        .and_then(Sample::fresh);
    let send = send.last.as_ref().and_then(Sample::fresh);
    if capture.is_none() && send.is_none() {
        return None;
    }
    Some(VideoDiagnostics {
        capture: capture.into(),
        send: send.into(),
        ..Default::default()
    })
}

pub(crate) fn clear_capture(display: usize) {
    CAPTURE_SAMPLES.lock().unwrap().remove(&display);
}

fn valid_metrics(metrics: &str, prefix: &str) -> bool {
    metrics.len() <= SAMPLE_MAX_BYTES
        && metrics.strip_prefix(prefix).is_some_and(|fields| {
            fields.split(' ').all(|field| {
                field.split_once('=').is_some_and(|(key, value)| {
                    !key.is_empty()
                        && key.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
                        && !value.is_empty()
                        && value
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'.')
                })
            })
        })
}

fn log_peer_sample(sample: &VideoDiagnosticSample, prefix: &str) {
    if sample.time_unix_ms > 0 && valid_metrics(&sample.metrics, prefix) {
        log::info!(
            "video_diag_peer_v1 host_time_ms={} {}",
            sample.time_unix_ms,
            sample.metrics
        );
    }
}

pub(crate) fn receive_peer_report(delay: &mut TestDelay, enabled: bool) {
    let incoming = delay.video_diagnostics.take();
    delay.request_video_diagnostics = enabled && !delay.from_client;
    if let Some(report) = incoming.filter(|_| delay.request_video_diagnostics) {
        if let Some(capture) = report.capture.as_ref() {
            log_peer_sample(capture, "role=capture ");
        }
        if let Some(send) = report.send.as_ref() {
            log_peer_sample(send, "role=send ");
        }
    }
}

pub(crate) fn frame_count(frame: &VideoFrame) -> usize {
    match &frame.union {
        Some(
            Union::Vp8s(v) | Union::Vp9s(v) | Union::Av1s(v) | Union::H264s(v) | Union::H265s(v),
        ) => v.frames.len(),
        Some(_) => 1,
        None => 0,
    }
}

#[derive(Clone, Copy, Debug)]
pub(crate) enum EncodeOutcome {
    Frames(usize),
    VpxNoOutput,
    Error,
}

impl EncodeOutcome {
    pub(crate) fn from_result(result: &ResultType<VideoFrame>) -> Self {
        match result {
            Ok(frame) => Self::Frames(frame_count(frame)),
            Err(error) if error.is::<scrap::VpxNoOutput>() => Self::VpxNoOutput,
            Err(_) => Self::Error,
        }
    }
}

#[derive(Default)]
pub(crate) struct EncodeStats {
    calls: usize,
    frames: usize,
    vpx_no_output: usize,
    empty_output: usize,
    errors: usize,
    max_us: u64,
    total_us: u64,
}

impl EncodeStats {
    pub(crate) fn record(&mut self, outcome: EncodeOutcome, elapsed_us: u64) {
        self.calls += 1;
        match outcome {
            EncodeOutcome::Frames(0) => self.empty_output += 1,
            EncodeOutcome::Frames(frames) => self.frames += frames,
            EncodeOutcome::VpxNoOutput => self.vpx_no_output += 1,
            EncodeOutcome::Error => self.errors += 1,
        }
        self.max_us = self.max_us.max(elapsed_us);
        self.total_us += elapsed_us;
    }
}

#[derive(Default)]
pub(crate) struct CaptureStats {
    dxgi_frames: usize,
    dxgi_no_frame: usize,
    gdi_frames: usize,
    gdi_no_frame: usize,
    screen_frames: usize,
    screen_no_frame: usize,
    capture_errors: usize,
    capture_max_us: u64,
    capture_total_us: u64,
    capture_callback: StageTiming,
    convert_max_us: u64,
    convert_total_us: u64,
    pub(crate) encode: EncodeStats,
    settled_quality_frames: usize,
    ack_wait_max_us: u64,
    ack_wait_total_us: u64,
    ack_missed: usize,
}

#[derive(Clone, Copy)]
pub(crate) enum CaptureBackend {
    #[cfg(windows)]
    Dxgi,
    #[cfg(windows)]
    Gdi,
    #[cfg(target_os = "macos")]
    Quartz,
    #[cfg(not(any(windows, target_os = "macos")))]
    Screen,
}

impl CaptureBackend {
    pub(crate) fn screen(_capturer: &dyn scrap::TraitCapturer) -> Self {
        #[cfg(windows)]
        {
            if _capturer.is_gdi() {
                Self::Gdi
            } else {
                Self::Dxgi
            }
        }
        #[cfg(target_os = "macos")]
        return Self::Quartz;
        #[cfg(not(any(windows, target_os = "macos")))]
        return Self::Screen;
    }

    fn name(self) -> &'static str {
        match self {
            #[cfg(windows)]
            Self::Dxgi => "dxgi",
            #[cfg(windows)]
            Self::Gdi => "gdi",
            #[cfg(target_os = "macos")]
            Self::Quartz => "quartz",
            #[cfg(not(any(windows, target_os = "macos")))]
            Self::Screen => "screen",
        }
    }
}

impl CaptureStats {
    pub(crate) fn capture(
        &mut self,
        backend: CaptureBackend,
        result: Result<bool, ErrorKind>,
        elapsed: Duration,
    ) {
        let elapsed = elapsed.as_micros() as u64;
        self.capture_max_us = self.capture_max_us.max(elapsed);
        self.capture_total_us += elapsed;
        let has_frame = match result {
            Ok(has_frame) => has_frame,
            Err(ErrorKind::WouldBlock) => false,
            Err(_) => {
                self.capture_errors += 1;
                return;
            }
        };
        match (backend, has_frame) {
            #[cfg(windows)]
            (CaptureBackend::Dxgi, true) => self.dxgi_frames += 1,
            #[cfg(windows)]
            (CaptureBackend::Gdi, true) => self.gdi_frames += 1,
            #[cfg(windows)]
            (CaptureBackend::Dxgi, false) => self.dxgi_no_frame += 1,
            #[cfg(windows)]
            (CaptureBackend::Gdi, false) => self.gdi_no_frame += 1,
            #[cfg(not(windows))]
            (_, true) => self.screen_frames += 1,
            #[cfg(not(windows))]
            (_, false) => self.screen_no_frame += 1,
        }
    }

    #[cfg(target_os = "macos")]
    pub(crate) fn capture_callback(&mut self, elapsed: Duration) {
        self.capture_callback.record(elapsed);
    }

    pub(crate) fn conversion(&mut self, elapsed: Duration) {
        let elapsed = elapsed.as_micros() as u64;
        self.convert_max_us = self.convert_max_us.max(elapsed);
        self.convert_total_us += elapsed;
    }

    pub(crate) fn settled_quality_refresh(&mut self) {
        self.settled_quality_frames += 1;
    }

    pub(crate) fn ack_wait(&mut self, elapsed: Duration, missed: usize) {
        let elapsed = elapsed.as_micros() as u64;
        self.ack_wait_max_us = self.ack_wait_max_us.max(elapsed);
        self.ack_wait_total_us += elapsed;
        self.ack_missed += missed;
    }

    pub(crate) fn report(
        &mut self,
        display: usize,
        backend: CaptureBackend,
        codec: scrap::CodecFormat,
        hardware: bool,
        target_kbps: u32,
        requested_cap_kbps: Option<u32>,
        size: (usize, usize),
        target_period: Duration,
        period: Duration,
    ) {
        let t = mem::take(self);
        #[cfg(windows)]
        let (dxgi_updates, dxgi_prefetched) = (
            scrap::dxgi::take_desktop_updates(),
            scrap::dxgi::take_prefetched_frames(),
        );
        #[cfg(not(windows))]
        let (dxgi_updates, dxgi_prefetched) = (0, 0);
        let settled_quality_frames = t.settled_quality_frames;
        let (width, height) = size;
        let encoding = if hardware { "gpu" } else { "cpu" };
        let requested_cap_kbps = requested_cap_kbps.map_or_else(|| "none".to_owned(), |v| v.to_string());
        let metrics = format!(
            "role=capture display={display} interval_ms={} backend={} target_fps={:.1} dxgi_frames={} dxgi_no_frame={} gdi_frames={} gdi_no_frame={} capture_errors={} capture_max_us={} convert_max_us={} encode_calls={} encoded_frames={} refresh_frames=0 encode_max_us={} ack_wait_max_us={} ack_missed={} codec={codec:?} encoding={encoding} target_kbps={target_kbps} requested_cap_kbps={requested_cap_kbps} encode_vpx_no_output={} encode_empty_output={} encode_errors={} refresh_calls=0 refresh_vpx_no_output=0 refresh_empty_output=0 refresh_errors=0 refresh_encode_max_us=0 width={width} height={height} capture_total_us={} convert_total_us={} encode_total_us={} refresh_encode_total_us=0 ack_wait_total_us={} dxgi_updates={dxgi_updates} dxgi_prefetched={dxgi_prefetched} settled_quality_frames={settled_quality_frames} screen_frames={} screen_no_frame={} capture_callback_count={} capture_callback_to_frame_max_us={} capture_callback_to_frame_total_us={}",
            period.as_millis(), backend.name(),
            1.0 / target_period.as_secs_f64(), t.dxgi_frames, t.dxgi_no_frame, t.gdi_frames,
            t.gdi_no_frame, t.capture_errors, t.capture_max_us, t.convert_max_us, t.encode.calls,
            t.encode.frames, t.encode.max_us, t.ack_wait_max_us, t.ack_missed,
            t.encode.vpx_no_output, t.encode.empty_output, t.encode.errors,
            t.capture_total_us, t.convert_total_us, t.encode.total_us, t.ack_wait_total_us,
            t.screen_frames, t.screen_no_frame, t.capture_callback.samples,
            t.capture_callback.max_us, t.capture_callback.total_us,
        );
        let sample = Sample::new(metrics);
        CAPTURE_SAMPLES.lock().unwrap().insert(display, sample);
    }
}

pub(crate) struct SendStats {
    since: Instant,
    frames: usize,
    queue_max: usize,
    queue_age_max_us: u64,
    send_max_us: u64,
    discarded: usize,
    last: Option<Sample>,
}

impl Default for SendStats {
    fn default() -> Self {
        Self {
            since: Instant::now(),
            frames: 0,
            queue_max: 0,
            queue_age_max_us: 0,
            send_max_us: 0,
            discarded: 0,
            last: None,
        }
    }
}

impl SendStats {
    pub(crate) fn discarded(&mut self, frames: usize) {
        self.discarded += frames;
    }

    pub(crate) fn record(&mut self, frames: usize, depth: usize, age: Duration, send: Duration) {
        self.frames += frames;
        self.queue_max = self.queue_max.max(depth);
        self.queue_age_max_us = self.queue_age_max_us.max(age.as_micros() as u64);
        self.send_max_us = self.send_max_us.max(send.as_micros() as u64);
    }

    pub(crate) fn report(&mut self, conn: i32, client_ack: bool) {
        let elapsed = self.since.elapsed();
        if elapsed < Duration::from_secs(1) {
            return;
        }
        let t = mem::take(self);
        if t.frames > 0 || t.discarded > 0 {
            self.last = Some(Sample::new(format!(
                "role=send conn={conn} interval_ms={} client_ack={client_ack} written_frames={} queue_max={} queue_age_max_us={} stream_write_max_us={} queue_discarded_frames={}",
                elapsed.as_millis(), t.frames, t.queue_max, t.queue_age_max_us, t.send_max_us, t.discarded,
            )));
        } else {
            self.last = t.last;
        }
    }
}

#[derive(Default)]
struct StageTiming {
    samples: u64,
    total_us: u64,
    max_us: u64,
}

impl StageTiming {
    fn record(&mut self, elapsed: Duration) {
        let us = elapsed.as_micros() as u64;
        self.samples += 1;
        self.total_us += us;
        self.max_us = self.max_us.max(us);
    }
}

#[derive(Default)]
pub(crate) struct ReceiveStats {
    received: AtomicU64,
    received_bytes: AtomicU64,
    decode_queue_max: AtomicU64,
    pub(crate) overwritten: AtomicU64,
    pub(crate) decoded: AtomicU64,
    pub(crate) decode_errors: AtomicU64,
    decode_max_us: AtomicU64,
    decode_total_us: AtomicU64,
    decode_calls: AtomicU64,
    #[cfg(windows)]
    decode_backends: AtomicU64,
    dequeue: Mutex<StageTiming>,
    submit: Mutex<StageTiming>,
}

impl ReceiveStats {
    pub(crate) fn record_received(&self, bytes: usize, frames: usize, depth: usize) {
        self.received.fetch_add(frames as u64, Relaxed);
        self.received_bytes.fetch_add(bytes as u64, Relaxed);
        self.decode_queue_max.fetch_max(depth as u64, Relaxed);
    }

    pub(crate) fn record_dequeue(&self, wait: Duration) {
        self.dequeue.lock().unwrap().record(wait);
    }

    pub(crate) fn record_submit(&self, elapsed: Duration) {
        self.submit.lock().unwrap().record(elapsed);
    }

    pub(crate) fn record_decode(
        &self,
        micros: u64,
        #[cfg(windows)] backend: Option<scrap::codec::DecoderBackend>,
    ) {
        self.decode_calls.fetch_add(1, Relaxed);
        self.decode_total_us.fetch_add(micros, Relaxed);
        self.decode_max_us.fetch_max(micros, Relaxed);
        #[cfg(windows)]
        if let Some(backend) = backend {
            self.decode_backends.fetch_or(1 << backend as u8, Relaxed);
        }
    }

    pub(crate) fn report(&self, interval_ms: u128, transport: &str, direct: bool) {
        log::info!(
            "video_diag_v1 {}",
            self.take_metrics(interval_ms, transport, direct)
        );
    }

    fn take_metrics(&self, interval_ms: u128, transport: &str, direct: bool) -> String {
        #[cfg(windows)]
        let names = {
            use scrap::codec::DecoderBackend;
            let backends = self.decode_backends.swap(0, Relaxed);
            DecoderBackend::ALL
                .into_iter()
                .filter(|backend| backends & (1 << *backend as u8) != 0)
                .map(DecoderBackend::name)
                .collect::<Vec<_>>()
                .join(",")
        };
        #[cfg(not(windows))]
        let names = "";
        let StageTiming {
            samples: dequeued,
            total_us: queue_wait_total_us,
            max_us: queue_wait_max_us,
        } = mem::take(&mut *self.dequeue.lock().unwrap());
        let StageTiming {
            samples: ui_submitted,
            total_us: enqueue_to_submit_total_us,
            max_us: enqueue_to_submit_max_us,
        } = mem::take(&mut *self.submit.lock().unwrap());
        format!(
            "role=receive transport={transport} interval_ms={interval_ms} received_frames={} decode_queue_max={} overwritten={} decoded_frames={} decode_errors={} decode_calls={} decode_total_us={} decode_max_us={} decode_backends={names} ui_submitted={ui_submitted} direct={direct} video_bytes={} dequeued={dequeued} decode_queue_wait_total_us={queue_wait_total_us} decode_queue_wait_max_us={queue_wait_max_us} enqueue_to_submit_total_us={enqueue_to_submit_total_us} enqueue_to_submit_max_us={enqueue_to_submit_max_us}",
            self.received.swap(0, Relaxed), self.decode_queue_max.swap(0, Relaxed),
            self.overwritten.swap(0, Relaxed), self.decoded.swap(0, Relaxed),
            self.decode_errors.swap(0, Relaxed), self.decode_calls.swap(0, Relaxed),
            self.decode_total_us.swap(0, Relaxed), self.decode_max_us.swap(0, Relaxed),
            self.received_bytes.swap(0, Relaxed)
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base::message_proto::{EncodedVideoFrame, EncodedVideoFrames};
    use hbb_common::protobuf::Message as _;

    #[test]
    fn diagnostic_samples_round_trip_without_echoing_remote_content() {
        let wire = TestDelay {
            video_diagnostics: Some(VideoDiagnostics {
                capture: Some(VideoDiagnosticSample {
                    time_unix_ms: 123,
                    metrics: "role=capture display=0 codec=VP8 encode_vpx_no_output=12".to_owned(),
                    ..Default::default()
                })
                .into(),
                ..Default::default()
            })
            .into(),
            ..Default::default()
        }
        .write_to_bytes()
        .unwrap();

        let mut probe = TestDelay::parse_from_bytes(&wire).unwrap();
        let capture = probe.video_diagnostics.capture.as_ref().unwrap();
        assert!(valid_metrics(&capture.metrics, "role=capture "));
        assert!(!valid_metrics(
            "role=capture display=0\nforged=1",
            "role=capture "
        ));
        receive_peer_report(&mut probe, true);
        assert!(probe.request_video_diagnostics);
        assert!(probe.video_diagnostics.is_none());

        let mut probe = TestDelay::parse_from_bytes(&wire).unwrap();
        receive_peer_report(&mut probe, false);
        assert!(!probe.request_video_diagnostics);
        assert!(probe.video_diagnostics.is_none());
    }

    #[test]
    fn capture_stage_metrics_are_available_to_the_peer() {
        #[cfg(windows)]
        let (backend, frame_count) = (CaptureBackend::Dxgi, "dxgi_frames=1");
        #[cfg(target_os = "macos")]
        let (backend, frame_count) = (CaptureBackend::Quartz, "screen_frames=1");
        #[cfg(not(any(windows, target_os = "macos")))]
        let (backend, frame_count) = (CaptureBackend::Screen, "screen_frames=1");

        let mut stats = CaptureStats::default();
        stats.capture(backend, Ok(true), Duration::from_micros(220));
        #[cfg(target_os = "macos")]
        stats.capture_callback(Duration::from_micros(180));
        let display = usize::MAX;
        stats.report(
            display,
            backend,
            scrap::CodecFormat::VP8,
            false,
            1000,
            None,
            (1920, 1080),
            Duration::from_millis(20),
            Duration::from_secs(1),
        );

        let report = peer_report(display, &SendStats::default()).unwrap();
        clear_capture(display);
        let metrics = &report.capture.as_ref().unwrap().metrics;
        assert!(valid_metrics(metrics, "role=capture "));
        assert!(metrics.split_whitespace().any(|field| field == frame_count));
        assert!(metrics.contains("capture_max_us=220 "));
        #[cfg(target_os = "macos")]
        assert!(metrics.contains("capture_callback_to_frame_max_us=180 "));
    }

    #[test]
    fn receive_report_measures_dequeue_and_ui_submission_separately() {
        let stats = ReceiveStats::default();
        stats.record_received(3072, 2, 1);
        stats.record_dequeue(Duration::from_micros(500));
        stats.record_dequeue(Duration::from_micros(2500));
        stats.record_submit(Duration::from_micros(3500));

        let metrics = stats.take_metrics(1000, "TCP", false);
        assert!(metrics.contains("ui_submitted=1 direct=false video_bytes=3072 dequeued=2"));
        assert!(metrics.contains("decode_queue_wait_total_us=3000 decode_queue_wait_max_us=2500"));
        assert!(metrics.contains("enqueue_to_submit_total_us=3500 enqueue_to_submit_max_us=3500"));
        let next = stats.take_metrics(1000, "TCP", true);
        assert!(next.contains("ui_submitted=0 direct=true video_bytes=0 dequeued=0"));
        assert!(next.contains("decode_queue_wait_total_us=0 decode_queue_wait_max_us=0"));
    }

    #[test]
    fn counts_vpx_no_output_separately_from_encoding_errors() {
        let mut frame = VideoFrame::new();
        frame.set_vp8s(EncodedVideoFrames {
            frames: vec![EncodedVideoFrame::new()],
            ..Default::default()
        });
        let results = [
            Ok(frame),
            Ok(VideoFrame::new()),
            Err(scrap::VpxNoOutput.into()),
            Err(hbb_common::anyhow::anyhow!("encoder failure")),
        ];
        let mut stats = EncodeStats::default();
        for result in &results {
            stats.record(EncodeOutcome::from_result(result), 100);
        }
        assert_eq!(stats.calls, 4);
        assert_eq!(stats.frames, 1);
        assert_eq!(stats.vpx_no_output, 1);
        assert_eq!(stats.empty_output, 1);
        assert_eq!(stats.errors, 1);
    }
}
