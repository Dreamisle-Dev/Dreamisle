use std::collections::{HashMap, HashSet};

use once_cell::sync::Lazy;
use regex::Regex;
use serde::Deserialize;

use crate::models::LyricLine;

#[derive(Deserialize)]
struct CategorizedList {
    categories: HashMap<String, Vec<String>>,
}

#[derive(Deserialize)]
struct ExclusionsJson {
    #[serde(rename = "emptyColonCue", default)]
    empty_colon_cue: Vec<String>,
    #[serde(rename = "cnAltDelim", default)]
    cn_alt_delim: Vec<String>,
    #[serde(rename = "enPipeEq", default)]
    en_pipe_eq: Vec<String>,
    #[serde(rename = "bracketTagCue", default)]
    bracket_tag_cue: Vec<String>,
}

#[derive(Deserialize)]
struct PlatformsJson {
    #[serde(default)]
    names: Vec<String>,
    #[serde(rename = "noticeKeywords", default)]
    notice_keywords: Vec<String>,
    #[serde(rename = "reverseNoticeKeywords", default)]
    reverse_notice_keywords: Vec<String>,
}

#[derive(Deserialize)]
struct SpaceCreditsJson {
    #[serde(rename = "cnSpaceLabels", default)]
    cn_space_labels: Vec<String>,
    #[serde(rename = "cnOrdinalInstruments", default)]
    cn_ordinal_instruments: Vec<String>,
    #[serde(rename = "enPlayedInstruments", default)]
    en_played_instruments: Vec<String>,
    #[serde(rename = "emptyColonOrgSuffixes", default)]
    empty_colon_org_suffixes: Vec<String>,
    #[serde(rename = "wrapConnectors", default)]
    wrap_connectors: Vec<String>,
}

#[derive(Deserialize)]
struct SpecialPatternItem {
    pattern: String,
    #[serde(default)]
    flags: String,
}

#[derive(Deserialize)]
struct SpecialPatternsJson {
    patterns: Vec<SpecialPatternItem>,
}

fn flatten_categories(json_str: &str) -> Vec<String> {
    serde_json::from_str::<CategorizedList>(json_str)
        .map(|c| c.categories.into_values().flatten().collect())
        .unwrap_or_default()
}

fn unique_longest_first(items: &[String]) -> String {
    let mut set: Vec<String> = items
        .iter()
        .filter(|s| !s.is_empty())
        .cloned()
        .collect::<HashSet<_>>()
        .into_iter()
        .collect();
    set.sort_by(|a, b| b.chars().count().cmp(&a.chars().count()).then_with(|| a.cmp(b)));
    set.into_iter()
        .map(|s| regex::escape(&s))
        .collect::<Vec<_>>()
        .join("|")
}

fn compile_re(pat: &str, case_insensitive: bool) -> Option<Regex> {
    if pat.is_empty() {
        return None;
    }
    // Convert simple JS lookaheads `(?=...)` to non-capturing `(?:...)` for full-line `.is_match()` parity.
    let adapted = pat.replace("(?=", "(?:");
    let full = if case_insensitive {
        format!("(?i){adapted}")
    } else {
        adapted
    };
    Regex::new(&full).ok()
}

struct CreditMatcher {
    cn_one_label: Option<Regex>,
    en_one_label: Option<Regex>,
    credit_suffix: Option<Regex>,
    cn_short_compound: Regex,
    en_played: Option<Regex>,
    cn_space_credit: Option<Regex>,
    cn_ordinal_instrument: Option<Regex>,
    empty_org_tail: Option<Regex>,
    leading_platform_tag: Option<Regex>,
    special_rules: Vec<Regex>,
    wrap_connector: Option<Regex>,
    empty_colon_cue: HashSet<String>,
    cn_alt_delim: HashSet<String>,
    en_pipe_eq: HashSet<String>,
    bracket_tag_cue: HashSet<String>,
}

