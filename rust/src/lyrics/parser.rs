use once_cell::sync::Lazy;
use regex::Regex;

use crate::lyrics::credits::is_credit_line;
use crate::models::{LyricLine, LyricWord};

static META_TAG_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^\[(ti|ar|al|by|offset):(.*)\]$").unwrap());
static LEADING_TIME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^((?:\[\d{1,3}:\d{2}(?:[.:]\d+)?\]\s*)+)").unwrap());
static TRAILING_TIME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?:\s*\[\d{1,3}:\d{2}(?:[.:]\d+)?\])+$").unwrap());
static TIME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\[(\d{1,3}):(\d{2})(?:[.:](\d+))?\]").unwrap());
static WORD_TIME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"<(\d{1,3}):(\d{2})(?:[.:](\d+))?>").unwrap());
static BRACKET_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^(.*\S)\s*([（(\[{【])([^()\[\]{}（）【】]+)([）)\]}】])$").unwrap());

// NetEase YRC word-by-word format: `[startMs,durMs](wordStartMs,wordDurMs,0)text...`
static YRC_LINE_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^\[(\d+),(\d+)\](.*)$").unwrap());
static YRC_WORD_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\((\d+),(\d+),\d+\)([^(]*)").unwrap());

const DEFAULT_LAST_WORD_MIN_MS: u64 = 400;
const DEFAULT_LAST_WORD_CHAR_MS: u64 = 240;
const DEFAULT_LAST_WORD_MAX_MS: u64 = 2200;

fn parse_ms(min_s: &str, sec_s: &str, frac_s: Option<&str>) -> u64 {
    let min: u64 = min_s.parse().unwrap_or(0);
    let sec: u64 = sec_s.parse().unwrap_or(0);
    let ms: u64 = match frac_s {
        Some(f) if !f.is_empty() => {
            let mut padded = f.to_string();
            while padded.len() < 3 {
                padded.push('0');
            }
            padded[..3].parse().unwrap_or(0)
        }
        _ => 0,
    };
    min * 60_000 + sec * 1000 + ms
}

fn has_cjk_kana_hangul(s: &str) -> bool {
    s.chars().any(|c| {
        ('\u{4E00}'..='\u{9FFF}').contains(&c)
            || ('\u{3400}'..='\u{4DBF}').contains(&c)
            || ('\u{3040}'..='\u{30FF}').contains(&c)
            || ('\u{AC00}'..='\u{D7AF}').contains(&c)
    })
}

fn bracket_pair_matches(open: &str, close: &str) -> bool {
    matches!(
        (open, close),
        ("(", ")") | ("（", "）") | ("[", "]") | ("{", "}") | ("【", "】")
    )
}

fn parse_enhanced_words(raw_body: &str, line_start_ms: u64) -> Option<Vec<LyricWord>> {
    if !WORD_TIME_RE.is_match(raw_body) {
        return None;
    }
    let mut raw_tokens: Vec<(u64, Option<u64>, String)> = Vec::new();
    let mut last_idx = 0usize;
    let mut current_time = line_start_ms;
    let mut trailing_end: Option<u64> = None;

    for caps in WORD_TIME_RE.captures_iter(raw_body) {
        let m = caps.get(0).unwrap();
        let chunk = &raw_body[last_idx..m.start()];
        let tag_time = parse_ms(
            caps.get(1).unwrap().as_str(),
            caps.get(2).unwrap().as_str(),
            caps.get(3).map(|x| x.as_str()),
        )
        .max(current_time);

        if !chunk.is_empty() {
            raw_tokens.push((current_time, Some(tag_time), chunk.to_string()));
        }
        current_time = tag_time;
        last_idx = m.end();
    }

    let tail = &raw_body[last_idx..];
    if !tail.is_empty() {
        raw_tokens.push((current_time, None, tail.to_string()));
    } else if !raw_tokens.is_empty() {
        trailing_end = Some(current_time);
    }

    // Trim leading/trailing whitespace tokens
    while let Some(first) = raw_tokens.first_mut() {
        first.2 = first.2.trim_start().to_string();
        if first.2.is_empty() {
            raw_tokens.remove(0);
        } else {
            break;
        }
    }
    while let Some(last) = raw_tokens.last_mut() {
        last.2 = last.2.trim_end().to_string();
        if last.2.is_empty() {
            raw_tokens.pop();
        } else {
            break;
        }
    }

    let mut words: Vec<LyricWord> = Vec::new();
    for (t, et, txt) in raw_tokens {
        if txt.is_empty() {
            continue;
        }
        if txt.chars().all(char::is_whitespace) {
            if let Some(prev) = words.last_mut() {
                prev.text.push_str(&txt);
                if let Some(e) = et {
                    prev.end_time_ms = e.max(prev.time_ms);
                }
            }
            continue;
        }
        words.push(LyricWord {
            time_ms: t,
            end_time_ms: et.unwrap_or(0),
            text: txt,
        });
    }

    if words.is_empty() {
        return None;
    }

    if let Some(te) = trailing_end {
        if let Some(last) = words.last_mut() {
            if last.end_time_ms == 0 {
                last.end_time_ms = te.max(last.time_ms);
            }
        }
    }

    for i in 0..words.len().saturating_sub(1) {
        let next_t = words[i + 1].time_ms;
        if words[i].end_time_ms == 0 {
            words[i].end_time_ms = next_t.max(words[i].time_ms);
        } else {
            words[i].end_time_ms = words[i].end_time_ms.max(words[i].time_ms);
        }
    }

    Some(words)
}

fn shift_words(words: &[LyricWord], delta_ms: i64) -> Vec<LyricWord> {
    words
        .iter()
        .map(|w| LyricWord {
            time_ms: (w.time_ms as i64 + delta_ms).max(0) as u64,
            end_time_ms: if w.end_time_ms == 0 {
                0
            } else {
                (w.end_time_ms as i64 + delta_ms).max(0) as u64
            },
            text: w.text.clone(),
        })
        .collect()
}

fn slice_words_by_chars(words: &[LyricWord], target_chars: usize) -> Vec<LyricWord> {
    if words.is_empty() || target_chars == 0 {
        return Vec::new();
    }
    let mut out = Vec::new();
    let mut rem = target_chars;
    for w in words {
        if rem == 0 {
            break;
        }
        let len = w.text.chars().count();
        if len <= rem {
            out.push(w.clone());
            rem -= len;
        } else {
            let clipped: String = w.text.chars().take(rem).collect();
            let trimmed = clipped.trim_end().to_string();
            if !trimmed.is_empty() {
                let mut nw = w.clone();
                nw.text = trimmed;
                out.push(nw);
            }
            break;
        }
    }
    out
}

fn split_inline(text: &str) -> (String, Option<String>) {
    if text.is_empty() || is_credit_line(text) {
        return (text.to_string(), None);
    }
    for delim in ["\u{2009}", "\t", " | "] {
        if let Some((a, b)) = text.split_once(delim) {
            let orig = a.trim().to_string();
            let tr = b.trim().to_string();
            return (orig, if tr.is_empty() { None } else { Some(tr) });
        }
    }
    if let Some(caps) = BRACKET_RE.captures(text) {
        let main = caps.get(1).unwrap().as_str().trim();
        let open = caps.get(2).unwrap().as_str();
        let inner = caps.get(3).unwrap().as_str().trim();
        let close = caps.get(4).unwrap().as_str();
        if bracket_pair_matches(open, close)
            && !main.is_empty()
            && !inner.is_empty()
            && has_cjk_kana_hangul(inner)
            && !has_cjk_kana_hangul(main)
        {
            return (main.to_string(), Some(inner.to_string()));
        }
    }
    (text.to_string(), None)
}

fn finalize_words_timeline(lines: &mut [LyricLine]) {
    let len = lines.len();
    for i in 0..len {
        let next_time = lines.get(i + 1).map(|l| l.time_ms);
        let words = &mut lines[i].words;
        if words.is_empty() {
            continue;
        }
        if let Some(last) = words.last_mut() {
            if last.end_time_ms == 0 || last.end_time_ms < last.time_ms {
                let est = (last.text.trim().chars().count() as u64 * DEFAULT_LAST_WORD_CHAR_MS)
                    .clamp(DEFAULT_LAST_WORD_MIN_MS, DEFAULT_LAST_WORD_MAX_MS);
                last.end_time_ms = match next_time {
                    Some(nt) if nt > last.time_ms => nt.min(last.time_ms + est),
                    _ => last.time_ms + est,
                };
            }
        }
        for w in words.iter_mut() {
            if w.end_time_ms < w.time_ms {
                w.end_time_ms = w.time_ms;
            }
        }
    }
}

/// Port of `UniversalLyricParser.parse` supporting multi-timestamp lines, `[offset:]`,
/// enhanced `<mm:ss.xxx>` word-level timestamps, inline bilingual split & same-timestamp merge.
pub fn parse_lrc(lrc_content: &str, time_tolerance_ms: u64, split_bilingual: bool) -> Vec<LyricLine> {
    if lrc_content.is_empty() {
        return Vec::new();
    }
    let normalized = lrc_content.strip_prefix('\u{feff}').unwrap_or(lrc_content);
    let mut offset_ms: i64 = 0;

    struct RawEntry {
        time_ms: u64,
        text: String,
        words: Option<Vec<LyricWord>>,
    }
    let mut raw_entries: Vec<RawEntry> = Vec::new();

    for line in normalized.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(caps) = META_TAG_RE.captures(trimmed) {
            if caps.get(1).unwrap().as_str().eq_ignore_ascii_case("offset") {
                offset_ms = caps.get(2).unwrap().as_str().trim().parse().unwrap_or(0);
            }
            continue;
        }
        let Some(lead) = LEADING_TIME_RE.find(trimmed) else {
            continue;
        };
        let times: Vec<u64> = TIME_RE
            .captures_iter(lead.as_str())
            .map(|c| {
                parse_ms(
                    c.get(1).unwrap().as_str(),
                    c.get(2).unwrap().as_str(),
                    c.get(3).map(|x| x.as_str()),
                )
            })
            .collect();
        if times.is_empty() {
            continue;
        }

        let raw_body = TRAILING_TIME_RE
            .replace(&trimmed[lead.end()..], "")
            .trim()
            .to_string();
        let plain = WORD_TIME_RE.replace_all(&raw_body, "").trim().to_string();
        let first_time = times[0];
        let base_words = parse_enhanced_words(&raw_body, first_time);

        for t in times {
            let shifted = base_words
                .as_ref()
                .map(|w| shift_words(w, t as i64 - first_time as i64));
            raw_entries.push(RawEntry {
                time_ms: t,
                text: plain.clone(),
                words: shifted,
            });
        }
    }

    if offset_ms != 0 {
        for e in &mut raw_entries {
            e.time_ms = (e.time_ms as i64 + offset_ms).max(0) as u64;
            if let Some(ref w) = e.words {
                e.words = Some(shift_words(w, offset_ms));
            }
        }
    }

    // Stable sort by timestamp preserving same-timestamp order (original before translation)
    raw_entries.sort_by_key(|e| e.time_ms);

    let mut result: Vec<LyricLine> = Vec::with_capacity(raw_entries.len());
    for entry in raw_entries {
        if entry.text == "//" {
            continue;
        }
        let (orig, tr) = if split_bilingual {
            split_inline(&entry.text)
        } else {
            (entry.text.clone(), None)
        };
        let line_words = match (entry.words, !orig.is_empty()) {
            (Some(w), true) => {
                if tr.is_some() {
                    slice_words_by_chars(&w, orig.chars().count())
                } else {
                    w
                }
            }
            _ => Vec::new(),
        };

        let cur = LyricLine {
            time_ms: entry.time_ms,
            text: orig,
            translation: tr,
            words: line_words,
            is_static: false,
        };

        let cur_credit = is_credit_line(&cur.text)
            || cur
                .translation
                .as_deref()
                .map(is_credit_line)
                .unwrap_or(false);
        if cur_credit {
            result.push(cur);
            continue;
        }

        // Look back within time_tolerance_ms for a mergeable bilingual pair
        let mut merge_idx: Option<usize> = None;
        for i in (0..result.len()).rev() {
            let cand = &result[i];
            if cand.time_ms.abs_diff(cur.time_ms) > time_tolerance_ms {
                break;
            }
            if is_credit_line(&cand.text) {
                continue;
            }
            let can_merge = if cand.text.is_empty() && !cur.text.is_empty() {
                true
            } else if !cand.text.is_empty() && cur.text.is_empty() {
                true
            } else if !cand.text.is_empty()
                && cand.translation.is_none()
                && !cur.text.is_empty()
                && cur.translation.is_none()
            {
                let ends_colon = cand.text.trim_end().ends_with(':') || cand.text.trim_end().ends_with('：');
                let cur_colon = cur.text.trim_end().ends_with(':') || cur.text.trim_end().ends_with('：');
                let words_ended_before = cand
                    .words
                    .last()
                    .map(|lw| lw.end_time_ms > cand.time_ms && lw.end_time_ms <= cur.time_ms)
                    .unwrap_or(false);
                !(ends_colon && !cur_colon) && !words_ended_before
            } else {
                false
            };
            if can_merge {
                merge_idx = Some(i);
            }
            break;
        }

        if let Some(idx) = merge_idx {
            if result[idx].text.is_empty() && !cur.text.is_empty() {
                result[idx] = cur;
            } else if !result[idx].text.is_empty() && cur.text.is_empty() {
                // Skip empty duplicate
            } else if result[idx].text != cur.text {
                result[idx].translation = Some(cur.text);
            }
            continue;
        }

        result.push(cur);
    }

    result.retain(|l| !l.text.is_empty() || l.translation.as_ref().map(|t| !t.is_empty()).unwrap_or(false));
    finalize_words_timeline(&mut result);
    result
}

