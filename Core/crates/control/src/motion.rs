//! One-axis, bounded-acceleration reachability for an *already identified*
//! object. No pointer control, identity inference or execution authority.
//! See Docs/FUYAO.md §6.6 for the argument behind the prefix constraints.

pub const MAX_SAMPLES: usize = 32;

/// Monotonic seconds and an interval of possible positions in screen points.
#[derive(Clone, Copy, Debug)]
#[repr(C)]
pub struct Sample {
    pub at: f64,
    pub low: f64,
    pub high: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Interval {
    pub low: f64,
    pub high: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Inconsistent,
}

/// Maximum position and velocity are jointly attainable. Reflect both
/// coordinates through zero to use the same calculation for the lower side.
#[derive(Clone, Copy, Default)]
struct Corner {
    p: f64,
    v: f64,
}

#[derive(Clone, Copy, Default)]
struct Prefix {
    at: f64,
    upper: Corner,
    reflected: Corner,
}

struct Leg {
    dt: f64,
    change: f64,
}

impl Leg {
    fn new(dt: f64, acceleration: f64) -> Self {
        let change = if acceleration == 0. {
            0.
        } else {
            (acceleration * dt.next_up()).next_up()
        };
        Self { dt, change }
    }

    /// Invert the maximum possible mean speed given each endpoint speed.
    /// Round the required displacement and the resulting constraint down.
    fn required(&self, from: Corner, minimum: f64) -> Result<f64, Error> {
        let delta = (minimum - from.p).next_down();
        let dt = if delta < 0. {
            self.dt.next_down()
        } else {
            self.dt.next_up()
        };
        let mean = (delta / dt).next_down();
        let r = self.change;
        let gap = ((from.v - mean).next_up() + 0.5 * r).next_up();
        if gap < 0. {
            return Err(Error::Inconsistent);
        }
        let linear = (mean - 0.5 * r).next_down();
        if gap >= r {
            return Ok(linear);
        }
        let root = (r * gap).next_up().sqrt().next_up();
        Ok(linear.max(((from.v + r).next_down() - 2. * root).next_down()))
    }

    /// Integrate the smaller of two velocity ramps, one forward from the
    /// initial ceiling and one backward from the terminal ceiling.
    fn advance(&self, from: Corner, v: f64, ceiling: f64) -> Corner {
        let r = self.change;
        let mut mean = (from.v.min(v) + 0.5 * r).next_up();
        let overlap = (r - (from.v - v).abs().next_up()).next_down();
        if overlap > 0. {
            let loss = ((overlap * overlap).next_down() / (4. * r)).next_down();
            mean = (mean - loss).next_up();
        }
        let dt = if mean < 0. {
            self.dt.next_down()
        } else {
            self.dt.next_up()
        };
        let p = (from.p + (mean * dt).next_up()).next_up();
        Corner {
            p: p.min(ceiling),
            v,
        }
    }
}

impl Corner {
    // A convex quadratic has its maximum at an endpoint of the latency window.
    fn projected(self, acceleration: f64, early: f64, late: f64) -> f64 {
        let at = |h: f64| {
            let mean = (self.v + (acceleration * h).next_up() * 0.5).next_up();
            (self.p + (mean * h).next_up()).next_up()
        };
        at(early).max(at(late))
    }
}

impl Prefix {
    fn extend(
        history: &[Self],
        sample: Sample,
        speed: f64,
        acceleration: f64,
    ) -> Result<Self, Error> {
        let at = sample.at;
        let Some(last) = history.last() else {
            return Ok(Self {
                at,
                upper: Corner {
                    p: sample.high,
                    v: speed,
                },
                reflected: Corner {
                    p: -sample.low,
                    v: speed,
                },
            });
        };
        let leg = Leg::new(at - last.at, acceleration);
        let mut high = speed.min((last.upper.v + leg.change).next_up());
        let mut neg_low = speed.min((last.reflected.v + leg.change).next_up());
        for prior in history {
            let span = Leg::new(at - prior.at, acceleration);
            high = high.min(-span.required(prior.reflected, -sample.high)?);
            neg_low = neg_low.min(-span.required(prior.upper, sample.low)?);
            if high < -neg_low {
                return Err(Error::Inconsistent);
            }
        }
        let upper = leg.advance(last.upper, high, sample.high);
        let reflected = leg.advance(last.reflected, neg_low, -sample.low);
        if upper.p < -reflected.p {
            return Err(Error::Inconsistent);
        }
        Ok(Self {
            at,
            upper,
            reflected,
        })
    }
}

/// Cover every possible center from `early` to `late` seconds after the
/// last sample. Speed is bounded at sample instants only. Acceleration is
/// bounded at all times and may change direction inside any interval.
/// A nonempty result is conditional on these assumptions, never a receipt.
pub fn forecast(
    samples: &[Sample],
    speed: f64,
    acceleration: f64,
    early: f64,
    late: f64,
) -> Result<Interval, Error> {
    let Some(first) = samples.first() else {
        return Err(Error::Invalid);
    };
    if samples.len() > MAX_SAMPLES
        || !(0.0..=100_000.).contains(&speed)
        || !(acceleration == 0. || (1e-8..=1e7).contains(&acceleration))
        || !(0.0..=1.).contains(&early)
        || !(early..=1.).contains(&late)
        || samples.iter().any(|s| {
            !(0.0..=1e9).contains(&s.at)
                || s.at - first.at > 2.
                || !(-1e7..=1e7).contains(&s.low)
                || !(s.low..=1e7).contains(&s.high)
        })
        || samples.windows(2).any(|w| w[1].at - w[0].at < 1e-6)
    {
        return Err(Error::Invalid);
    }
    let mut history = [Prefix::default(); MAX_SAMPLES];
    let mut current = Prefix::default();
    for (i, sample) in samples.iter().enumerate() {
        current = Prefix::extend(&history[..i], *sample, speed, acceleration)?;
        history[i] = current;
    }
    Ok(Interval {
        low: -current.reflected.projected(acceleration, early, late),
        high: current.upper.projected(acceleration, early, late),
    })
}