static MATCHER: Lazy<CreditMatcher> = Lazy::new(|| {
    let mut cjk_labels = flatten_categories(include_str!("rules/labels-zh.json"));
    cjk_labels.extend(flatten_categories(include_str!("rules/labels-ja.json")));
    cjk_labels.extend(flatten_categories(include_str!("rules/labels-ko.json")));
    let en_labels = flatten_categories(include_str!("rules/labels-en.json"));
    let zh_suffixes = flatten_categories(include_str!("rules/suffixes-zh.json"));
    let en_suffixes = flatten_categories(include_str!("rules/suffixes-en.json"));

    let exclusions: ExclusionsJson =
        serde_json::from_str(include_str!("rules/exclusions.json")).unwrap_or(ExclusionsJson {
            empty_colon_cue: vec![],
            cn_alt_delim: vec![],
            en_pipe_eq: vec![],
            bracket_tag_cue: vec![],
        });
    let platforms: PlatformsJson =
        serde_json::from_str(include_str!("rules/platforms.json")).unwrap_or(PlatformsJson {
            names: vec![],
            notice_keywords: vec![],
            reverse_notice_keywords: vec![],
        });
    let space: SpaceCreditsJson =
        serde_json::from_str(include_str!("rules/space-credits.json")).unwrap_or(SpaceCreditsJson {
            cn_space_labels: vec![],
            cn_ordinal_instruments: vec![],
            en_played_instruments: vec![],
            empty_colon_org_suffixes: vec![],
            wrap_connectors: vec![],
        });
    let specials: SpecialPatternsJson =
        serde_json::from_str(include_str!("rules/special-patterns.json"))
            .unwrap_or(SpecialPatternsJson { patterns: vec![] });

    let cn_pat = unique_longest_first(&cjk_labels);
    let en_pat = unique_longest_first(&en_labels);
    let mut all_suffixes = zh_suffixes;
    all_suffixes.extend(en_suffixes);
    let suffix_pat = unique_longest_first(&all_suffixes);

    let cn_one_label = compile_re(&format!("^(?:{cn_pat})"), true);
    let en_one_label = compile_re(&format!("^(?:{en_pat})(?:\\(s\\))?\\b"), true);
    let credit_suffix = compile_re(&format!("(?:{suffix_pat})$"), true);

    let cn_short_compound = Regex::new(
        r"^(?:词|詞|曲|编|編|录|錄)(?:\s*[/／、&＆+＋]\s*(?:词|詞|曲|编|編|录|錄|混|唱|制|製|和|伴|修|配))+\s*(?:[:：]|[-–—｜|=]\s*\S)",
    )
    .unwrap();

    let en_played_pat = unique_longest_first(&space.en_played_instruments);
    let en_played = compile_re(&format!("^(?:{en_played_pat})\\s+played\\s+by\\b"), true);

    let cn_space_pat = unique_longest_first(&space.cn_space_labels);
    let cn_space_credit = compile_re(&format!("^(?:{cn_space_pat})\\s+[^\\s:：]"), false);

    let cn_ord_pat = unique_longest_first(&space.cn_ordinal_instruments);
    let cn_ordinal_instrument = compile_re(
        &format!("^(?:第[一二三四五六七八九十百零〇0-9]+|首席)\\s*(?:{cn_ord_pat})\\s*手?\\s*[:：]"),
        false,
    );

    let empty_org_pat = unique_longest_first(&space.empty_colon_org_suffixes);
    let empty_org_tail = compile_re(&format!("(?:{empty_org_pat})$"), false);

    let plat_pat = unique_longest_first(&platforms.names);
    let notice_pat = unique_longest_first(&platforms.notice_keywords);
    let rev_pat = unique_longest_first(&platforms.reverse_notice_keywords);
    let leading_platform_tag = compile_re(
        &format!(r"^(?:[『「【〖\[(（]\s*(?:{plat_pat})\s*[』」】〗\])）]\s*(?:[-–—:：|｜]\s*)?|(?:{plat_pat})\s*[-–—:：|｜]\s*)"),
        true,
    );

    let mut special_rules = Vec::new();
    for item in specials.patterns {
        let ci = item.flags.contains('i');
        if let Some(re) = compile_re(&item.pattern, ci) {
            special_rules.push(re);
        }
    }
    if !plat_pat.is_empty() {
        if !notice_pat.is_empty() {
            if let Some(re) = compile_re(&format!("(?:{plat_pat}).{{0,160}}?(?:{notice_pat})"), true) {
                special_rules.push(re);
            }
        }
        if !rev_pat.is_empty() {
            if let Some(re) = compile_re(&format!("(?:{rev_pat}).{{0,160}}?(?:{plat_pat})"), true) {
                special_rules.push(re);
            }
        }
        if let Some(re) = compile_re(
            &format!(r"^[\s『「【\[]*(?:{plat_pat})(?:[·・\-]\s*[^』」】\]\r\n]{{1,16}})?[\s』」】\]]*$"),
            true,
        ) {
            special_rules.push(re);
        }
        if let Some(re) = compile_re(&format!(r"^[\s『「【\[]*(?:{plat_pat})人[\s』」】\]]*$"), true) {
            special_rules.push(re);
        }
    }

    let wrap_pat = unique_longest_first(&space.wrap_connectors);
    let wrap_connector = compile_re(&format!("^(?:{wrap_pat})$"), false);

    let to_lower_set = |v: Vec<String>| v.into_iter().map(|s| s.to_lowercase()).collect();

    CreditMatcher {
        cn_one_label,
        en_one_label,
        credit_suffix,
        cn_short_compound,
        en_played,
        cn_space_credit,
        cn_ordinal_instrument,
        empty_org_tail,
        leading_platform_tag,
        special_rules,
        wrap_connector,
        empty_colon_cue: to_lower_set(exclusions.empty_colon_cue),
        cn_alt_delim: to_lower_set(exclusions.cn_alt_delim),
        en_pipe_eq: to_lower_set(exclusions.en_pipe_eq),
        bracket_tag_cue: to_lower_set(exclusions.bracket_tag_cue),
    }
});

