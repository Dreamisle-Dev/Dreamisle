use std::f32::consts::PI;
use std::sync::Arc;

use rustfft::{num_complex::Complex, Fft, FftPlanner};

pub const SPECTRUM_BARS: usize = 48;
const FFT_SIZE: usize = 2048;

/// Real-time audio spectrum analyzer computing 48 logarithmically spaced bars (30 Hz - 16 kHz)
/// with fast attack and smooth release for the Dreamisle waveform progress bar.
pub struct SpectrumAnalyzer {
    fft: Arc<dyn Fft<f32>>,
    window: Vec<f32>,
    ring: Vec<f32>,
    write_idx: usize,
    scratch: Vec<Complex<f32>>,
    bars: Vec<f32>,
    sample_rate: f32,
}

impl SpectrumAnalyzer {
    pub fn new(sample_rate: u32) -> Self {
        let mut planner = FftPlanner::<f32>::new();
        let fft = planner.plan_fft_forward(FFT_SIZE);
        let window: Vec<f32> = (0..FFT_SIZE)
            .map(|i| 0.5 * (1.0 - (2.0 * PI * i as f32 / (FFT_SIZE - 1) as f32).cos()))
            .collect();
        Self {
            fft,
            window,
            ring: vec![0.0; FFT_SIZE],
            write_idx: 0,
            scratch: vec![Complex::new(0.0, 0.0); FFT_SIZE],
            bars: vec![0.0; SPECTRUM_BARS],
            sample_rate: sample_rate.max(8000) as f32,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: u32) {
        self.sample_rate = sample_rate.max(8000) as f32;
    }

    pub fn reset(&mut self) {
        self.ring.fill(0.0);
        self.bars.fill(0.0);
    }

    /// Feed interleaved stereo samples.
    pub fn push_interleaved(&mut self, samples: &[f32]) {
        for chunk in samples.chunks_exact(2) {
            let mono = 0.5 * (chunk[0] + chunk[1]);
            self.ring[self.write_idx] = mono;
            self.write_idx = (self.write_idx + 1) & (FFT_SIZE - 1);
        }
    }

    /// Compute and return smoothed 48-bar spectrum in `[0.0, 1.0]`.
    pub fn compute_bars(&mut self, is_playing: bool) -> Vec<f32> {
        if !is_playing {
            for b in &mut self.bars {
                *b *= 0.78;
                if *b < 0.005 {
                    *b = 0.0;
                }
            }
            return self.bars.clone();
        }

        for i in 0..FFT_SIZE {
            let sample = self.ring[(self.write_idx + i) & (FFT_SIZE - 1)];
            self.scratch[i] = Complex::new(sample * self.window[i], 0.0);
        }
        self.fft.process(&mut self.scratch);

        let nyquist = self.sample_rate * 0.5;
        let min_freq = 32.0_f32;
        let max_freq = 15000.0_f32.min(nyquist * 0.95);
        let ratio = (max_freq / min_freq).powf(1.0 / SPECTRUM_BARS as f32);
        let half = FFT_SIZE / 2;

        for bar_idx in 0..SPECTRUM_BARS {
            let f_lo = min_freq * ratio.powi(bar_idx as i32);
            let f_hi = min_freq * ratio.powi((bar_idx + 1) as i32);
            let bin_lo = ((f_lo / nyquist) * half as f32).floor() as usize;
            let bin_hi = (((f_hi / nyquist) * half as f32).ceil() as usize)
                .max(bin_lo + 1)
                .min(half);

            let mut peak = 0.0_f32;
            for bin in bin_lo..bin_hi {
                let c = self.scratch[bin];
                let mag = (c.re * c.re + c.im * c.im).sqrt() / (FFT_SIZE as f32 * 0.35);
                if mag > peak {
                    peak = mag;
                }
            }

            // Perceptual dB scaling (-58 dB .. -4 dB -> 0.0 .. 1.0)
            let db = 20.0 * peak.max(1e-6).log10();
            let norm = ((db + 58.0) / 54.0).clamp(0.0, 1.0);
            // Gentle curve so mid-level dynamics look lively
            let shaped = norm.powf(1.15);

            // Fast attack, smooth release
            let prev = self.bars[bar_idx];
            self.bars[bar_idx] = if shaped > prev {
                prev * 0.25 + shaped * 0.75
            } else {
                prev * 0.76 + shaped * 0.24
            };
        }

        self.bars.clone()
    }
}
