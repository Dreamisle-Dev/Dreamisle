use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

/// Lock-free single-producer single-consumer ring buffer for interleaved stereo f32 PCM samples.
/// Zero mutexes in the audio output callback: guarantees glitch-free playback and instant flush on seek/track switch.
pub struct SpscRingBuffer {
    buf: Box<[UnsafeCell<f32>]>,
    mask: usize,
    read_pos: AtomicUsize,
    write_pos: AtomicUsize,
}

unsafe impl Send for SpscRingBuffer {}
unsafe impl Sync for SpscRingBuffer {}

impl SpscRingBuffer {
    /// Capacity is rounded up to a power of two.
    pub fn new(min_capacity: usize) -> Arc<Self> {
        let cap = min_capacity.next_power_of_two().max(1024);
        let mut vec = Vec::with_capacity(cap);
        for _ in 0..cap {
            vec.push(UnsafeCell::new(0.0));
        }
        Arc::new(Self {
            buf: vec.into_boxed_slice(),
            mask: cap - 1,
            read_pos: AtomicUsize::new(0),
            write_pos: AtomicUsize::new(0),
        })
    }

    #[inline]
    pub fn capacity(&self) -> usize {
        self.buf.len()
    }

    #[inline]
    pub fn available_read(&self) -> usize {
        let w = self.write_pos.load(Ordering::Acquire);
        let r = self.read_pos.load(Ordering::Relaxed);
        w.wrapping_sub(r)
    }

    #[inline]
    pub fn available_write(&self) -> usize {
        let w = self.write_pos.load(Ordering::Relaxed);
        let r = self.read_pos.load(Ordering::Acquire);
        self.buf.len() - w.wrapping_sub(r)
    }

    /// Producer: write samples into the ring buffer. Returns number of samples written.
    pub fn push(&self, samples: &[f32]) -> usize {
        let w = self.write_pos.load(Ordering::Relaxed);
        let r = self.read_pos.load(Ordering::Acquire);
        let free = self.buf.len() - w.wrapping_sub(r);
        let to_write = samples.len().min(free);
        if to_write == 0 {
            return 0;
        }
        for (i, &s) in samples[..to_write].iter().enumerate() {
            let idx = (w.wrapping_add(i)) & self.mask;
            unsafe {
                *self.buf[idx].get() = s;
            }
        }
        self.write_pos.store(w.wrapping_add(to_write), Ordering::Release);
        to_write
    }

    /// Consumer: read samples from the ring buffer. Returns number of samples read.
    pub fn pop(&self, out: &mut [f32]) -> usize {
        let r = self.read_pos.load(Ordering::Relaxed);
        let w = self.write_pos.load(Ordering::Acquire);
        let avail = w.wrapping_sub(r);
        let to_read = out.len().min(avail);
        if to_read == 0 {
            return 0;
        }
        for (i, slot) in out[..to_read].iter_mut().enumerate() {
            let idx = (r.wrapping_add(i)) & self.mask;
            unsafe {
                *slot = *self.buf[idx].get();
            }
        }
        self.read_pos.store(r.wrapping_add(to_read), Ordering::Release);
        to_read
    }

    /// Discard all buffered samples immediately. Safe to call when producer is paused/flushing
    /// or from consumer side via clear flag.
    pub fn clear_consumer(&self) {
        let w = self.write_pos.load(Ordering::Acquire);
        self.read_pos.store(w, Ordering::Release);
    }
}