static LEADING_BULLET_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^[※★☆•·●○◆◇■□▲△▶►]+\s*").unwrap());
static EN_SEP_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^(?:\s*(?:[,/&+]|\band\b)\s*|\s+)").unwrap());
static CHAIN_SEP_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^(?:\s*(?:[/／、&＆,，+＋]|及|与|與|\band\b)\s*|\s+和\s+|\s+)").unwrap());
static LABEL_PAREN_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^\s*(?:[（(][^（）()\r\n]{1,40}[）)]|\[[^\[\]\r\n]{1,40}\]|【[^【】\r\n]{1,40}】)").unwrap());
static EN_LABEL_END_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^\s*(?:[:：]|[-–—])").unwrap());
static EN_BY_END_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?i)^\s+by\b").unwrap());
static EN_AT_END_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)^(?:recorded|mixed|mastered|produced|arranged|engineered|conducted)\s+at\b")
        .unwrap()
});
static LEADING_BRACKET_LABEL_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"^([（(【\[「『])\s*([^（）()【】\[\]「」『』\r\n]{1,40})\s*([）)】\]」』])\s*(?:[:：\-–—｜|=]\s*)?(\S.*)$")
        .unwrap()
});
static COLON_SPLIT_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^([^：:\r\n]{1,80})[：:](?:\s*(\S.*))?$").unwrap());
static SLASH_NAME_LIST_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"^(?:[^\s/、，,。！？!?]{1,14}\s*[/、]\s*){2,}[^\s/、，,。！？!?]{1,14}$").unwrap()
});

