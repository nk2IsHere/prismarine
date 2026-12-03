//! The format that an output device opens in, picked from the default and
//! supported configs of the device and the layout that the player chose.

use cpal::SampleFormat;

/// The speaker layout of the output. [Layout::Auto] takes the channels of
/// the default config of the device.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Layout {
    Auto,
    Stereo,
    Surround51,
    Surround71,
}

impl Layout {
    /// Returns the layout of a channel count, 0 for [Layout::Auto]. Other
    /// counts give [Layout::Auto].
    pub fn from_channels(channels: i32) -> Layout {
        match channels {
            2 => Layout::Stereo,
            6 => Layout::Surround51,
            8 => Layout::Surround71,
            _ => Layout::Auto,
        }
    }

    pub fn channels(self) -> Option<u16> {
        match self {
            Layout::Auto => None,
            Layout::Stereo => Some(2),
            Layout::Surround51 => Some(6),
            Layout::Surround71 => Some(8),
        }
    }
}

/// The layouts other than [Layout::Auto], by their channels.
pub const LAYOUTS: [u16; 3] = [2, 6, 8];

/// A format that a stream opens in.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Format {
    pub channels: u16,
    pub rate: u32,
    pub sample: SampleFormat,
}

/// A supported config of a device, with a range of rates.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Range {
    pub channels: u16,
    pub min_rate: u32,
    pub max_rate: u32,
    pub sample: SampleFormat,
}

impl Range {
    fn holds(&self, channels: u16, rate: u32) -> bool {
        self.channels == channels && (self.min_rate..=self.max_rate).contains(&rate)
    }
}

impl From<&cpal::SupportedStreamConfigRange> for Range {
    fn from(c: &cpal::SupportedStreamConfigRange) -> Range {
        Range {
            channels: c.channels(),
            min_rate: c.min_sample_rate(),
            max_rate: c.max_sample_rate(),
            sample: c.sample_format(),
        }
    }
}

/// Returns true for the sample formats that the output writes. DSD and
/// formats that a later cpal adds are not written.
pub fn writable(s: SampleFormat) -> bool {
    use SampleFormat::*;
    matches!(
        s,
        I8 | I16 | I24 | I32 | I64 | U8 | U16 | U24 | U32 | U64 | F32 | F64
    )
}

/// Returns true when the device opens [channels] at [rate]. A device that
/// converts any channel count, as WASAPI in shared mode does for an output,
/// passes [any_channels].
fn opens(default: Format, supported: &[Range], channels: u16, any_channels: bool) -> bool {
    channels == default.channels
        || any_channels
        || supported.iter().any(|r| r.holds(channels, default.rate))
}

/// Picks the format to open. The rate is always the rate of the default
/// config. The channels are those of [layout] when the device opens them,
/// else those of the default config. The sample format is the default one
/// when the device has it at these channels and the output writes it, else
/// float32, else any that it writes.
pub fn negotiate(
    default: Format,
    supported: &[Range],
    layout: Layout,
    any_channels: bool,
) -> Format {
    let channels = match layout.channels() {
        Some(c) if opens(default, supported, c, any_channels) => c,
        _ => default.channels,
    };
    let here: Vec<SampleFormat> = supported // alloc-cold: once per open
        .iter()
        .filter(|r| r.holds(channels, default.rate))
        .map(|r| r.sample)
        .collect();
    let has = |s: SampleFormat| writable(s) && (here.is_empty() || here.contains(&s));
    let sample = if has(default.sample) {
        default.sample
    } else if has(SampleFormat::F32) || here.is_empty() {
        SampleFormat::F32
    } else {
        here.iter()
            .copied()
            .find(|&s| writable(s))
            .unwrap_or(SampleFormat::F32)
    };
    Format {
        channels,
        rate: default.rate,
        sample,
    }
}

/// Returns the channels of each layout of [LAYOUTS] that the device opens.
pub fn layouts(default: Format, supported: &[Range], any_channels: bool) -> Vec<u16> {
    LAYOUTS
        .iter()
        .copied()
        .filter(|&c| opens(default, supported, c, any_channels))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use SampleFormat::*;

    const STEREO: Format = Format {
        channels: 2,
        rate: 48000,
        sample: F32,
    };

    fn range(channels: u16, min: u32, max: u32, sample: SampleFormat) -> Range {
        Range {
            channels,
            min_rate: min,
            max_rate: max,
            sample,
        }
    }

    #[test]
    fn automatic_opens_the_default_config() {
        assert_eq!(negotiate(STEREO, &[], Layout::Auto, false), STEREO);
        let tv = Format {
            channels: 8,
            rate: 48000,
            sample: F32,
        };
        assert_eq!(negotiate(tv, &[], Layout::Auto, true), tv);
        let cd = Format {
            channels: 2,
            rate: 44100,
            sample: I16,
        };
        let r = [range(2, 44100, 44100, I16), range(2, 44100, 44100, F32)];
        assert_eq!(negotiate(cd, &r, Layout::Auto, false), cd);
    }

    #[test]
    fn a_layout_opens_only_where_the_device_has_its_channels() {
        let r = [range(2, 8000, 192000, F32), range(6, 48000, 48000, F32)];
        assert_eq!(negotiate(STEREO, &r, Layout::Surround51, false).channels, 6);
        assert_eq!(negotiate(STEREO, &r, Layout::Surround71, false).channels, 2);
        // A device that converts any count, such as WASAPI's shared mode.
        assert_eq!(negotiate(STEREO, &[], Layout::Surround71, true).channels, 8);
        assert_eq!(layouts(STEREO, &r, false), vec![2, 6]);
        assert_eq!(layouts(STEREO, &[], true), vec![2, 6, 8]);
    }

    #[test]
    fn the_sample_format_falls_back_to_one_that_the_output_writes() {
        let dsd = Format {
            channels: 2,
            rate: 48000,
            sample: DsdU8,
        };
        let r = [range(2, 48000, 48000, DsdU8), range(2, 48000, 48000, I24)];
        assert_eq!(negotiate(dsd, &r, Layout::Auto, false).sample, I24);
        let r = [range(2, 48000, 48000, DsdU8), range(2, 48000, 48000, F32)];
        assert_eq!(negotiate(dsd, &r, Layout::Auto, false).sample, F32);
        // At other channels the default format may be missing.
        let r = [range(2, 48000, 48000, I16), range(6, 48000, 48000, I32)];
        let i16s = Format {
            sample: I16,
            ..STEREO
        };
        assert_eq!(
            negotiate(i16s, &r, Layout::Surround51, false),
            Format {
                channels: 6,
                rate: 48000,
                sample: I32,
            }
        );
    }
}
