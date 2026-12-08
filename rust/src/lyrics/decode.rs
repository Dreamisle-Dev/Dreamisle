use encoding_rs::{BIG5, EUC_KR, GB18030, SHIFT_JIS, UTF_16BE, UTF_16LE, WINDOWS_1252};

/// Decode raw `.lrc` bytes automatically supporting UTF-8, UTF-16LE/BE BOM,
/// GB18030/GBK, Big5, Shift_JIS, EUC-KR, and Windows-1252.
pub fn decode_lyrics_bytes(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }

    // BOM checks
    if bytes.len() >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
        return String::from_utf8_lossy(&bytes[3..]).into_owned();
    }
    if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
        let (s, _, _) = UTF_16LE.decode(&bytes[2..]);
        return s.into_owned();
    }
    if bytes.len() >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
        let (s, _, _) = UTF_16BE.decode(&bytes[2..]);
        return s.into_owned();
    }

    // Valid UTF-8
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }

    // Heuristic scoring across East Asian encodings
    let candidates = [GB18030, SHIFT_JIS, BIG5, EUC_KR, WINDOWS_1252];
    let mut best_text = String::new();
    let mut best_score = i64::MIN;

    for enc in candidates {
        let (decoded, _, had_errors) = enc.decode(bytes);
        let mut score: i64 = if had_errors { -5000 } else { 0 };
        for ch in decoded.chars() {
            if ch == '\u{FFFD}' {
                score -= 50;
            } else if ('\u{4E00}'..='\u{9FFF}').contains(&ch)
                || ('\u{3040}'..='\u{30FF}').contains(&ch)
                || ('\u{AC00}'..='\u{D7AF}').contains(&ch)
            {
                score += 6;
            } else if ch.is_ascii_alphanumeric() || ch == '[' || ch == ']' || ch == ':' {
                score += 1;
            }
        }
        if score > best_score {
            best_score = score;
            best_text = decoded.into_owned();
        }
    }

    best_text
}