fn matching_close(open: char) -> Option<char> {
    match open {
        '（' => Some('）'),
        '(' => Some(')'),
        '【' => Some('】'),
        '〖' => Some('〗'),
        '[' => Some(']'),
        '「' => Some('」'),
        '『' => Some('』'),
        _ => None,
    }
}

fn unwrap_brackets(text: &str) -> String {
    let mut cur = text.trim().to_string();
    loop {
        let mut chars = cur.chars();
        let (Some(first), Some(last)) = (chars.next(), cur.chars().last()) else {
            break;
        };
        if cur.chars().count() < 2 || matching_close(first) != Some(last) {
            break;
        }
        let inner = &cur[first.len_utf8()..cur.len() - last.len_utf8()];
        cur = inner.trim().to_string();
    }
    cur
}

fn match_label_chain(m: &CreditMatcher, candidate: &str) -> bool {
    let mut rest = candidate;
    let mut token_count = 0usize;
    let mut has_cn = false;
    let mut has_en = false;
    let mut last_lower: String;
    let mut last_is_cn: bool;
    let mut used_bare_ws = false;

    while !rest.is_empty() {
        let cn_m = m.cn_one_label.as_ref().and_then(|r| r.find(rest));
        let en_m = m.en_one_label.as_ref().and_then(|r| r.find(rest));

        let (len, tok, is_cn) = match (cn_m, en_m) {
            (Some(c), Some(e)) if c.end() >= e.end() => (c.end(), c.as_str(), true),
            (Some(c), None) => (c.end(), c.as_str(), true),
            (_, Some(e)) => (e.end(), e.as_str(), false),
            (None, None) => return false,
        };

        token_count += 1;
        if is_cn {
            has_cn = true;
        } else {
            has_en = true;
        }
        last_lower = tok.to_lowercase();
        last_is_cn = is_cn;
        rest = &rest[len..];

        let mut has_paren = false;
        if let Some(pm) = LABEL_PAREN_RE.find(rest) {
            has_paren = true;
            rest = &rest[pm.end()..];
        }

        if rest.trim().is_empty() {
            return has_cn && !has_en && !used_bare_ws && !has_paren;
        }

        let trimmed = rest.trim_start();
        if trimmed.starts_with(':') || trimmed.starts_with('：') {
            let after_colon = trimmed.chars().skip(1).collect::<String>();
            if token_count == 1
                && m.empty_colon_cue.contains(&last_lower)
                && after_colon.trim().is_empty()
            {
                return false;
            }
            return true;
        }

        if let Some(first_ch) = trimmed.chars().next() {
            if matches!(first_ch, '-' | '–' | '—' | '｜' | '|' | '=') {
                let after_sym = &trimmed[first_ch.len_utf8()..];
                if !after_sym.trim().is_empty() {
                    if first_ch == '|' && rest.starts_with(char::is_whitespace) && after_sym.starts_with(char::is_whitespace) {
                        if has_cn && !has_en && token_count == 1 && !m.cn_alt_delim.contains(&last_lower) {
                            return true;
                        }
                    } else if matches!(first_ch, '=' | '｜' | '|') {
                        let single_cn_ex = token_count == 1 && last_is_cn && m.cn_alt_delim.contains(&last_lower);
                        let single_en_ex = token_count == 1 && !last_is_cn && m.en_pipe_eq.contains(&last_lower);
                        if !single_cn_ex && !single_en_ex {
                            return true;
                        }
                    } else {
                        if has_en && !has_cn {
                            return true;
                        }
                        if !(token_count == 1 && last_is_cn && m.cn_alt_delim.contains(&last_lower)) {
                            return true;
                        }
                    }
                }
            }
        }

        if let Some(sep) = CHAIN_SEP_RE.find(rest) {
            if sep.as_str().chars().all(char::is_whitespace) {
                used_bare_ws = true;
            }
            rest = &rest[sep.end()..];
        } else {
            return false;
        }
    }
    false
}

