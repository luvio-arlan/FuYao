use fuyaffi::{FUYA_ERR_EVENT, FUYA_ERR_INPUT, FUYA_OK, FuyaMotionSample, fuya_motion_range};

#[test]
fn motion_has_no_handle_or_side_effect() {
    let samples = [
        FuyaMotionSample {
            at: 0.,
            low: -1.,
            high: -1.,
        },
        FuyaMotionSample {
            at: 0.01,
            low: 0.,
            high: 0.,
        },
    ];
    // SAFETY: each non-null pointer is live for the indicated length.
    unsafe {
        let valid = fuya_motion_range(samples.as_ptr(), 2, 200., 0., 0., 0.02);
        assert_eq!(valid.status, FUYA_OK);
        assert!(valid.low <= 0. && valid.high >= 2.);
        assert!(valid.low > -1e-8 && valid.high < 2.000_000_01);
        let bad = fuya_motion_range(samples.as_ptr(), 2, 50., 0., 0., 0.02);
        assert_eq!(bad.status, FUYA_ERR_EVENT);
        assert!(bad.low > bad.high);
        for count in [0, 1, 33, usize::MAX] {
            let invalid = fuya_motion_range(std::ptr::null(), count, 0., 1., 0., 0.);
            assert_eq!(invalid.status, FUYA_ERR_INPUT);
            assert!(invalid.low > invalid.high);
        }
    }
}