/// Parse NetEase YRC word-by-word lyrics (`[startMs,durMs](wStart,wDur,0)text...`).
pub fn parse_yrc(yrc_content: &str) -> Vec<LyricLine> {
    let mut lines = Vec::new();
    for raw_line in yrc_content.lines() {
        let trimmed = raw_line.trim();
        let Some(caps) = YRC_LINE_RE.captures(trimmed) else {
            continue;
        };
        let line_start: u64 = caps.get(1).unwrap().as_str().parse().unwrap_or(0);
        let body = caps.get(3).unwrap().as_str();
        let mut words = Vec::new();
        let mut full_text = String::new();

        for wcap in YRC_WORD_RE.captures_iter(body) {
            let ws: u64 = wcap.get(1).unwrap().as_str().parse().unwrap_or(line_start);
            let wd: u64 = wcap.get(2).unwrap().as_str().parse().unwrap_or(0);
            let txt = wcap.get(3).unwrap().as_str();
            if txt.is_empty() {
                continue;
            }
            full_text.push_str(txt);
            words.push(LyricWord {
                time_ms: ws,
                end_time_ms: ws.saturating_add(wd),
                text: txt.to_string(),
            });
        }

        let trimmed_text = full_text.trim().to_string();
        if trimmed_text.is_empty() || trimmed_text == "//" {
            continue;
        }
        lines.push(LyricLine {
            time_ms: line_start,
            text: trimmed_text,
            translation: None,
            words,
            is_static: false,
        });
    }
    lines.sort_by_key(|l| l.time_ms);
    finalize_words_timeline(&mut lines);
    lines
}

