use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender, TryRecvError};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use anyhow::{anyhow, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, Stream, StreamConfig};
use parking_lot::Mutex;
use symphonia::core::audio::{AudioBufferRef, SampleBuffer};
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::{FormatOptions, SeekMode, SeekTo};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;
use symphonia::core::units::Time;

use crate::audio::eq::{StereoEqualizer, FLAT_GAINS};
use crate::audio::fft::SpectrumAnalyzer;
use crate::audio::ringbuf::SpscRingBuffer;

#[derive(Debug, Clone)]
pub enum AudioEvent {
    Loaded {
        generation: u64,
        duration_ms: u64,
        is_playing: bool,
    },
    Seeked {
        generation: u64,
        position_ms: u64,
    },
    TrackEnded {
        generation: u64,
    },
    Error {
        generation: u64,
        message: String,
    },
}

#[derive(Debug)]
enum DecodeCmd {
    Load {
        path: PathBuf,
        generation: u64,
        start_ms: u64,
        auto_play: bool,
    },
    Seek {
        position_ms: u64,
        generation: u64,
    },
    Stop {
        generation: u64,
    },
}

struct SharedAudio {
    generation: AtomicU64,
    loaded_generation: AtomicU64,
    seek_epoch: AtomicU64,
    playing: AtomicBool,
    volume_bits: AtomicU32,
    muted: AtomicBool,
    out_sample_rate: AtomicU32,
    output_latency_ms: AtomicU32,
    seek_base_ms: AtomicU64,
    played_frames: AtomicU64,
    duration_ms: AtomicU64,
    flush_requested: AtomicBool,
    decoder_eof: AtomicBool,
    eof_notified_gen: AtomicU64,
    eq_version: AtomicU64,
    eq_params: Mutex<(bool, [f64; 10])>,
}

/// Generation-stamped, race-free Rust audio engine.
/// - Single decode thread handles Symphonia demuxing/decoding/resampling.
/// - Lock-free SPSC ring buffer feeds the real-time cpal audio callback.
/// - Real-time 10-band Biquad EQ + soft limiter runs inside the audio callback.
/// - Separate FFT ring buffer feeds the spectrum analyzer without blocking audio.
pub struct AudioEngine {
    shared: Arc<SharedAudio>,
    decode_tx: Sender<DecodeCmd>,
    fft_ring: Arc<SpscRingBuffer>,
    fft_analyzer: Mutex<SpectrumAnalyzer>,
    // Keep cpal stream alive for the lifetime of AudioEngine (kept on a dedicated thread so AudioEngine is Send+Sync)
    _output_guard: Arc<Mutex<Option<thread::JoinHandle<()>>>>,
}

unsafe impl Send for AudioEngine {}
unsafe impl Sync for AudioEngine {}