fn match_en_chain(m: &CreditMatcher, candidate: &str, tail_re: &Regex) -> bool {
    let Some(en_re) = m.en_one_label.as_ref() else {
        return false;
    };
    let Some(first) = en_re.find(candidate) else {
        return false;
    };
    let mut rest = &candidate[first.end()..];
    while !rest.is_empty() {
        if tail_re.is_match(rest) {
            return true;
        }
        let Some(sep) = EN_SEP_RE.find(rest) else {
            return false;
        };
        let after = &rest[sep.end()..];
        let Some(next) = en_re.find(after) else {
            return false;
        };
        rest = &after[next.end()..];
    }
    false
}

fn is_en_at_line(m: &CreditMatcher, candidate: &str) -> bool {
    let mut rest = candidate;
    while !rest.is_empty() {
        if EN_AT_END_RE.is_match(rest) {
            return true;
        }
        let Some(tok) = m.en_one_label.as_ref().and_then(|r| r.find(rest)) else {
            return false;
        };
        let after = &rest[tok.end()..];
        let Some(sep) = EN_SEP_RE.find(after) else {
            return false;
        };
        rest = &after[sep.end()..];
    }
    false
}

fn match_bracketed_label(m: &CreditMatcher, candidate: &str) -> bool {
    let Some(caps) = LEADING_BRACKET_LABEL_RE.captures(candidate) else {
        return false;
    };
    let open = caps.get(1).and_then(|x| x.as_str().chars().next());
    let close = caps.get(3).and_then(|x| x.as_str().chars().next());
    if open.and_then(matching_close) != close {
        return false;
    }
    let tag = caps.get(2).map(|x| x.as_str().trim()).unwrap_or("");
    if tag.is_empty() || m.bracket_tag_cue.contains(&tag.to_lowercase()) {
        return false;
    }
    let val = caps.get(4).map(|x| x.as_str()).unwrap_or("");
    let synthetic = format!("{tag}: {val}");
    match_label_chain(m, &synthetic)
        || m.cn_short_compound.is_match(&synthetic)
        || m.cn_ordinal_instrument
            .as_ref()
            .map(|r| r.is_match(&synthetic))
            .unwrap_or(false)
}

fn has_credit_suffix(m: &CreditMatcher, candidate: &str) -> bool {
    let Some(caps) = COLON_SPLIT_RE.captures(candidate) else {
        return false;
    };
    let raw = caps.get(1).map(|x| x.as_str().trim()).unwrap_or("");
    if raw.is_empty() {
        return false;
    }
    if caps.get(2).is_none() {
        return m
            .empty_org_tail
            .as_ref()
            .map(|r| r.is_match(raw))
            .unwrap_or(false);
    }
    m.credit_suffix
        .as_ref()
        .map(|r| r.is_match(raw))
        .unwrap_or(false)
}

