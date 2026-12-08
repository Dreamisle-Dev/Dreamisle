use std::fs;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use image::imageops::FilterType;
use image::GenericImageView;
use lofty::file::TaggedFileExt;
use lofty::probe::Probe;
use sha1::{Digest, Sha1};

use crate::models::PaletteRgb;

const BLOB_STEPS: [f64; 4] = [1.0, 1.22, 0.82, 1.42];

fn sha1_hex(input: &str) -> String {
    let mut hasher = Sha1::new();
    hasher.update(input.as_bytes());
    hex::encode(hasher.finalize())
}

fn write_atomic(dest: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(parent) = dest.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = dest.with_extension(format!("tmp-{}", std::process::id()));
    fs::write(&tmp, bytes)?;
    fs::rename(&tmp, dest).or_else(|_| {
        let _ = fs::remove_file(dest);
        fs::rename(&tmp, dest)
    })
}

/// Extract embedded cover from a local audio file and cache resized JPEG on disk.
pub fn extract_and_cache_local_cover(
    audio_path: &Path,
    thumb_dir: &Path,
    max_size: u32,
) -> Option<PathBuf> {
    let meta = fs::metadata(audio_path).ok()?;
    let mtime = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis())
        .unwrap_or(0);
    let key = format!(
        "{}|{}|{}|{}",
        audio_path.to_string_lossy(),
        mtime,
        meta.len(),
        max_size
    );
    let hash = sha1_hex(&key);
    let jpg_path = thumb_dir.join(format!("{hash}.jpg"));
    if jpg_path.exists() {
        return Some(jpg_path);
    }
    let none_path = thumb_dir.join(format!("{hash}.none"));
    if none_path.exists() {
        return None;
    }

    // Try embedded cover via lofty
    let mut raw_bytes: Option<Vec<u8>> = None;
    if let Ok(tagged) = Probe::open(audio_path).and_then(|p| p.read()) {
        let pic = tagged
            .primary_tag()
            .and_then(|t| t.pictures().first())
            .or_else(|| {
                tagged
                    .tags()
                    .iter()
                    .find_map(|t| t.pictures().first())
            });
        if let Some(p) = pic {
            raw_bytes = Some(p.data().to_vec());
        }
    }

    // Fallback: folder cover image (cover.jpg / folder.jpg / front.jpg / album.jpg)
    if raw_bytes.is_none() {
        if let Some(dir) = audio_path.parent() {
            for name in [
                "cover.jpg",
                "cover.png",
                "folder.jpg",
                "folder.png",
                "front.jpg",
                "Cover.jpg",
                "Folder.jpg",
            ] {
                let candidate = dir.join(name);
                if candidate.is_file() {
                    if let Ok(b) = fs::read(&candidate) {
                        raw_bytes = Some(b);
                        break;
                    }
                }
            }
        }
    }

    let Some(bytes) = raw_bytes else {
        let _ = write_atomic(&none_path, b"");
        return None;
    };

    cache_encoded_cover(&bytes, &jpg_path, max_size)
}

/// Cache cover bytes fetched from an online URL (or online fallback for local track).
pub fn cache_remote_cover_bytes(
    cache_key: &str,
    bytes: &[u8],
    thumb_dir: &Path,
    max_size: u32,
) -> Option<PathBuf> {
    let hash = sha1_hex(&format!("{cache_key}|{max_size}"));
    let jpg_path = thumb_dir.join(format!("{hash}.jpg"));
    if jpg_path.exists() {
        return Some(jpg_path);
    }
    cache_encoded_cover(bytes, &jpg_path, max_size)
}

pub fn find_cached_remote_cover(
    cache_key: &str,
    thumb_dir: &Path,
    max_size: u32,
) -> Option<PathBuf> {
    let hash = sha1_hex(&format!("{cache_key}|{max_size}"));
    let jpg_path = thumb_dir.join(format!("{hash}.jpg"));
    if jpg_path.exists() {
        Some(jpg_path)
    } else {
        None
    }
}

fn cache_encoded_cover(raw: &[u8], dest: &Path, max_size: u32) -> Option<PathBuf> {
    let img = image::load_from_memory(raw).ok()?;
    let (w, h) = img.dimensions();
    let resized = if w > max_size || h > max_size {
        img.resize(max_size, max_size, FilterType::Triangle)
    } else {
        img
    };
    let rgb = resized.to_rgb8();
    let mut out = Vec::new();
    let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 86);
    encoder
        .encode(
            rgb.as_raw(),
            rgb.width(),
            rgb.height(),
            image::ExtendedColorType::Rgb8,
        )
        .ok()?;
    write_atomic(dest, &out).ok()?;
    Some(dest.to_path_buf())
}

