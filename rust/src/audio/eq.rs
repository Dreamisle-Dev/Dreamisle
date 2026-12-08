use std::f64::consts::{PI, SQRT_2};

use crate::models::{EqPresetInfo, EqState};

pub const EQ_BANDS: [f64; 10] = [
    31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];
pub const EQ_GAIN_LIMIT: f64 = 12.0;
pub const EQ_GAIN_STEP: f64 = 0.5;
pub const EQ_BAND_Q: f64 = 1.41;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FilterKind {
    LowShelf,
    Peaking,
    HighShelf,
}

#[derive(Debug, Clone, Copy)]
pub struct BandSpec {
    pub display_freq: f64,
    pub kind: FilterKind,
    pub filter_freq: f64,
    pub q: f64,
}

/// Exact acoustic topology ported from Dreamisle-electron's `src/shared/equalizer.js`.
pub const EQ_BAND_SPECS: [BandSpec; 10] = [
    BandSpec { display_freq: 31.0, kind: FilterKind::LowShelf, filter_freq: 48.0, q: 0.707 },
    BandSpec { display_freq: 62.0, kind: FilterKind::Peaking, filter_freq: 62.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 125.0, kind: FilterKind::Peaking, filter_freq: 125.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 250.0, kind: FilterKind::Peaking, filter_freq: 250.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 500.0, kind: FilterKind::Peaking, filter_freq: 500.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 1000.0, kind: FilterKind::Peaking, filter_freq: 1000.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 2000.0, kind: FilterKind::Peaking, filter_freq: 2000.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 4000.0, kind: FilterKind::Peaking, filter_freq: 4000.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 8000.0, kind: FilterKind::Peaking, filter_freq: 8000.0, q: EQ_BAND_Q },
    BandSpec { display_freq: 16000.0, kind: FilterKind::HighShelf, filter_freq: 10000.0, q: 0.707 },
];

pub const FLAT_GAINS: [f64; 10] = [0.0; 10];

pub fn eq_presets() -> Vec<EqPresetInfo> {
    vec![
        EqPresetInfo { id: "clear".into(), gains: vec![-2.0, -1.5, -1.5, -3.5, -2.5, 0.0, 2.5, 4.0, 5.0, 6.0] },
        EqPresetInfo { id: "hifi".into(), gains: vec![2.5, 2.0, 0.5, -1.0, -1.0, 0.0, 1.0, 2.0, 2.5, 3.0] },
        EqPresetInfo { id: "vocal".into(), gains: vec![-3.5, -2.5, -1.5, 0.0, 3.0, 5.0, 4.5, 2.5, 0.0, -1.0] },
        EqPresetInfo { id: "pop".into(), gains: vec![1.5, 3.0, 2.0, 0.0, -1.0, 1.5, 3.0, 2.5, 1.5, 1.0] },
        EqPresetInfo { id: "acg".into(), gains: vec![-2.0, -1.0, 0.0, -1.5, 0.0, 2.0, 4.5, 4.0, 4.5, 5.5] },
        EqPresetInfo { id: "rock".into(), gains: vec![4.5, 5.0, 2.0, -1.5, -3.0, -0.5, 2.0, 4.0, 5.5, 4.0] },
        EqPresetInfo { id: "acoustic".into(), gains: vec![-1.5, 1.0, 3.0, 2.0, -1.0, 1.0, 2.5, 3.5, 2.5, 1.5] },
        EqPresetInfo { id: "classical".into(), gains: vec![2.0, 1.5, 0.5, 0.0, -0.5, -1.0, -1.0, 1.5, 3.5, 5.0] },
        EqPresetInfo { id: "electronic".into(), gains: vec![6.5, 6.0, 2.5, -2.0, -3.5, -1.5, 1.0, 3.0, 5.0, 6.0] },
        EqPresetInfo { id: "bass".into(), gains: vec![7.5, 7.0, 4.5, 1.5, -1.5, -2.0, -1.5, -1.0, 0.0, -0.5] },
        EqPresetInfo { id: "jazz".into(), gains: vec![2.0, 3.5, 3.0, 1.5, -1.0, 0.0, 1.5, 0.5, 2.5, 3.0] },
        EqPresetInfo { id: "night".into(), gains: vec![4.5, 3.5, 2.0, 0.5, -0.5, -1.5, -3.0, -4.5, -5.0, -4.5] },
    ]
}