impl AudioEngine {
    pub fn new(event_tx: tokio::sync::mpsc::UnboundedSender<AudioEvent>) -> Self {
        let pcm_ring = SpscRingBuffer::new(48000 * 2 * 2); // ~2 seconds stereo @ 48kHz
        let fft_ring = SpscRingBuffer::new(16384);

        let shared = Arc::new(SharedAudio {
            generation: AtomicU64::new(0),
            loaded_generation: AtomicU64::new(0),
            seek_epoch: AtomicU64::new(0),
            playing: AtomicBool::new(false),
            volume_bits: AtomicU32::new(0.75_f32.to_bits()),
            muted: AtomicBool::new(false),
            out_sample_rate: AtomicU32::new(48000),
            output_latency_ms: AtomicU32::new(40),
            seek_base_ms: AtomicU64::new(0),
            played_frames: AtomicU64::new(0),
            duration_ms: AtomicU64::new(0),
            flush_requested: AtomicBool::new(false),
            decoder_eof: AtomicBool::new(false),
            eof_notified_gen: AtomicU64::new(0),
            eq_version: AtomicU64::new(0),
            eq_params: Mutex::new((false, FLAT_GAINS)),
        });

        let (sr_tx, sr_rx) = mpsc::channel::<u32>();

        // Start cpal output stream on a dedicated thread so Stream (!Send on some platforms) stays pinned.
        let out_shared = Arc::clone(&shared);
        let out_pcm = Arc::clone(&pcm_ring);
        let out_fft = Arc::clone(&fft_ring);
        let out_events = event_tx.clone();
        let output_handle = thread::Builder::new()
            .name("dreamisle-audio-out".into())
            .spawn(move || {
                let fallback_sr = sr_tx.clone();
                let res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    run_audio_output_thread(out_shared, out_pcm, out_fft, out_events, sr_tx);
                }));
                if res.is_err() {
                    log::error!("audio output thread panicked; falling back gracefully");
                    let _ = fallback_sr.send(48000);
                }
            })
            .ok();

        let detected_sr = sr_rx
            .recv_timeout(Duration::from_secs(2))
            .unwrap_or(48000)
            .max(8000);
        shared.out_sample_rate.store(detected_sr, Ordering::Release);

        // Start decode thread
        let (decode_tx, decode_rx) = mpsc::channel::<DecodeCmd>();
        let dec_shared = Arc::clone(&shared);
        let dec_pcm = Arc::clone(&pcm_ring);
        let _ = thread::Builder::new()
            .name("dreamisle-decoder".into())
            .spawn(move || {
                run_decode_thread(dec_shared, dec_pcm, decode_rx, event_tx);
            });

        Self {
            shared,
            decode_tx,
            fft_ring,
            fft_analyzer: Mutex::new(SpectrumAnalyzer::new(detected_sr)),
            _output_guard: Arc::new(Mutex::new(output_handle)),
        }
    }

    pub fn load_file(&self, path: PathBuf, generation: u64, start_ms: u64, auto_play: bool) {
        self.shared.generation.store(generation, Ordering::Release);
        self.shared.loaded_generation.store(0, Ordering::Release);
        self.shared.seek_epoch.fetch_add(1, Ordering::AcqRel);
        self.shared.playing.store(false, Ordering::Release);
        self.shared.decoder_eof.store(false, Ordering::Release);
        self.shared.seek_base_ms.store(start_ms, Ordering::Release);
        self.shared.played_frames.store(0, Ordering::Release);
        self.shared.flush_requested.store(true, Ordering::Release);
        let _ = self.decode_tx.send(DecodeCmd::Load {
            path,
            generation,
            start_ms,
            auto_play,
        });
    }

    pub fn has_loaded_track(&self, generation: u64) -> bool {
        generation > 0 && self.shared.loaded_generation.load(Ordering::Acquire) == generation
    }

    pub fn set_playing(&self, playing: bool) {
        self.shared.playing.store(playing, Ordering::Release);
    }

    pub fn is_playing(&self) -> bool {
        self.shared.playing.load(Ordering::Acquire)
    }

    pub fn seek(&self, position_ms: u64, generation: u64) {
        if self.shared.generation.load(Ordering::Acquire) != generation {
            return;
        }
        let dur = self.shared.duration_ms.load(Ordering::Acquire);
        let clamped = if dur > 0 { position_ms.min(dur) } else { position_ms };
        self.shared.seek_epoch.fetch_add(1, Ordering::AcqRel);
        self.shared.seek_base_ms.store(clamped, Ordering::Release);
        self.shared.played_frames.store(0, Ordering::Release);
        self.shared.decoder_eof.store(false, Ordering::Release);
        self.shared.flush_requested.store(true, Ordering::Release);
        let _ = self.decode_tx.send(DecodeCmd::Seek {
            position_ms: clamped,
            generation,
        });
    }

    pub fn stop(&self, generation: u64) {
        self.shared.generation.store(generation, Ordering::Release);
        self.shared.loaded_generation.store(0, Ordering::Release);
        self.shared.seek_epoch.fetch_add(1, Ordering::AcqRel);
        self.shared.playing.store(false, Ordering::Release);
        self.shared.decoder_eof.store(false, Ordering::Release);
        self.shared.seek_base_ms.store(0, Ordering::Release);
        self.shared.played_frames.store(0, Ordering::Release);
        self.shared.duration_ms.store(0, Ordering::Release);
        self.shared.flush_requested.store(true, Ordering::Release);
        let _ = self.decode_tx.send(DecodeCmd::Stop { generation });
    }

    pub fn set_volume(&self, volume: f32) {
        let clamped = if volume.is_finite() {
            volume.clamp(0.0, 1.0)
        } else {
            0.75
        };
        self.shared
            .volume_bits
            .store(clamped.to_bits(), Ordering::Release);
    }

    pub fn set_muted(&self, muted: bool) {
        self.shared.muted.store(muted, Ordering::Release);
    }

    pub fn set_eq(&self, enabled: bool, gains: [f64; 10]) {
        {
            let mut lock = self.shared.eq_params.lock();
            *lock = (enabled, gains);
        }
        self.shared.eq_version.fetch_add(1, Ordering::Release);
    }

    pub fn position_ms(&self) -> u64 {
        let sr = self.shared.out_sample_rate.load(Ordering::Acquire).max(1) as u64;
        let base = self.shared.seek_base_ms.load(Ordering::Acquire);
        let frames = self.shared.played_frames.load(Ordering::Acquire);
        let pos = base.saturating_add(frames.saturating_mul(1000) / sr);
        let dur = self.shared.duration_ms.load(Ordering::Acquire);
        if dur > 0 { pos.min(dur) } else { pos }
    }

    pub fn duration_ms(&self) -> u64 {
        self.shared.duration_ms.load(Ordering::Acquire)
    }

    /// Measured audio output pipeline latency (ms) from cpal stream timestamp or buffer period.
    pub fn output_latency_ms(&self) -> u32 {
        self.shared.output_latency_ms.load(Ordering::Acquire)
    }

    pub fn sample_spectrum(&self) -> Vec<f32> {
        let mut temp = [0.0_f32; 2048];
        let mut analyzer = self.fft_analyzer.lock();
        let sr = self.shared.out_sample_rate.load(Ordering::Acquire);
        analyzer.set_sample_rate(sr);
        loop {
            let n = self.fft_ring.pop(&mut temp);
            if n == 0 {
                break;
            }
            analyzer.push_interleaved(&temp[..n]);
        }
        let playing = self.shared.playing.load(Ordering::Acquire);
        analyzer.compute_bars(playing)
    }
}

