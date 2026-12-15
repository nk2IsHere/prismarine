//! The audio host of the process, shared by every list and every open of a
//! device. On Linux it is the PulseAudio host when a PulseAudio server
//! answers, as PipeWire's pulse server does. It is ALSA otherwise, which
//! then offers its default device alone. A list of every ALSA device opens
//! each one and loads its plugins, such as JACK and OSS. libjack takes
//! thread-local storage keys on each load and does not give them back. On
//! macOS and Windows the host is the default host of cpal, CoreAudio and
//! WASAPI.
//!
//! A PulseAudio server moves a stream whose sink goes away to the default
//! sink and keeps it there when a sink of the same name comes back, under a
//! new index. [Host::index] reads that index for the device's watcher.

use std::sync::{Arc, Mutex, MutexGuard};

use cpal::traits::{DeviceTrait, HostTrait};
use cpal::HostId;

pub struct Host {
    pub cpal: cpal::Host,
    /// A connection of its own to the PulseAudio server, made at the first
    /// [Host::index]. None inside when it did not connect.
    #[cfg(target_os = "linux")]
    pulse: Mutex<Option<Option<pulseaudio::Client>>>,
}

static HOST: Mutex<Option<Arc<Host>>> = Mutex::new(None);

fn lock() -> MutexGuard<'static, Option<Arc<Host>>> {
    HOST.lock().unwrap_or_else(|e| e.into_inner())
}

/// Returns the host of the process. The first call connects to the sound
/// server, which takes up to 2 s when the server does not answer.
pub fn get() -> Arc<Host> {
    let mut h = lock();
    if let Some(h) = h.as_ref() {
        return h.clone();
    }
    let new = Arc::new(Host {
        cpal: cpal::default_host(),
        #[cfg(target_os = "linux")]
        pulse: Mutex::new(None),
    });
    *h = Some(new.clone());
    new
}

/// Drops [h] when it is still the host of the process. The next [get]
/// connects again, as after a restart of the sound server.
pub fn forget(h: &Arc<Host>) {
    let mut cur = lock();
    if cur.as_ref().is_some_and(|c| Arc::ptr_eq(c, h)) {
        *cur = None;
    }
}

impl Host {
    pub fn id(&self) -> HostId {
        self.cpal.id()
    }

    /// True when the host offers only its default device, ALSA on Linux.
    pub fn default_only(&self) -> bool {
        #[cfg(target_os = "linux")]
        {
            self.id() == HostId::Alsa
        }
        #[cfg(not(target_os = "linux"))]
        {
            false
        }
    }

    /// True when the server converts any rate and sample format of a
    /// stream, as PulseAudio does. The mix then opens at 48 kHz float32.
    pub fn converts(&self) -> bool {
        #[cfg(target_os = "linux")]
        {
            self.id() == HostId::PulseAudio
        }
        #[cfg(not(target_os = "linux"))]
        {
            false
        }
    }

    /// Returns the id of the default output.
    pub fn default_id(&self) -> Option<String> {
        self.cpal
            .default_output_device()
            .and_then(|d| d.id().ok())
            .map(|i| i.to_string())
    }

    /// Returns true when [id] is the id of another host, such as a saved
    /// ALSA id where PulseAudio plays, or an ALSA device other than the
    /// default where ALSA offers the default alone. The system default then
    /// plays.
    pub fn foreign(&self, id: &str) -> bool {
        let default = if self.default_only() {
            self.default_id()
        } else {
            None
        };
        foreign_id(id, self.id(), self.default_only(), default.as_deref())
    }

    /// Returns the output device with [id] when the host offers it.
    pub fn find(&self, id: &str) -> Option<cpal::Device> {
        let parsed = id.parse().ok()?;
        if self.foreign(id) {
            return None;
        }
        // An id of this host that is not foreign is the default id here.
        if self.default_only() {
            return self.cpal.default_output_device();
        }
        self.cpal.device_by_id(&parsed)
    }

    /// Returns the index that the sound server gives the output device with
    /// [id] on a host that moves streams between devices, PulseAudio on
    /// Linux. A device that is removed and added again under the same id
    /// gets a new index. None on other hosts and when the server has no
    /// such device.
    pub fn index(&self, id: &str) -> Option<u32> {
        #[cfg(target_os = "linux")]
        {
            let parsed = id.parse::<cpal::DeviceId>().ok()?;
            if self.id() != HostId::PulseAudio || parsed.host() != HostId::PulseAudio {
                return None;
            }
            let name = std::ffi::CString::new(parsed.id()).ok()?;
            let client = self
                .pulse
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .get_or_insert_with(connect_pulse)
                .clone()?;
            futures_executor::block_on(client.sink_info_by_name(name))
                .ok()
                .map(|s| s.index)
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = id;
            None
        }
    }

    /// Returns the output devices. A host of [Host::default_only] lists its
    /// default device alone.
    pub fn outputs(&self) -> Vec<cpal::Device> {
        if self.default_only() {
            return self.cpal.default_output_device().into_iter().collect();
        }
        self.cpal
            .output_devices()
            .map(|ds| ds.collect())
            .unwrap_or_default()
    }
}

/// Connects to the PulseAudio server. The handshake of the client has no
/// time limit. A server that does not answer within 2 s counts as none.
#[cfg(target_os = "linux")]
fn connect_pulse() -> Option<pulseaudio::Client> {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name("prismarine-audio-pulse".into())
        .spawn(move || {
            let _ = tx.send(pulseaudio::Client::from_env(c"prismarine-audio-out").ok());
        })
        .ok()?;
    rx.recv_timeout(std::time::Duration::from_secs(2))
        .ok()
        .flatten()
}

/// Returns true when [id] parses as the id of a host other than [host], or
/// as an id other than [default] of a host that offers [default] alone. An
/// id that does not parse is not foreign. It plays as a missing device.
fn foreign_id(id: &str, host: HostId, default_only: bool, default: Option<&str>) -> bool {
    match id.parse::<cpal::DeviceId>() {
        Ok(parsed) => parsed.host() != host || (default_only && default != Some(id)),
        Err(_) => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_that_do_not_parse_are_not_foreign() {
        let host = cpal::default_host().id();
        assert!(!foreign_id("missing:device", host, false, None));
        assert!(!foreign_id("nohost", host, false, None));
        let own = format!("{host}:x");
        assert!(!foreign_id(&own, host, false, None));
    }

    #[test]
    fn ids_that_do_not_parse_find_no_device_on_any_host() {
        for id in cpal::available_hosts() {
            let Ok(cpal) = cpal::host_from_id(id) else {
                continue;
            };
            let h = Host {
                cpal,
                #[cfg(target_os = "linux")]
                pulse: Mutex::new(None),
            };
            assert!(h.find("missing:device").is_none(), "{id:?}");
            assert!(h.find("nohost").is_none(), "{id:?}");
        }
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn alsa_ids_are_foreign_under_pulseaudio_and_other_than_the_default_under_alsa() {
        let pulse = HostId::PulseAudio;
        assert!(foreign_id(
            "alsa:front:CARD=Generic,DEV=0",
            pulse,
            false,
            None
        ));
        assert!(!foreign_id(
            "pulseaudio:alsa_output.pci",
            pulse,
            false,
            None
        ));
        let alsa = HostId::Alsa;
        let d = Some("alsa:default");
        assert!(foreign_id("alsa:front:CARD=Generic,DEV=0", alsa, true, d));
        assert!(foreign_id("pulseaudio:alsa_output.pci", alsa, true, d));
        assert!(!foreign_id("alsa:default", alsa, true, d));
    }
}