pub fn sanitize_gain(value: f64) -> f64 {
    if !value.is_finite() {
        return 0.0;
    }
    let clamped = value.clamp(-EQ_GAIN_LIMIT, EQ_GAIN_LIMIT);
    let stepped = (clamped / EQ_GAIN_STEP).round() * EQ_GAIN_STEP;
    if stepped == 0.0 { 0.0 } else { stepped }
}

pub fn normalize_gains(raw: &[f64]) -> [f64; 10] {
    let mut out = FLAT_GAINS;
    for (i, slot) in out.iter_mut().enumerate() {
        if let Some(&v) = raw.get(i) {
            *slot = sanitize_gain(v);
        }
    }
    out
}

#[derive(Debug, Clone, Copy)]
struct BiquadCoeffs {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
}

impl Default for BiquadCoeffs {
    fn default() -> Self {
        Self { b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0 }
    }
}

fn calc_coeffs(spec: BandSpec, gain_db: f64, sample_rate: f64) -> BiquadCoeffs {
    if gain_db.abs() < 1e-6 || sample_rate <= 0.0 {
        return BiquadCoeffs::default();
    }
    let freq = spec.filter_freq.min(sample_rate * 0.45);
    let a = 10.0_f64.powf(gain_db / 40.0);
    let w0 = 2.0 * PI * freq / sample_rate;
    let cosw0 = w0.cos();
    let sinw0 = w0.sin();

    let (b0, b1, b2, a0, a1, a2) = match spec.kind {
        FilterKind::Peaking => {
            let alpha = sinw0 / (2.0 * spec.q);
            (
                1.0 + alpha * a,
                -2.0 * cosw0,
                1.0 - alpha * a,
                1.0 + alpha / a,
                -2.0 * cosw0,
                1.0 - alpha / a,
            )
        }
        FilterKind::LowShelf => {
            let alpha = (sinw0 / 2.0) * SQRT_2;
            let sq = 2.0 * a.sqrt() * alpha;
            (
                a * ((a + 1.0) - (a - 1.0) * cosw0 + sq),
                2.0 * a * ((a - 1.0) - (a + 1.0) * cosw0),
                a * ((a + 1.0) - (a - 1.0) * cosw0 - sq),
                (a + 1.0) + (a - 1.0) * cosw0 + sq,
                -2.0 * ((a - 1.0) + (a + 1.0) * cosw0),
                (a + 1.0) + (a - 1.0) * cosw0 - sq,
            )
        }
        FilterKind::HighShelf => {
            let alpha = (sinw0 / 2.0) * SQRT_2;
            let sq = 2.0 * a.sqrt() * alpha;
            (
                a * ((a + 1.0) + (a - 1.0) * cosw0 + sq),
                -2.0 * a * ((a - 1.0) + (a + 1.0) * cosw0),
                a * ((a + 1.0) + (a - 1.0) * cosw0 - sq),
                (a + 1.0) - (a - 1.0) * cosw0 + sq,
                2.0 * ((a - 1.0) - (a + 1.0) * cosw0),
                (a + 1.0) - (a - 1.0) * cosw0 - sq,
            )
        }
    };

    BiquadCoeffs {
        b0: b0 / a0,
        b1: b1 / a0,
        b2: b2 / a0,
        a1: a1 / a0,
        a2: a2 / a0,
    }
}

fn single_biquad_mag_db(spec: BandSpec, gain_db: f64, f: f64, sample_rate: f64) -> f64 {
    if gain_db.abs() < 1e-6 {
        return 0.0;
    }
    let c = calc_coeffs(spec, gain_db, sample_rate);
    let w = 2.0 * PI * f / sample_rate;
    let cos1 = w.cos();
    let sin1 = w.sin();
    let cos2 = (2.0 * w).cos();
    let sin2 = (2.0 * w).sin();
    let nr = c.b0 + c.b1 * cos1 + c.b2 * cos2;
    let ni = -(c.b1 * sin1 + c.b2 * sin2);
    let dr = 1.0 + c.a1 * cos1 + c.a2 * cos2;
    let di = -(c.a1 * sin1 + c.a2 * sin2);
    10.0 * ((nr * nr + ni * ni) / (dr * dr + di * di).max(1e-18)).log10()
}

