//! Entry times as zip's date and time in UTC, in steps of two seconds.

use time::{OffsetDateTime, PrimitiveDateTime};
use zip::DateTime;

/// Seconds since 1970 of a zip time read as UTC.
pub fn to_unix(t: DateTime) -> i64 {
    PrimitiveDateTime::try_from(t).map_or(0, |p| p.assume_utc().unix_timestamp())
}

/// The zip time of seconds since 1970 in UTC. Times before 1980 or after 2107
/// take zip's bounds.
pub fn from_unix(secs: i64) -> DateTime {
    let Ok(t) = OffsetDateTime::from_unix_timestamp(secs) else {
        return DateTime::default();
    };
    DateTime::try_from(PrimitiveDateTime::new(t.date(), t.time())).unwrap_or_else(|_| {
        if t.year() < 1980 {
            DateTime::default()
        } else {
            DateTime::from_date_and_time(2107, 12, 31, 23, 59, 58).unwrap_or_default()
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_in_two_second_steps() {
        let t = 1_764_676_801;
        assert_eq!(to_unix(from_unix(t)), t - 1);
        assert_eq!(to_unix(from_unix(t + 1)), t + 1);
        assert_eq!(to_unix(from_unix(0)), 315_532_800);
    }
}
