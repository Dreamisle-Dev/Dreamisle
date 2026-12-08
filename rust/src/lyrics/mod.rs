pub mod credits;
pub mod decode;
pub mod parser;

use std::fs;
use std::path::Path;

use lofty::file::TaggedFileExt;
use lofty::probe::Probe;
use lofty::tag::ItemKey;

use crate::models::LyricLine;

const MAX_LRC_BYTES: u64 = 2 * 1024 * 1024;

/// Parse raw LRC/YRC text (with optional separate translation LRC from online sources),
/// applying bilingual merge, enhanced word timestamps, and lyrics-without-credits filtering.
pub fn parse_lyrics_full(
    primary_lrc: &str,
    translation_lrc: Option<&str>,
    yrc_lrc: Option<&str>,
    track_title: Option<&str>,
    track_artist: Option<&str>,
) -> Vec<LyricLine> {
    // Prefer YRC word-by-word lyrics if valid
    let mut lines = if let Some(yrc) = yrc_lrc.filter(|s| !s.trim().is_empty()) {
        let parsed = parser::parse_yrc(yrc);
        if !parsed.is_empty() {
            parsed
        } else {
            parser::parse_lrc(primary_lrc, 50, true)
        }
    } else {
        parser::parse_lrc(primary_lrc, 50, true)
    };

    // Merge separate translation LRC (common for NetEase & QQ Music)
    if let Some(t_lrc) = translation_lrc.filter(|s| !s.trim().is_empty()) {
        let t_lines = parser::parse_lrc(t_lrc, 50, false);
        if !t_lines.is_empty() && !lines.is_empty() {
            parser::merge_separate_translation(&mut lines, &t_lines, 180);
        }
    }

    // Fallback: if no timed lines found, treat non-empty lines as static lyrics
    if lines.is_empty() {
        let static_lines: Vec<LyricLine> = primary_lrc
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty() && !l.starts_with('['))
            .map(|l| LyricLine {
                time_ms: 0,
                text: l.to_string(),
                translation: None,
                words: Vec::new(),
                is_static: true,
            })
            .collect();
        if !static_lines.is_empty() {
            lines = static_lines;
        }
    }

    // Strip credits & song header lines
    credits::strip_credit_and_header_lines(lines, track_title, track_artist)
}

/// Load lyrics for a local audio track:
/// 1) Sibling `.lrc` file (auto-detecting UTF-8 / UTF-16 / GBK / Shift_JIS / EUC-KR / etc.)
/// 2) Embedded audio lyrics tag via `lofty`
pub fn load_local_lyrics(
    audio_path: &Path,
    track_title: Option<&str>,
    track_artist: Option<&str>,
) -> Option<Vec<LyricLine>> {
    // 1. Sibling .lrc
    let lrc_path = audio_path.with_extension("lrc");
    if let Ok(meta) = fs::metadata(&lrc_path) {
        if meta.is_file() && meta.len() <= MAX_LRC_BYTES {
            if let Ok(bytes) = fs::read(&lrc_path) {
                let decoded = decode::decode_lyrics_bytes(&bytes);
                let parsed = parse_lyrics_full(&decoded, None, None, track_title, track_artist);
                if !parsed.is_empty() {
                    return Some(parsed);
                }
            }
        }
    }

    // 2. Embedded lyrics via lofty
    if let Ok(tagged) = Probe::open(audio_path).and_then(|p| p.read()) {
        for tag in tagged.tags() {
            if let Some(item) = tag.get(&ItemKey::Lyrics) {
                if let Some(raw_text) = item.value().text() {
                    let parsed = parse_lyrics_full(raw_text, None, None, track_title, track_artist);
                    if !parsed.is_empty() {
                        return Some(parsed);
                    }
                }
            }
        }
    }

    None
}