pub fn evaluate_eq_response_db(gains: &[f64; 10], f: f64, sample_rate: f64) -> f64 {
    EQ_BAND_SPECS
        .iter()
        .enumerate()
        .map(|(i, &spec)| single_biquad_mag_db(spec, gains[i], f, sample_rate))
        .sum()
}

const PREAMP_PROBE_FREQS: [f64; 19] = [
    28.0, 42.0, 62.0, 90.0, 125.0, 180.0, 250.0, 360.0, 500.0, 720.0, 1000.0, 1450.0, 2000.0,
    2900.0, 4000.0, 5800.0, 8000.0, 11500.0, 16000.0,
];

/// Exact 45% headroom loudness-compensated auto preamp from Dreamisle-electron.
pub fn compute_preamp_db(gains: &[f64; 10]) -> f64 {
    if gains.iter().all(|&g| g <= 0.0) {
        return 0.0;
    }
    let mut effective_peak = 0.0_f64;
    for &f in &PREAMP_PROBE_FREQS {
        let mut mag = evaluate_eq_response_db(gains, f, 48000.0);
        if f >= 10000.0 {
            mag -= 1.5;
        }
        if mag > effective_peak {
            effective_peak = mag;
        }
    }
    if effective_peak <= 0.5 {
        return 0.0;
    }
    let compensated = effective_peak * 0.45;
    let rounded = (compensated / EQ_GAIN_STEP).round() * EQ_GAIN_STEP;
    -(rounded.min(EQ_GAIN_LIMIT))
}

pub fn match_preset_id(gains: &[f64; 10]) -> String {
    if gains.iter().all(|&g| g.abs() < 1e-6) {
        return "flat".to_string();
    }
    for preset in eq_presets() {
        if preset.gains.len() == 10
            && preset
                .gains
                .iter()
                .enumerate()
                .all(|(i, &g)| (g - gains[i]).abs() < 1e-6)
        {
            return preset.id;
        }
    }
    "custom".to_string()
}

pub fn build_eq_state(enabled: bool, raw_gains: &[f64]) -> EqState {
    let gains = normalize_gains(raw_gains);
    let effective = if enabled { gains } else { FLAT_GAINS };
    EqState {
        enabled,
        gains: gains.to_vec(),
        preset_id: match_preset_id(&gains),
        preamp_db: compute_preamp_db(&effective),
    }
}

#[derive(Debug, Clone, Copy, Default)]
struct StereoBiquad {
    coeffs: BiquadCoeffs,
    // Transposed Direct Form II state for left & right channels
    z1_l: f64,
    z2_l: f64,
    z1_r: f64,
    z2_r: f64,
}

impl StereoBiquad {
    #[inline]
    fn process(&mut self, l: f64, r: f64) -> (f64, f64) {
        let c = self.coeffs;
        let out_l = c.b0 * l + self.z1_l;
        self.z1_l = c.b1 * l - c.a1 * out_l + self.z2_l;
        self.z2_l = c.b2 * l - c.a2 * out_l;

        let out_r = c.b0 * r + self.z1_r;
        self.z1_r = c.b1 * r - c.a1 * out_r + self.z2_r;
        self.z2_r = c.b2 * r - c.a2 * out_r;

        (out_l, out_r)
    }

    fn reset(&mut self) {
        self.z1_l = 0.0;
        self.z2_l = 0.0;
        self.z1_r = 0.0;
        self.z2_r = 0.0;
    }
}

/// Real-time 10-band stereo EQ + auto preamp + transparent soft limiter (-1 dBFS).
pub struct StereoEqualizer {
    sample_rate: f64,
    enabled: bool,
    target_gains: [f64; 10],
    current_gains: [f64; 10],
    target_preamp: f64,
    current_preamp: f64,
    filters: [StereoBiquad; 10],
    // Smooth soft-limiter envelope
    limiter_env: f64,
}

