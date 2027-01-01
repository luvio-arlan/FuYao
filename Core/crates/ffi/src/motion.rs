use crate::{FUYA_ERR_EVENT, FUYA_ERR_INPUT, FUYA_ERR_INTERNAL, FUYA_OK};
pub use fuyacontrol::motion::Sample as FuyaMotionSample;
use fuyacontrol::motion::{Error, MAX_SAMPLES, forecast};

#[repr(C)]
pub struct FuyaMotionRange {
    pub low: f64,
    pub high: f64,
    pub status: i32,
}

/// Read-only, bounded work, no handles retained.
///
/// # Safety
/// A non-null pointer for a supported count must refer to `count` contiguous,
/// initialized, aligned samples readable for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn fuya_motion_range(
    ptr: *const FuyaMotionSample,
    count: usize,
    speed: f64,
    acceleration: f64,
    early: f64,
    late: f64,
) -> FuyaMotionRange {
    let error = |status| FuyaMotionRange {
        low: 1.,
        high: 0.,
        status,
    };
    if ptr.is_null() || !ptr.is_aligned() || !(1..=MAX_SAMPLES).contains(&count) {
        return error(FUYA_ERR_INPUT);
    }
    // SAFETY: the caller supplies live samples and the count was bounded above.
    let samples = unsafe { std::slice::from_raw_parts(ptr, count) };
    match std::panic::catch_unwind(|| forecast(samples, speed, acceleration, early, late)) {
        Ok(Ok(range)) => FuyaMotionRange {
            low: range.low,
            high: range.high,
            status: FUYA_OK,
        },
        Ok(Err(Error::Invalid)) => error(FUYA_ERR_INPUT),
        Ok(Err(Error::Inconsistent)) => error(FUYA_ERR_EVENT),
        Err(_) => error(FUYA_ERR_INTERNAL),
    }
}
