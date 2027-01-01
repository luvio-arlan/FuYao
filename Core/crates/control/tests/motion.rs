use fuyacontrol::motion::{Error, Interval, Sample, forecast};

fn sample(at: f64, center: f64, radius: f64) -> Sample {
    Sample {
        at,
        low: center - radius,
        high: center + radius,
    }
}

fn close(range: Interval, lo: f64, hi: f64, tolerance: f64) {
    assert!(
        range.low <= lo + 1e-10 && lo - range.low <= tolerance,
        "{range:?} vs {lo}"
    );
    assert!(
        range.high >= hi - 1e-10 && range.high - hi <= tolerance,
        "{range:?} vs {hi}"
    );
}

#[test]
fn extreme_turn_forces_a_terminal_velocity_the_last_two_samples_miss() -> Result<(), Error> {
    // In each 20ms leg the velocity can change by 500 pt/s.
    // A displacement of 0 followed by 10 forces v = -250, 250, 750.
    // The unconditioned secant interval would be [10, 30].
    for sign in [1., -1.] {
        let mut obs = vec![
            sample(0., 0., 0.),
            sample(0.02, 0., 0.),
            sample(0.04, sign * 10., 0.),
        ];
        let span = forecast(&obs, 1_000., 25_000., 0.02, 0.02)?;
        close(span, sign * 25. - 5., sign * 25. + 5., 1e-5);
        obs.push(sample(0.06, sign * 15., 0.));
        assert_eq!(
            forecast(&obs, 1_000., 25_000., 0., 0.),
            Err(Error::Inconsistent)
        );
    }
    Ok(())
}

#[test]
fn identical_histories_can_require_disjoint_targets() -> Result<(), Error> {
    let obs = [0., 0.04, 0.08, 0.10].map(|t| sample(t, 500. * t - 50., 0.));
    let span = forecast(&obs, 1_000., 8_000., 0.04, 0.04)?;
    assert!(span.low <= 13.6 && span.high >= 26.4);
    assert!(span.high - span.low > 10.);
    close(forecast(&obs, 1_000., 0., 0.04, 0.04)?, 20., 20., 1e-10);
    Ok(())
}

#[test]
fn interval_observations_and_latency_are_both_adversarial() -> Result<(), Error> {
    let obs = [sample(1., -50., 0.5), sample(1.1, -30., 0.5)];
    close(forecast(&obs, 1_000., 0., 0.01, 0.04)?, -28.6, -21.1, 1e-10);
    // A speed ceiling applies at observation times. A trajectory can
    // accelerate and brake between two samples with zero terminal speed.
    let stopped = [sample(1., 0., 0.), sample(1.1, 0., 20.)];
    close(forecast(&stopped, 0., 2_000., 0., 0.)?, -5., 5., 1e-9);
    close(forecast(&stopped, 0., 2_000., 0., 0.1)?, -15., 15., 1e-9);
    Ok(())
}

#[test]
fn malformed_and_impossible_are_distinct() {
    let good = [sample(10., 0., 0.), sample(10.1, 50., 0.)];
    assert_eq!(forecast(&good, 1., 100., 0., 0.), Err(Error::Inconsistent));
    assert_eq!(forecast(&[], 1., 1., 0., 0.), Err(Error::Invalid));
    assert_eq!(
        forecast(&[good[0]; 33], 1., 1., 0., 0.),
        Err(Error::Invalid)
    );
    for bad in [
        good[0],
        sample(11., 0., -1.),
        sample(13., 0., 0.),
        sample(10.2, f64::NAN, 0.),
        sample(10.1, 0., f64::INFINITY),
        sample(10.000_000_1, 1., 0.),
    ] {
        assert_eq!(
            forecast(&[good[0], bad], 1., 1., 0., 0.),
            Err(Error::Invalid)
        );
    }
    for (speed, accel, early, late) in [
        (-1., 1., 0., 0.),
        (1., -1., 0., 0.),
        (1., 1., 0.01, 0.),
        (1., 1., -0.01, 0.),
        (1., f64::NAN, 0., 0.),
        (1., 1., 0., f64::INFINITY),
        (1., 1., 0., 1.1),
    ] {
        assert_eq!(
            forecast(&good, speed, accel, early, late),
            Err(Error::Invalid)
        );
    }
}

#[test]
fn all_ternary_accelerations_with_turns_between_observations() -> Result<(), Error> {
    // All lengths and times are dyadic. This independent integrator uses
    // exact integer ticks (1/128 s) and positions (1/256 pt). No tolerance.
    for mut code in 0..3_u32.pow(10) {
        let mut obs = [sample(0., 0., 0.); 5];
        let mut v: f64 = -3.;
        let mut speed = v.abs();
        let mut p = 0.;
        for (index, count) in [1, 3, 2, 2].into_iter().enumerate() {
            for _ in 0..count {
                let a = f64::from(code % 3) - 1.;
                code /= 3;
                p += 2. * v + a;
                v += a;
            }
            speed = speed.max(v.abs());
            let tick = [1., 4., 6., 8.][index];
            let error = [0., -0.5, 0.25, 0.][index];
            obs[index + 1] = sample(tick / 128., (p + error) / 256., error.abs() / 256.);
        }
        let projected = forecast(&obs, speed, 128., 0., 2. / 128.)?;
        for _ in 0..2 {
            let a = f64::from(code % 3) - 1.;
            code /= 3;
            p += 2. * v + a;
            v += a;
            assert!((projected.low..=projected.high).contains(&(p / 256.)));
        }
    }
    Ok(())
}