fn run_audio_output_thread(
    shared: Arc<SharedAudio>,
    pcm_ring: Arc<SpscRingBuffer>,
    fft_ring: Arc<SpscRingBuffer>,
    event_tx: tokio::sync::mpsc::UnboundedSender<AudioEvent>,
    sr_tx: Sender<u32>,
) {
    let mut notified_sr = false;

    loop {
        let host = cpal::default_host();
        let Some(device) = host.default_output_device() else {
            if !notified_sr {
                let _ = sr_tx.send(48000);
                notified_sr = true;
            }
            thread::sleep(Duration::from_secs(1));
            continue;
        };

        let supported_config = match device.default_output_config() {
            Ok(cfg) => cfg,
            Err(_) => {
                if !notified_sr {
                    let _ = sr_tx.send(48000);
                    notified_sr = true;
                }
                thread::sleep(Duration::from_secs(1));
                continue;
            }
        };

        let sample_rate = supported_config.sample_rate().0.max(8000);
        let channels = supported_config.channels().max(1) as usize;
        let sample_format = supported_config.sample_format();
        let config: StreamConfig = supported_config.into();
        shared.out_sample_rate.store(sample_rate, Ordering::Release);
        if !notified_sr {
            let _ = sr_tx.send(sample_rate);
            notified_sr = true;
        }

        let eq = Arc::new(Mutex::new(StereoEqualizer::new(sample_rate)));
        let last_eq_ver = Arc::new(AtomicU64::new(0));
        let stream_broken = Arc::new(AtomicBool::new(false));
        let err_broken = Arc::clone(&stream_broken);

        let err_fn = move |err| {
            log::error!("cpal output stream error (will recover): {err}");
            err_broken.store(true, Ordering::Release);
        };

        let stream: Result<Stream, _> = match sample_format {
            SampleFormat::F32 => {
                let s = Arc::clone(&shared);
                let p = Arc::clone(&pcm_ring);
                let f = Arc::clone(&fft_ring);
                let e = Arc::clone(&eq);
                let v = Arc::clone(&last_eq_ver);
                let ev = event_tx.clone();
                device.build_output_stream(
                    &config,
                    move |data: &mut [f32], info: &cpal::OutputCallbackInfo| {
                        update_output_latency(&s, info, data.len() / channels, sample_rate);
                        fill_output_f32(data, channels, &s, &p, &f, &e, &v, &ev);
                    },
                    err_fn,
                    None,
                )
            }
            SampleFormat::I16 => {
                let s = Arc::clone(&shared);
                let p = Arc::clone(&pcm_ring);
                let f = Arc::clone(&fft_ring);
                let e = Arc::clone(&eq);
                let v = Arc::clone(&last_eq_ver);
                let ev = event_tx.clone();
                let mut scratch = Vec::<f32>::new();
                device.build_output_stream(
                    &config,
                    move |data: &mut [i16], info: &cpal::OutputCallbackInfo| {
                        update_output_latency(&s, info, data.len() / channels, sample_rate);
                        scratch.resize(data.len(), 0.0);
                        fill_output_f32(&mut scratch, channels, &s, &p, &f, &e, &v, &ev);
                        for (dst, &src) in data.iter_mut().zip(scratch.iter()) {
                            *dst = (src.clamp(-1.0, 1.0) * i16::MAX as f32) as i16;
                        }
                    },
                    err_fn,
                    None,
                )
            }
            SampleFormat::U16 => {
                let s = Arc::clone(&shared);
                let p = Arc::clone(&pcm_ring);
                let f = Arc::clone(&fft_ring);
                let e = Arc::clone(&eq);
                let v = Arc::clone(&last_eq_ver);
                let ev = event_tx.clone();
                let mut scratch = Vec::<f32>::new();
                device.build_output_stream(
                    &config,
                    move |data: &mut [u16], info: &cpal::OutputCallbackInfo| {
                        update_output_latency(&s, info, data.len() / channels, sample_rate);
                        scratch.resize(data.len(), 0.0);
                        fill_output_f32(&mut scratch, channels, &s, &p, &f, &e, &v, &ev);
                        for (dst, &src) in data.iter_mut().zip(scratch.iter()) {
                            *dst = ((src.clamp(-1.0, 1.0) * 0.5 + 0.5) * u16::MAX as f32) as u16;
                        }
                    },
                    err_fn,
                    None,
                )
            }
            _ => {
                thread::sleep(Duration::from_secs(1));
                continue;
            }
        };

        if let Ok(stream) = stream {
            if stream.play().is_ok() {
                // Keep stream alive until device disconnect/error triggers recovery
                while !stream_broken.load(Ordering::Acquire) {
                    thread::sleep(Duration::from_millis(250));
                }
            }
        }
        // Brief backoff before re-acquiring default audio output device
        thread::sleep(Duration::from_millis(350));
    }
}

