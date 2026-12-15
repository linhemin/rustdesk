use super::{Bytes, Channels, Decoder, INPUT_RATE, PACKET_FRAMES};
use hbb_common::{anyhow::anyhow, bail, libc, log, tokio::sync::oneshot, ResultType};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, Write},
    os::unix::fs::{FileTypeExt, OpenOptionsExt},
    path::{Path, PathBuf},
    process::Command,
    sync::mpsc::Receiver,
};
use uuid::Uuid;

const PACTL: &str = "/usr/bin/pactl";

fn runtime_dir() -> PathBuf {
    PathBuf::from(format!("/run/user/{}", unsafe { libc::geteuid() }))
}

pub(in crate::server) fn supported() -> bool {
    (unsafe { libc::geteuid() != 0 })
        && Path::new(PACTL).is_file()
        && runtime_dir().join("pulse/native").exists()
}

// Force a local PulseAudio or PipeWire-Pulse socket: the FIFO must be local.
fn pactl(args: &[&str]) -> ResultType<String> {
    let output = Command::new(PACTL)
        .arg(format!(
            "--server=unix:{}/pulse/native",
            runtime_dir().display()
        ))
        .args(args)
        .output()?;
    if !output.status.success() {
        bail!("pactl failed: {}", String::from_utf8_lossy(&output.stderr));
    }
    Ok(String::from_utf8(output.stdout)?)
}

struct Source {
    id: u32,
    path: PathBuf,
}

impl Source {
    fn open() -> ResultType<(Self, File, Decoder)> {
        let decoder = Decoder::new(INPUT_RATE, Channels::Stereo)?;
        let path = runtime_dir().join(format!("rustdesk-mic-{}", Uuid::new_v4()));
        let id = pactl(&[
            "load-module",
            "module-pipe-source",
            "source_name=RustDesk-Phone-Microphone",
            "source_properties=device.description=RustDesk-Phone-Microphone",
            &format!("file={}", path.display()),
            "format=s16le",
            "rate=48000",
            "channels=2",
        ])?
        .trim()
        .parse()?;
        let source = Self { id, path };
        let pipe = OpenOptions::new()
            .write(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
            .open(&source.path)?;
        if !pipe.metadata()?.file_type().is_fifo() {
            bail!("Phone microphone source is not a FIFO");
        }
        Ok((source, pipe, decoder))
    }
}

fn owns_module(modules: &str, id: &str, path: &Path) -> bool {
    let file = format!("file={}", path.display());
    modules.lines().any(|line| {
        let mut fields = line.split_whitespace();
        fields.next() == Some(id)
            && fields.next() == Some("module-pipe-source")
            && fields.any(|arg| arg == file)
    })
}

impl Drop for Source {
    fn drop(&mut self) {
        // An audio server restart may have reassigned our module number.
        let id = self.id.to_string();
        match pactl(&["list", "short", "modules"]) {
            Ok(modules) if owns_module(&modules, &id, &self.path) => {
                if let Err(err) = pactl(&["unload-module", &id]) {
                    log::trace!("Cannot unload phone microphone: {err}");
                }
            }
            Ok(_) => (),
            Err(err) => log::trace!("Cannot list audio modules: {err}"),
        }
        if let Err(err) = fs::remove_file(&self.path) {
            if err.kind() != io::ErrorKind::NotFound {
                log::trace!("Cannot clean up phone microphone FIFO: {err}");
            }
        }
    }
}

pub(super) fn run(rx: Receiver<Bytes>, ready: oneshot::Sender<ResultType<()>>) {
    let (_source, mut pipe, mut decoder) = match Source::open() {
        Ok(source) => source,
        Err(err) => {
            // Do not report missing Linux audio utilities as a missing VB-CABLE driver.
            let _ = ready.send(Err(anyhow!("Cannot create PulseAudio source: {err}")));
            return;
        }
    };
    if ready.send(Ok(())).is_err() {
        return;
    }
    for packet in rx {
        let mut samples = [0i16; PACKET_FRAMES * 2];
        if !matches!(
            decoder.decode(&packet, &mut samples, false),
            Ok(PACKET_FRAMES)
        ) {
            log::trace!("Invalid 20 ms phone microphone packet");
            return;
        }
        // 3840 bytes fit in Linux PIPE_BUF. Drop a whole frame if the reader stalls.
        let pcm = samples.map(i16::to_le);
        if let Err(err) = pipe.write_all(bytemuck::cast_slice(&pcm)) {
            if err.kind() != io::ErrorKind::WouldBlock {
                log::trace!("Phone microphone source stopped: {err}");
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disconnect_only_removes_the_current_sessions_microphone() {
        let modules = "19\tmodule-pipe-source\tsource_name=Original file=/run/user/1000/mic-old\n\
                       20\tmodule-pipe-source\tfile=/run/user/1000/mic rate=48000 channels=2\t";
        let path = Path::new("/run/user/1000/mic");
        assert!(owns_module(modules, "20", path));
        assert!(!owns_module(modules, "19", path));
    }
}