impl StereoEqualizer {
    pub fn new(sample_rate: u32) -> Self {
        Self {
            sample_rate: sample_rate.max(8000) as f64,
            enabled: false,
            target_gains: FLAT_GAINS,
            current_gains: FLAT_GAINS,
            target_preamp: 1.0,
            current_preamp: 1.0,
            filters: [StereoBiquad::default(); 10],
            limiter_env: 1.0,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: u32) {
        let sr = sample_rate.max(8000) as f64;
        if (sr - self.sample_rate).abs() > 1.0 {
            self.sample_rate = sr;
            for f in &mut self.filters {
                f.reset();
            }
            self.recompute_all_coeffs();
        }
    }

    pub fn update_params(&mut self, enabled: bool, gains: [f64; 10]) {
        self.enabled = enabled;
        self.target_gains = if enabled { gains } else { FLAT_GAINS };
        let preamp_db = compute_preamp_db(&self.target_gains);
        self.target_preamp = 10.0_f64.powf(preamp_db / 20.0);
    }

    pub fn reset(&mut self) {
        for f in &mut self.filters {
            f.reset();
        }
        self.limiter_env = 1.0;
    }

    fn recompute_all_coeffs(&mut self) {
        for i in 0..10 {
            self.filters[i].coeffs = calc_coeffs(EQ_BAND_SPECS[i], self.current_gains[i], self.sample_rate);
        }
    }

    /// Process interleaved stereo buffer in-place.
    pub fn process_interleaved(&mut self, samples: &mut [f32]) {
        let frames = samples.len() / 2;
        if frames == 0 {
            return;
        }

        // Smooth ramp towards target gains per block (~5-15ms) to eliminate zipper noise / clicks.
        let alpha = (1.0 - (-((frames as f64) / (self.sample_rate * 0.015))).exp()).clamp(0.05, 1.0);
        let mut any_active = self.enabled;
        for i in 0..10 {
            let diff = self.target_gains[i] - self.current_gains[i];
            if diff.abs() > 1e-4 {
                self.current_gains[i] += diff * alpha;
                self.filters[i].coeffs =
                    calc_coeffs(EQ_BAND_SPECS[i], self.current_gains[i], self.sample_rate);
                any_active = true;
            } else if (self.current_gains[i] - self.target_gains[i]).abs() > 0.0 {
                self.current_gains[i] = self.target_gains[i];
                self.filters[i].coeffs =
                    calc_coeffs(EQ_BAND_SPECS[i], self.current_gains[i], self.sample_rate);
            }
            if self.current_gains[i].abs() > 1e-4 {
                any_active = true;
            }
        }

        let preamp_diff = self.target_preamp - self.current_preamp;
        if preamp_diff.abs() > 1e-5 {
            self.current_preamp += preamp_diff * alpha;
            any_active = true;
        } else {
            self.current_preamp = self.target_preamp;
        }

        if !any_active {
            // Transparent bypass
            return;
        }

        let threshold = 0.89125; // -1 dBFS
        let attack = (-1.0 / (self.sample_rate * 0.003)).exp();
        let release = (-1.0 / (self.sample_rate * 0.12)).exp();

        for chunk in samples.chunks_exact_mut(2) {
            let mut l = chunk[0] as f64;
            let mut r = chunk[1] as f64;

            for f in &mut self.filters {
                let (nl, nr) = f.process(l, r);
                l = nl;
                r = nr;
            }

            l *= self.current_preamp;
            r *= self.current_preamp;

            // Transparent soft limiter at -1 dBFS when EQ is active
            let peak = l.abs().max(r.abs());
            let target_gain = if peak > threshold {
                // Soft knee compression ratio ~12:1
                let over = peak / threshold;
                let compressed = threshold * over.powf(1.0 / 12.0);
                (compressed / peak).min(1.0)
            } else {
                1.0
            };

            if target_gain < self.limiter_env {
                self.limiter_env = attack * self.limiter_env + (1.0 - attack) * target_gain;
            } else {
                self.limiter_env = release * self.limiter_env + (1.0 - release) * target_gain;
            }

            chunk[0] = (l * self.limiter_env).clamp(-1.0, 1.0) as f32;
            chunk[1] = (r * self.limiter_env).clamp(-1.0, 1.0) as f32;
        }
    }
}