#[inline]
fn update_output_latency(
    shared: &SharedAudio,
    info: &cpal::OutputCallbackInfo,
    frames: usize,
    sample_rate: u32,
) {
    let ts = info.timestamp();
    let measured = ts
        .playback
        .duration_since(&ts.callback)
        .map(|d| d.as_millis() as u32)
        .unwrap_or(0);
    let latency_ms = if measured >= 5 && measured <= 500 {
        measured
    } else {
        // Fallback: double-buffered hardware period estimate
        let period_ms = ((frames as u64).saturating_mul(2000) / sample_rate.max(1) as u64) as u32;
        period_ms.clamp(20, 200)
    };
    shared.output_latency_ms.store(latency_ms, Ordering::Relaxed);
}

#[allow(clippy::too_many_arguments)]
fn fill_output_f32(
    data: &mut [f32],
    channels: usize,
    shared: &SharedAudio,
    pcm_ring: &SpscRingBuffer,
    fft_ring: &SpscRingBuffer,
    eq_mutex: &Mutex<StereoEqualizer>,
    last_eq_ver: &AtomicU64,
    event_tx: &tokio::sync::mpsc::UnboundedSender<AudioEvent>,
) {
    // Handle instant flush from track load / seek / stop
    if shared.flush_requested.swap(false, Ordering::AcqRel) {
        pcm_ring.clear_consumer();
        if let Some(mut eq) = eq_mutex.try_lock() {
            eq.reset();
        }
    }

    if !shared.playing.load(Ordering::Acquire) {
        data.fill(0.0);
        return;
    }

    let epoch_at_start = shared.seek_epoch.load(Ordering::Acquire);
    let frames = data.len() / channels;
    if frames == 0 {
        return;
    }

    // Read interleaved stereo frames from ring buffer
    let mut stereo_buf = [0.0_f32; 4096];
    let mut frame_offset = 0;

    let muted = shared.muted.load(Ordering::Acquire);
    let vol = if muted {
        0.0
    } else {
        f32::from_bits(shared.volume_bits.load(Ordering::Acquire)).clamp(0.0, 1.0)
    };
    // Perceptual volume curve (quadratic-blended for natural feel at low volumes)
    let gain = vol * (0.25 + 0.75 * vol);

    // Non-blocking EQ parameter sync
    let ver = shared.eq_version.load(Ordering::Acquire);
    if ver != last_eq_ver.load(Ordering::Relaxed) {
        if let Some(params) = shared.eq_params.try_lock() {
            if let Some(mut eq) = eq_mutex.try_lock() {
                eq.update_params(params.0, params.1);
                last_eq_ver.store(ver, Ordering::Relaxed);
            }
        }
    }

    let mut total_played_frames = 0_u64;

    while frame_offset < frames {
        let chunk_frames = (frames - frame_offset).min(stereo_buf.len() / 2);
        let needed_samples = chunk_frames * 2;
        let got_samples = pcm_ring.pop(&mut stereo_buf[..needed_samples]);
        let got_frames = got_samples / 2;

        if got_frames > 0 {
            let active = &mut stereo_buf[..got_frames * 2];
            if let Some(mut eq) = eq_mutex.try_lock() {
                eq.process_interleaved(active);
            }

            // Push post-EQ signal to FFT visualizer ring (independent of mute/volume low floor?
            // Keep volume-scaled slightly with floor so spectrum reacts naturally)
            let _ = fft_ring.push(active);

            for f in 0..got_frames {
                let l = active[f * 2] * gain;
                let r = active[f * 2 + 1] * gain;
                let base = (frame_offset + f) * channels;
                if channels == 1 {
                    data[base] = 0.5 * (l + r);
                } else {
                    data[base] = l;
                    data[base + 1] = r;
                    for c in 2..channels {
                        data[base + c] = 0.0;
                    }
                }
            }
            total_played_frames += got_frames as u64;
        }

        if got_frames < chunk_frames {
            // Underrun or EOF: zero remaining output
            let start = (frame_offset + got_frames) * channels;
            let end = (frame_offset + chunk_frames) * channels;
            data[start..end].fill(0.0);

            if shared.decoder_eof.load(Ordering::Acquire) && pcm_ring.available_read() == 0 {
                let cur_gen = shared.generation.load(Ordering::Acquire);
                let prev = shared.eof_notified_gen.swap(cur_gen, Ordering::AcqRel);
                if prev != cur_gen && cur_gen > 0 {
                    shared.playing.store(false, Ordering::Release);
                    let _ = event_tx.send(AudioEvent::TrackEnded { generation: cur_gen });
                }
            }
            break;
        }

        frame_offset += chunk_frames;
    }

    if total_played_frames > 0 && shared.seek_epoch.load(Ordering::Acquire) == epoch_at_start {
        shared
            .played_frames
            .fetch_add(total_played_frames, Ordering::Relaxed);
    }
}

