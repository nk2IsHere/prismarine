//! The output that the process plays on: the device and layout that the
//! player chose, the list of output devices and the state of the device
//! opened last. A change of the choice reopens every running device.

use std::fmt::Write;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Mutex;

use cpal::traits::DeviceTrait;

use super::host::{self, Host};
use super::negotiate::{layouts, Format, Layout, Range};

/// The device and layout that the player chose. No device is the system
/// default.
#[derive(Clone, Debug, PartialEq)]
pub struct Choice {
    pub device: Option<String>,
    pub layout: Layout,
}

static CHOICE: Mutex<Choice> = Mutex::new(Choice {
    device: None,
    layout: Layout::Auto,
});

/// Counts the changes of [CHOICE]. A running device reopens when it differs
/// from the count that it opened at.
pub static GENERATION: AtomicU64 = AtomicU64::new(0);

/// Upmixes stereo to 5.1 and 7.1 outputs. Read by the callbacks of the
/// devices.
pub static UPMIX: AtomicBool = AtomicBool::new(false);

pub fn choice() -> Choice {
    CHOICE.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Sets the choice. Every running device reopens on it unless it is the
/// same.
pub fn set_choice(c: Choice) {
    let mut cur = CHOICE.lock().unwrap_or_else(|e| e.into_inner());
    if *cur != c {
        *cur = c;
        GENERATION.fetch_add(1, Ordering::AcqRel);
    }
}

/// True where the host converts any channel count of an output, as WASAPI
/// in shared mode does with AUTOCONVERTPCM.
pub const ANY_CHANNELS: bool = cfg!(windows);

/// The output device that a device opened last, as the player shows it.
#[derive(Clone, Debug, Default)]
pub struct Opened {
    pub id: String,
    pub name: String,
    pub format: Option<Format>,
    /// The chosen device was not found and the system default plays.
    pub missing: bool,
    /// The system default plays and the device follows it.
    pub follows: bool,
    /// The chosen id is not one of the host, such as an ALSA id under
    /// PulseAudio, and the system default plays.
    pub foreign: bool,
    /// The error of the last open that failed, empty after one that opened.
    pub error: String,
}

pub static OPENED: Mutex<Option<Opened>> = Mutex::new(None);

pub fn set_opened(o: Opened) {
    *OPENED.lock().unwrap_or_else(|e| e.into_inner()) = Some(o);
}

/// Returns the id of a device in the form that [find] takes.
pub fn id_of(d: &cpal::Device) -> Option<String> {
    d.id().ok().map(|i| i.to_string())
}

/// Returns the display name of a device.
pub fn name_of(d: &cpal::Device) -> String {
    d.description()
        .map(|x| x.name().to_string())
        .unwrap_or_else(|_| "Unknown device".to_string())
}

/// Returns the name of a device without its adapter, "LG TV" for "LG TV
/// (NVIDIA High Definition Audio)" where the adapter is the driver that
/// the platform gives. Otherwise the whole name.
fn short_name(d: &cpal::Device, name: &str) -> String {
    let driver = d
        .description()
        .ok()
        .and_then(|x| x.driver().map(str::to_string));
    match driver {
        Some(drv) if !drv.is_empty() => name
            .strip_suffix(&format!(" ({drv})"))
            .unwrap_or(name)
            .to_string(),
        _ => name.to_string(),
    }
}

/// Returns the default format and the supported configs of a device.
pub fn formats(d: &cpal::Device) -> Option<Formats> {
    let c = d.default_output_config().ok()?;
    let default = Format {
        channels: c.channels(),
        rate: c.sample_rate(),
        sample: c.sample_format(),
    };
    let supported = d
        .supported_output_configs()
        .map(|cs| cs.map(|c| Range::from(&c)).collect())
        .unwrap_or_default();
    Some((default, supported))
}

fn json_str(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn json_format(out: &mut String, f: Option<Format>) {
    match f {
        Some(f) => {
            let _ = write!(
                out,
                "{{\"channels\":{},\"rate\":{},\"sample\":\"{:?}\"}}",
                f.channels, f.rate, f.sample
            );
        }
        None => out.push_str("null"),
    }
}

/// The default format and supported configs of the default device of a
/// host of [Host::default_only], read once. Each read opens the device.
static DEFAULT_FORMATS: Mutex<Option<Option<Formats>>> = Mutex::new(None);

/// The default format and the supported configs of a device.
type Formats = (Format, Vec<Range>);

fn formats_of(h: &Host, d: &cpal::Device) -> Option<Formats> {
    if !h.default_only() {
        return formats(d);
    }
    DEFAULT_FORMATS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert_with(|| formats(d))
        .clone()
}

/// Lists the output devices of the host as a JSON array. Each has its id,
/// name, short name, whether it is the system default, its default format
/// and the channels of the layouts that it opens. The list opens no device
/// except the default device of a host of [Host::default_only], once.
pub fn list_json() -> String {
    let h = host::get();
    let default = h.default_id();
    let mut out = String::from("[");
    for d in h.outputs() {
        let Some(id) = id_of(&d) else { continue };
        let name = name_of(&d);
        let (format, chans) = match formats_of(&h, &d) {
            Some((f, r)) => (Some(f), layouts(f, &r, ANY_CHANNELS)),
            None => (None, Vec::new()),
        };
        if out.len() > 1 {
            out.push(',');
        }
        out.push_str("{\"id\":");
        json_str(&mut out, &id);
        out.push_str(",\"name\":");
        json_str(&mut out, &name);
        out.push_str(",\"short\":");
        json_str(&mut out, &short_name(&d, &name));
        let _ = write!(
            out,
            ",\"default\":{}",
            default.as_deref() == Some(id.as_str())
        );
        out.push_str(",\"format\":");
        json_format(&mut out, format);
        let _ = write!(out, ",\"layouts\":{chans:?}}}");
    }
    out.push(']');
    out
}

/// Returns the device opened last as a JSON object, or "null".
pub fn opened_json() -> String {
    let Some(o) = OPENED.lock().unwrap_or_else(|e| e.into_inner()).clone() else {
        return "null".into();
    };
    let mut out = String::from("{\"id\":");
    json_str(&mut out, &o.id);
    out.push_str(",\"name\":");
    json_str(&mut out, &o.name);
    out.push_str(",\"format\":");
    json_format(&mut out, o.format);
    let _ = write!(
        out,
        ",\"missing\":{},\"follows\":{},\"foreign\":{}",
        o.missing, o.follows, o.foreign
    );
    out.push_str(",\"error\":");
    json_str(&mut out, &o.error);
    out.push('}');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strings_are_escaped_for_json() {
        let mut s = String::new();
        json_str(&mut s, "a \"b\" \\ c\n");
        assert_eq!(s, r#""a \"b\" \\ c\u000a""#);
    }

    #[test]
    fn a_new_choice_counts_and_the_same_one_does_not() {
        let g = GENERATION.load(Ordering::Acquire);
        let c = Choice {
            device: Some("test:x".into()),
            layout: Layout::Stereo,
        };
        set_choice(c.clone());
        set_choice(c);
        assert_eq!(GENERATION.load(Ordering::Acquire), g + 1);
        set_choice(Choice {
            device: None,
            layout: Layout::Auto,
        });
    }
}