/// Merge a separate translation LRC track (e.g., NetEase `tlyric` or QQ Music `trans`) into primary lyrics.
pub fn merge_separate_translation(
    primary: &mut [LyricLine],
    translations: &[LyricLine],
    tolerance_ms: u64,
) {
    for tr in translations {
        if tr.text.trim().is_empty() || tr.text.trim() == "//" {
            continue;
        }
        let mut best_idx: Option<usize> = None;
        let mut best_diff = u64::MAX;
        for (idx, line) in primary.iter().enumerate() {
            let diff = line.time_ms.abs_diff(tr.time_ms);
            if diff <= tolerance_ms && diff < best_diff && line.translation.is_none() {
                best_diff = diff;
                best_idx = Some(idx);
            }
        }
        if let Some(idx) = best_idx {
            if primary[idx].text != tr.text {
                primary[idx].translation = Some(tr.text.clone());
            }
        }
    }
}

/// Binary search for active lyric line index at `position_ms`.
pub fn active_lyric_index(lines: &[LyricLine], position_ms: u64) -> i32 {
    if lines.is_empty() || lines[0].is_static || position_ms < lines[0].time_ms {
        return -1;
    }
    let mut low = 0usize;
    let mut high = lines.len() - 1;
    let mut res = 0usize;
    while low <= high {
        let mid = low + (high - low) / 2;
        if lines[mid].time_ms <= position_ms {
            res = mid;
            low = mid + 1;
        } else {
            if mid == 0 {
                break;
            }
            high = mid - 1;
        }
    }
    res as i32
}