struct ActiveDecoder {
    generation: u64,
    format: Box<dyn symphonia::core::formats::FormatReader>,
    decoder: Box<dyn symphonia::core::codecs::Decoder>,
    track_id: u32,
    src_sample_rate: u32,
    time_base_num: u64,
    time_base_den: u64,
    duration_ms: u64,
    resample_phase: f64,
    prev_l: f32,
    prev_r: f32,
    pending_out: Vec<f32>,
    pending_offset: usize,
    eof: bool,
}

fn open_decoder(path: &Path, generation: u64, start_ms: u64) -> Result<ActiveDecoder> {
    let file = File::open(path).map_err(|e| anyhow!("无法打开音频文件: {e}"))?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());

    let mut hint = Hint::new();
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }

    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions {
                enable_gapless: true,
                ..Default::default()
            },
            &MetadataOptions::default(),
        )
        .map_err(|e| anyhow!("音频格式解析失败: {e}"))?;

    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
        .ok_or_else(|| anyhow!("未找到可解码的音频轨道"))?;

    let track_id = track.id;
    let codec_params = track.codec_params.clone();
    let src_sample_rate = codec_params.sample_rate.unwrap_or(44100).max(8000);

    let (time_base_num, time_base_den) = codec_params
        .time_base
        .map(|tb| (tb.numer as u64, tb.denom as u64))
        .unwrap_or((1, src_sample_rate as u64));

    let duration_ms = if let Some(n_frames) = codec_params.n_frames {
        let secs = n_frames as f64 * (time_base_num as f64 / time_base_den.max(1) as f64);
        (secs * 1000.0).round() as u64
    } else {
        0
    };

    let mut decoder = symphonia::default::get_codecs()
        .make(&codec_params, &DecoderOptions::default())
        .map_err(|e| anyhow!("不支持的音频编码器: {e}"))?;

    if start_ms > 0 {
        let target_time = Time::from((start_ms as f64) / 1000.0);
        let _ = format.seek(
            SeekMode::Accurate,
            SeekTo::Time {
                time: target_time,
                track_id: Some(track_id),
            },
        );
        decoder.reset();
    }

    Ok(ActiveDecoder {
        generation,
        format,
        decoder,
        track_id,
        src_sample_rate,
        time_base_num,
        time_base_den,
        duration_ms,
        resample_phase: 0.0,
        prev_l: 0.0,
        prev_r: 0.0,
        pending_out: Vec::new(),
        pending_offset: 0,
        eof: false,
    })
}