fn hue_of(r: f64, g: f64, b: f64) -> f64 {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let d = max - min;
    if d <= 0.0 {
        return -1.0;
    }
    let mut h = if (max - r).abs() < 1e-9 {
        ((g - b) / d) % 6.0
    } else if (max - g).abs() < 1e-9 {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    h *= 60.0;
    if h < 0.0 { h + 360.0 } else { h }
}

fn clamp_u8(v: f64) -> u8 {
    v.round().clamp(0.0, 255.0) as u8
}

/// Exact port of Dreamisle-electron's `extractPalette` (12 hue buckets weighted by saturation * midtone).
pub fn extract_ambient_palette(image_path: &Path) -> Vec<PaletteRgb> {
    let Ok(img) = image::open(image_path) else {
        return Vec::new();
    };
    let small = img.resize_exact(50, 50, FilterType::Triangle).to_rgba8();
    const BUCKETS: usize = 12;
    let mut acc = [(0.0_f64, 0.0_f64, 0.0_f64, 0.0_f64); BUCKETS];
    let (mut ar, mut ag, mut ab, mut n) = (0.0_f64, 0.0_f64, 0.0_f64, 0.0_f64);

    for px in small.pixels() {
        if px[3] < 128 {
            continue;
        }
        let (r, g, b) = (px[0] as f64, px[1] as f64, px[2] as f64);
        ar += r;
        ag += g;
        ab += b;
        n += 1.0;

        let max = r.max(g).max(b);
        let min = r.min(g).min(b);
        let light = (max + min) / 510.0;
        if !(0.07..=0.96).contains(&light) {
            continue;
        }
        let sat = if max > 0.0 { (max - min) / max } else { 0.0 };
        let w = sat * (1.0 - (light - 0.5).abs() * 1.3);
        if w <= 0.02 {
            continue;
        }
        let h = hue_of(r, g, b);
        if h < 0.0 {
            continue;
        }
        let idx = (((h / 360.0) * BUCKETS as f64).floor() as usize).min(BUCKETS - 1);
        acc[idx].0 += r * w;
        acc[idx].1 += g * w;
        acc[idx].2 += b * w;
        acc[idx].3 += w;
    }

    let mut order: Vec<(usize, (f64, f64, f64, f64))> = acc.into_iter().enumerate().collect();
    order.sort_by(|a, b| b.1 .3.partial_cmp(&a.1 .3).unwrap_or(std::cmp::Ordering::Equal));

    let floor = order.first().map(|o| o.1 .3 * 0.2).unwrap_or(0.0);
    let mut picked: Vec<(usize, PaletteRgb)> = Vec::with_capacity(4);
    for (i, (sr, sg, sb, w)) in order {
        if picked.len() >= 4 || w <= 0.0 || w < floor {
            break;
        }
        let clash = picked.iter().any(|(pi, _)| {
            let gap = (*pi).abs_diff(i);
            gap.min(BUCKETS - gap) < 2
        });
        if clash {
            continue;
        }
        picked.push((
            i,
            PaletteRgb {
                r: clamp_u8(sr / w),
                g: clamp_u8(sg / w),
                b: clamp_u8(sb / w),
            },
        ));
    }

    if picked.is_empty() {
        let (br, bg, bb) = if n > 0.0 {
            (ar / n, ag / n, ab / n)
        } else {
            (128.0, 128.0, 128.0)
        };
        let lum = (br * 0.299 + bg * 0.587 + bb * 0.114) / 255.0;
        let shift = (if lum < 0.5 { 0.55 } else { 0.42 }) * 255.0 - lum * 255.0;
        return BLOB_STEPS
            .iter()
            .map(|&s| PaletteRgb {
                r: clamp_u8(br + shift * s),
                g: clamp_u8(bg + shift * s),
                b: clamp_u8(bb + shift * s),
            })
            .collect();
    }

    let seed = picked.clone();
    while picked.len() < 4 {
        let (_, base) = seed[picked.len() % seed.len()];
        let f = BLOB_STEPS[picked.len()];
        picked.push((
            0,
            PaletteRgb {
                r: clamp_u8(base.r as f64 * f),
                g: clamp_u8(base.g as f64 * f),
                b: clamp_u8(base.b as f64 * f),
            },
        ));
    }

    picked.into_iter().map(|(_, c)| c).collect()
}