pub fn is_credit_line(text: &str) -> bool {
    let cleaned: String = text
        .chars()
        .filter_map(|c| match c {
            '\u{00a0}' => Some(' '),
            '\u{200b}' | '\u{200c}' | '\u{200e}' | '\u{200f}' | '\u{2060}' | '\u{feff}'
            | '\u{00ad}' => None,
            other => Some(other),
        })
        .collect();
    let trimmed = cleaned.trim_start_matches('/').trim();
    if trimmed.is_empty() {
        return false;
    }
    let scan: String = trimmed.chars().take(1000).collect();

    let mut candidates = vec![scan.clone()];
    let unwrapped = unwrap_brackets(&scan);
    if unwrapped != scan && !unwrapped.is_empty() {
        candidates.push(unwrapped);
    }

    let m = &*MATCHER;
    let base_len = candidates.len();
    for i in 0..base_len {
        let no_bullet = LEADING_BULLET_RE.replace(&candidates[i], "").trim().to_string();
        if !no_bullet.is_empty() && !candidates.contains(&no_bullet) {
            candidates.push(no_bullet.clone());
        }
        if let Some(ref re) = m.leading_platform_tag {
            let no_plat = re.replace(&no_bullet, "").trim().to_string();
            if !no_plat.is_empty() && !candidates.contains(&no_plat) {
                candidates.push(no_plat);
            }
        }
    }

    for cand in &candidates {
        if m.special_rules.iter().any(|r| r.is_match(cand)) {
            return true;
        }
        if match_label_chain(m, cand) {
            return true;
        }
        if m.cn_short_compound.is_match(cand) {
            return true;
        }
        if match_en_chain(m, cand, &EN_LABEL_END_RE) {
            return true;
        }
        if match_en_chain(m, cand, &EN_BY_END_RE) {
            return true;
        }
        if is_en_at_line(m, cand) {
            return true;
        }
        if m.en_played.as_ref().map(|r| r.is_match(cand)).unwrap_or(false) {
            return true;
        }
        if m.cn_ordinal_instrument
            .as_ref()
            .map(|r| r.is_match(cand))
            .unwrap_or(false)
        {
            return true;
        }
        if m.cn_space_credit
            .as_ref()
            .map(|r| r.is_match(cand))
            .unwrap_or(false)
        {
            return true;
        }
        if match_bracketed_label(m, cand) {
            return true;
        }
        if has_credit_suffix(m, cand) {
            return true;
        }
    }
    false
}

fn is_song_header_line(text: &str, title: Option<&str>, artist: Option<&str>) -> bool {
    let t = title.unwrap_or("").trim().to_lowercase();
    let a = artist.unwrap_or("").trim().to_lowercase();
    if t.is_empty() {
        return false;
    }
    let line = text.trim().to_lowercase();
    if line == t {
        return true;
    }
    if !a.is_empty() {
        for sep in [" - ", " — ", " – ", "-", "—", "–", " / "] {
            if line == format!("{t}{sep}{a}") || line == format!("{a}{sep}{t}") {
                return true;
            }
        }
    }
    false
}

/// Multi-line context credit & opening song-header stripper (ported from `lyrics-without-credits`).
pub fn strip_credit_and_header_lines(
    lines: Vec<LyricLine>,
    track_title: Option<&str>,
    track_artist: Option<&str>,
) -> Vec<LyricLine> {
    if lines.is_empty() {
        return lines;
    }
    let m = &*MATCHER;
    let mut cleaned = Vec::with_capacity(lines.len());
    let mut prev_was_credit = false;
    let mut prev_was_empty_colon = false;

    for i in 0..lines.len() {
        let line = &lines[i];
        let text = line.text.trim();

        // Strip opening title/artist header line within first 2 lines
        if i < 2 && is_song_header_line(text, track_title, track_artist) {
            prev_was_credit = true;
            prev_was_empty_colon = false;
            continue;
        }

        if is_credit_line(text) {
            prev_was_credit = true;
            prev_was_empty_colon = text.ends_with(':') || text.ends_with('：');
            continue;
        }

        if prev_was_empty_colon && !text.is_empty() && SLASH_NAME_LIST_RE.is_match(text) {
            prev_was_credit = true;
            continue;
        }

        if prev_was_credit
            && !text.is_empty()
            && m.wrap_connector
                .as_ref()
                .map(|r| r.is_match(text))
                .unwrap_or(false)
        {
            if let Some(next) = lines.get(i + 1) {
                if is_credit_line(next.text.trim()) {
                    prev_was_credit = true;
                    prev_was_empty_colon = false;
                    continue;
                }
            }
        }

        prev_was_credit = false;
        prev_was_empty_colon = false;

        let mut kept = line.clone();
        if let Some(ref tr) = kept.translation {
            if is_credit_line(tr.trim()) {
                kept.translation = None;
            }
        }
        if kept.text.trim().is_empty() && kept.translation.is_none() {
            continue;
        }
        cleaned.push(kept);
    }

    cleaned
}