fn run_decode_thread(
    shared: Arc<SharedAudio>,
    pcm_ring: Arc<SpscRingBuffer>,
    cmd_rx: Receiver<DecodeCmd>,
    event_tx: tokio::sync::mpsc::UnboundedSender<AudioEvent>,
) {
    let mut active: Option<ActiveDecoder> = None;

    loop {
        // Drain pending commands; if multiple Load/Stop commands queued up, only keep the latest!
        let mut latest_cmd = if active.is_none() || active.as_ref().map(|a| a.eof).unwrap_or(false) {
            match cmd_rx.recv() {
                Ok(cmd) => Some(cmd),
                Err(_) => return,
            }
        } else {
            match cmd_rx.try_recv() {
                Ok(cmd) => Some(cmd),
                Err(TryRecvError::Empty) => None,
                Err(TryRecvError::Disconnected) => return,
            }
        };

        while let Ok(next_cmd) = cmd_rx.try_recv() {
            latest_cmd = Some(next_cmd);
        }

        if let Some(cmd) = latest_cmd {
            match cmd {
                DecodeCmd::Stop { generation } => {
                    if generation >= shared.generation.load(Ordering::Acquire) {
                        active = None;
                        shared.decoder_eof.store(false, Ordering::Release);
                    }
                    continue;
                }
                DecodeCmd::Load {
                    path,
                    generation,
                    start_ms,
                    auto_play,
                } => {
                    if generation != shared.generation.load(Ordering::Acquire) {
                        continue;
                    }
                    active = None;
                    shared.decoder_eof.store(false, Ordering::Release);
                    shared.flush_requested.store(true, Ordering::Release);
                    match open_decoder(&path, generation, start_ms) {
                        Ok(dec) => {
                            if generation != shared.generation.load(Ordering::Acquire) {
                                continue;
                            }
                            let dur = dec.duration_ms;
                            shared.seek_epoch.fetch_add(1, Ordering::AcqRel);
                            shared.duration_ms.store(dur, Ordering::Release);
                            shared.seek_base_ms.store(start_ms, Ordering::Release);
                            shared.played_frames.store(0, Ordering::Release);
                            shared.loaded_generation.store(generation, Ordering::Release);
                            // CRITICAL: set playing BEFORE sending AudioEvent::Loaded so actor never observes stale false!
                            shared.playing.store(auto_play, Ordering::Release);
                            active = Some(dec);
                            let _ = event_tx.send(AudioEvent::Loaded {
                                generation,
                                duration_ms: dur,
                                is_playing: auto_play,
                            });
                        }
                        Err(e) => {
                            if generation == shared.generation.load(Ordering::Acquire) {
                                shared.playing.store(false, Ordering::Release);
                                let _ = event_tx.send(AudioEvent::Error {
                                    generation,
                                    message: e.to_string(),
                                });
                            }
                        }
                    }
                    continue;
                }
                DecodeCmd::Seek {
                    position_ms,
                    generation,
                } => {
                    if let Some(dec) = active.as_mut() {
                        if dec.generation == generation
                            && generation == shared.generation.load(Ordering::Acquire)
                        {
                            let target_time = Time::from((position_ms as f64) / 1000.0);
                            let seek_res = dec.format.seek(
                                SeekMode::Accurate,
                                SeekTo::Time {
                                    time: target_time,
                                    track_id: Some(dec.track_id),
                                },
                            );
                            if let Ok(seeked) = seek_res {
                                dec.decoder.reset();
                                dec.pending_out.clear();
                                dec.pending_offset = 0;
                                dec.resample_phase = 0.0;
                                dec.eof = false;
                                let actual_ms = ((seeked.actual_ts as f64)
                                    * (dec.time_base_num as f64 / dec.time_base_den.max(1) as f64)
                                    * 1000.0)
                                    .round() as u64;
                                shared.seek_epoch.fetch_add(1, Ordering::AcqRel);
                                shared.seek_base_ms.store(actual_ms, Ordering::Release);
                                shared.played_frames.store(0, Ordering::Release);
                                shared.decoder_eof.store(false, Ordering::Release);
                                shared.flush_requested.store(true, Ordering::Release);
                                let _ = event_tx.send(AudioEvent::Seeked {
                                    generation,
                                    position_ms: actual_ms,
                                });
                            }
                        }
                    }
                    continue;
                }
            }
        }

        // Decode next packet into ring buffer
        let Some(dec) = active.as_mut() else {
            continue;
        };

        if dec.generation != shared.generation.load(Ordering::Acquire) {
            active = None;
            continue;
        }

        // Wait briefly while flush is still pending in active audio callback so we don't push into old buffer
        if shared.flush_requested.load(Ordering::Acquire) {
            if shared.playing.load(Ordering::Acquire) {
                for _ in 0..8 {
                    if !shared.flush_requested.load(Ordering::Acquire) {
                        break;
                    }
                    thread::sleep(Duration::from_millis(2));
                }
            }
            shared.flush_requested.store(false, Ordering::Release);
        }

        // First push any leftover resampled output
        if dec.pending_offset < dec.pending_out.len() {
            let written = pcm_ring.push(&dec.pending_out[dec.pending_offset..]);
            dec.pending_offset += written;
            if dec.pending_offset < dec.pending_out.len() {
                thread::sleep(Duration::from_millis(5));
                continue;
            }
            dec.pending_out.clear();
            dec.pending_offset = 0;
        }

        // Throttle when ring buffer is > 75% full
        if pcm_ring.available_write() < 4096 {
            thread::sleep(Duration::from_millis(8));
            continue;
        }

        let packet = match dec.format.next_packet() {
            Ok(pkt) => pkt,
            Err(SymphoniaError::IoError(err))
                if err.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                dec.eof = true;
                shared.decoder_eof.store(true, Ordering::Release);
                continue;
            }
            Err(SymphoniaError::ResetRequired) => {
                dec.decoder.reset();
                continue;
            }
            Err(_) => {
                dec.eof = true;
                shared.decoder_eof.store(true, Ordering::Release);
                continue;
            }
        };

        if packet.track_id() != dec.track_id {
            continue;
        }

        let decoded = match dec.decoder.decode(&packet) {
            Ok(buf) => buf,
            Err(SymphoniaError::DecodeError(_)) => continue,
            Err(_) => {
                dec.eof = true;
                shared.decoder_eof.store(true, Ordering::Release);
                continue;
            }
        };

        let spec = *decoded.spec();
        let src_channels = spec.channels.count().max(1);
        let src_frames = decoded.frames();
        if src_frames == 0 {
            continue;
        }

        let mut sample_buf = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        match decoded {
            AudioBufferRef::F32(b) => sample_buf.copy_interleaved_ref(AudioBufferRef::F32(b)),
            other => sample_buf.copy_interleaved_ref(other),
        }
        let samples = sample_buf.samples();

        // Convert to interleaved stereo
        let mut stereo = Vec::with_capacity(src_frames * 2);
        if src_channels == 1 {
            for &s in samples.iter().take(src_frames) {
                stereo.push(s);
                stereo.push(s);
            }
        } else {
            for f in 0..src_frames {
                let base = f * src_channels;
                stereo.push(samples[base]);
                stereo.push(samples[base + 1]);
            }
        }

        let out_sr = shared.out_sample_rate.load(Ordering::Acquire).max(8000);
        let src_sr = spec.rate.max(8000);
        dec.src_sample_rate = src_sr;

        if src_sr == out_sr {
            dec.pending_out = stereo;
        } else {
            // Linear interpolation resampler (zero dependency, continuous phase across packets)
            let step = src_sr as f64 / out_sr as f64;
            let est_out = ((src_frames as f64 / step).ceil() as usize + 4) * 2;
            let mut out = Vec::with_capacity(est_out);
            let mut pos = dec.resample_phase;
            let total_src = src_frames as f64;

            while pos < total_src {
                let idx = pos.floor() as isize;
                let frac = (pos - idx as f64) as f32;
                let (l0, r0) = if idx < 0 {
                    (dec.prev_l, dec.prev_r)
                } else {
                    let i = (idx as usize).min(src_frames - 1);
                    (stereo[i * 2], stereo[i * 2 + 1])
                };
                let i1 = ((idx + 1).max(0) as usize).min(src_frames - 1);
                let (l1, r1) = (stereo[i1 * 2], stereo[i1 * 2 + 1]);

                out.push(l0 + (l1 - l0) * frac);
                out.push(r0 + (r1 - r0) * frac);
                pos += step;
            }

            dec.resample_phase = pos - total_src;
            dec.prev_l = stereo[(src_frames - 1) * 2];
            dec.prev_r = stereo[(src_frames - 1) * 2 + 1];
            dec.pending_out = out;
        }
        dec.pending_offset = 0;

        let written = pcm_ring.push(&dec.pending_out);
        dec.pending_offset = written;
        if dec.pending_offset >= dec.pending_out.len() {
            dec.pending_out.clear();
            dec.pending_offset = 0;
        }
    }
}
