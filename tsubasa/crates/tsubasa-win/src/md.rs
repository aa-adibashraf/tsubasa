//! An agent's Markdown as text to show (tsubasa_agent_chat.mm's RenderMarkdown): headings, nested
//! and numbered lists, quotes, code blocks, tables (a row a line), rules, and inline bold, italic,
//! code, strikethrough and links. Read once, laid out for a width, then drawn.

use windows::Win32::Graphics::Direct2D::{D2D1_DRAW_TEXT_OPTIONS_NONE, ID2D1SolidColorBrush};
use windows::Win32::Graphics::DirectWrite::*;
use windows::core::PCWSTR;

use crate::gfx::{Align, C, Font, Gfx, R};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Kind {
    #[default]
    Para,
    Head(u8),
    Code,
    Quote,
    /// How deep, and its number (0: a bullet).
    Item(u8, u32),
    Row,
    Rule,
}

/// Styles over a part of the text (in UTF-16 units, as DirectWrite counts).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Span {
    pub at: u32,
    pub len: u32,
    pub bold: bool,
    pub italic: bool,
    pub code: bool,
    pub strike: bool,
    pub link: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Block {
    pub kind: Kind,
    pub text: String,
    pub spans: Vec<Span>,
}

fn units(s: &str) -> u32 { s.encode_utf16().count() as u32 }

/// A line's inline marks taken out, into spans.
fn inline(src: &str, out: &mut Block) {
    fn go(s: &[char], style: &Span, out: &mut Block) {
        let find = |from: usize, mark: &[char]| (from..s.len().saturating_sub(mark.len() - 1)).find(|i| s[*i..].starts_with(mark));
        let put = |t: &str, style: &Span, out: &mut Block| {
            let at = units(&out.text);
            out.text.push_str(t);
            if style.bold || style.italic || style.code || style.strike || style.link.is_some() {
                out.spans.push(Span { at, len: units(t), ..style.clone() });
            }
        };
        let mut i = 0;
        let mut plain = String::new();
        while i < s.len() {
            let c = s[i];
            let word = |j: usize| s.get(j).is_some_and(|c| c.is_alphanumeric());
            if c == '\\' && s.get(i + 1).is_some_and(|c| c.is_ascii_punctuation()) {
                plain.push(s[i + 1]);
                i += 2;
                continue;
            }
            // `code`, with as many ticks at its end.
            if c == '`' {
                let n = s[i..].iter().take_while(|c| **c == '`').count();
                if let Some(end) = find(i + n, &vec!['`'; n]) {
                    put(&std::mem::take(&mut plain), style, out);
                    let t: String = s[i + n..end].iter().collect();
                    put(t.trim_matches(|c| c == ' ' && n > 1), &Span { code: true, ..style.clone() }, out);
                    i = end + n;
                    continue;
                }
                plain.extend(std::iter::repeat_n('`', n));
                i += n;
                continue;
            }
            let mut marked = None;
            if s[i..].starts_with(&['*', '*']) || (s[i..].starts_with(&['_', '_']) && !(i > 0 && word(i - 1))) {
                // (Of three in a row at its end, the first closes something inside it.)
                let end = find(i + 2, &[c, c]).map(|e| e + usize::from(s.get(e + 2) == Some(&c)));
                marked = end.filter(|e| *e > i + 2).map(|e| (2, e, Span { bold: true, ..style.clone() }));
            } else if s[i..].starts_with(&['~', '~']) {
                marked = find(i + 2, &['~', '~']).filter(|e| *e > i + 2).map(|e| (2, e, Span { strike: true, ..style.clone() }));
            } else if (c == '*' || (c == '_' && !(i > 0 && word(i - 1)))) && s.get(i + 1).is_some_and(|c| !c.is_whitespace()) {
                marked = (i + 2..s.len())
                    .find(|e| s[*e] == c && !s[*e - 1].is_whitespace() && s.get(*e + 1) != Some(&c) && s[*e - 1] != c && (c == '*' || !word(*e + 1)))
                    .map(|e| (1, e, Span { italic: true, ..style.clone() }));
            }
            if let Some((n, end, st)) = marked {
                put(&std::mem::take(&mut plain), style, out);
                go(&s[i + n..end], &st, out);
                i = end + n;
                continue;
            }
            // [words](address), ![words](address) as the words.
            let open = if c == '[' { Some(i) } else if c == '!' && s.get(i + 1) == Some(&'[') { Some(i + 1) } else { None };
            if let Some(o) = open {
                let mut depth = 0;
                let close = (o..s.len()).find(|j| {
                    depth += i32::from(s[*j] == '[') - i32::from(s[*j] == ']');
                    depth == 0
                });
                if let Some(cl) = close.filter(|cl| s.get(*cl + 1) == Some(&'(')) {
                    let mut depth = 0;
                    let end = (cl + 1..s.len()).find(|j| {
                        depth += i32::from(s[*j] == '(') - i32::from(s[*j] == ')');
                        depth == 0
                    });
                    if let Some(e) = end {
                        let to: String = s[cl + 2..e].iter().collect();
                        let to = to.split_whitespace().next().unwrap_or("").trim_matches(['<', '>']).to_string();
                        put(&std::mem::take(&mut plain), style, out);
                        go(&s[o + 1..cl], &Span { link: Some(to), ..style.clone() }, out);
                        i = e + 1;
                        continue;
                    }
                }
            }
            // A bare address, or one in <>.
            let start = if c == '<' { i + 1 } else { i };
            if style.link.is_none() && !(c != '<' && i > 0 && word(i - 1)) && (s[start..].starts_with(&['h', 't', 't', 'p', ':', '/', '/']) || s[start..].starts_with(&['h', 't', 't', 'p', 's', ':', '/', '/'])) {
                let mut e = (start..s.len()).find(|j| s[*j].is_whitespace() || matches!(s[*j], '<' | '>' | '"' | '`')).unwrap_or(s.len());
                if c != '<' {
                    while e > start && (matches!(s[e - 1], '.' | ',' | ';' | ':' | '!' | '?' | '\'' | '*' | '_') || (s[e - 1] == ')' && !s[start..e].contains(&'('))) {
                        e -= 1;
                    }
                }
                let to: String = s[start..e].iter().collect();
                put(&std::mem::take(&mut plain), style, out);
                put(&to.clone(), &Span { link: Some(to), ..style.clone() }, out);
                i = if c == '<' && s.get(e) == Some(&'>') { e + 1 } else { e };
                continue;
            }
            plain.push(c);
            i += 1;
        }
        put(&plain, style, out);
    }
    let chars: Vec<char> = src.chars().collect();
    go(&chars, &Span::default(), out);
}

fn block(kind: Kind, src: &str) -> Block {
    let mut b = Block { kind, ..Block::default() };
    inline(src, &mut b);
    b
}

/// A list line's mark: how far it's in, its number (0: a bullet), what follows.
fn item(line: &str) -> Option<(usize, u32, &str)> {
    let t = line.trim_start();
    let pad: usize = line[..line.len() - t.len()].chars().map(|c| if c == '\t' { 4 } else { 1 }).sum();
    if let Some(rest) = t.strip_prefix(['-', '*', '+', '\u{2022}']) {
        return rest.starts_with([' ', '\t']).then(|| (pad, 0, rest.trim_start()));
    }
    let n = t.bytes().take_while(u8::is_ascii_digit).count();
    let rest = t.get(n..)?.strip_prefix(['.', ')'])?;
    (n > 0 && n < 9 && rest.starts_with([' ', '\t'])).then(|| (pad, t[..n].parse().unwrap_or(1).max(1), rest.trim_start()))
}

fn rule(t: &str) -> bool { t.len() >= 3 && ['-', '*', '_'].iter().any(|c| t.chars().all(|x| x == *c || x == ' ') && t.chars().filter(|x| x == c).count() >= 3) }

fn cells(t: &str) -> Vec<String> {
    let t = t.trim().trim_start_matches('|');
    let t = t.strip_suffix('|').unwrap_or(t);
    let mut out = vec![String::new()];
    let mut esc = false;
    for c in t.chars() {
        if c == '|' && !esc {
            out.push(String::new());
        } else {
            out.last_mut().unwrap().push(c);
        }
        esc = c == '\\' && !esc;
    }
    out.iter().map(|c| c.trim().to_string()).collect()
}

pub fn read(md: &str) -> Vec<Block> {
    let lines: Vec<&str> = md.lines().collect();
    let mut out: Vec<Block> = vec![];
    let mut para = String::new();
    let mut kind = Kind::Para;
    // How far in each list open now is.
    let mut depth: Vec<usize> = vec![];
    let mut i = 0;
    let end = |para: &mut String, kind: &mut Kind, out: &mut Vec<Block>| {
        if !para.is_empty() {
            out.push(block(*kind, para));
            para.clear();
        }
        *kind = Kind::Para;
    };
    while i < lines.len() {
        let (line, t) = (lines[i], lines[i].trim());
        i += 1;
        if t.is_empty() {
            end(&mut para, &mut kind, &mut out);
            continue;
        }
        if let Some(fence) = ["```", "~~~"].iter().find(|f| t.starts_with(**f)) {
            end(&mut para, &mut kind, &mut out);
            let pad = line.len() - line.trim_start().len();
            let mut code = vec![];
            while i < lines.len() && !lines[i].trim().starts_with(fence) {
                let l = lines[i];
                code.push(l.get(pad.min(l.len() - l.trim_start().len())..).unwrap_or(l));
                i += 1;
            }
            i += 1;
            out.push(Block { kind: Kind::Code, text: code.join("\n").replace('\t', "    "), spans: vec![] });
            continue;
        }
        let hashes = t.bytes().take_while(|b| *b == b'#').count();
        if (1..=6).contains(&hashes) && t[hashes..].starts_with(' ') {
            end(&mut para, &mut kind, &mut out);
            depth.clear();
            out.push(block(Kind::Head(hashes as u8), t[hashes..].trim().trim_end_matches('#').trim_end()));
            continue;
        }
        if rule(t) {
            end(&mut para, &mut kind, &mut out);
            depth.clear();
            out.push(Block { kind: Kind::Rule, ..Block::default() });
            continue;
        }
        if let Some((pad, n, rest)) = item(line) {
            end(&mut para, &mut kind, &mut out);
            while depth.last().is_some_and(|d| *d > pad) {
                depth.pop();
            }
            if depth.last().is_none_or(|d| pad > *d + 1) {
                depth.push(pad);
            }
            kind = Kind::Item(depth.len().clamp(1, 6) as u8, n);
            // A task's box.
            para = match rest.get(..4) {
                Some("[ ] ") => format!("\u{2610} {}", &rest[4..]),
                Some("[x] " | "[X] ") => format!("\u{2611} {}", &rest[4..]),
                _ => rest.to_string(),
            };
            continue;
        }
        if let Some(q) = t.strip_prefix('>') {
            if kind != Kind::Quote {
                end(&mut para, &mut kind, &mut out);
                kind = Kind::Quote;
            } else if !para.is_empty() {
                para.push('\n');
            }
            para.push_str(q.trim());
            continue;
        }
        // A table: a row, then a line of dashes.
        let dashes = |l: &str| l.contains('-') && l.contains('|') && l.chars().all(|c| matches!(c, '|' | '-' | ':' | ' ' | '\t'));
        if t.contains('|') && lines.get(i).is_some_and(|l| dashes(l)) {
            end(&mut para, &mut kind, &mut out);
            let head = cells(t);
            out.push(block(Kind::Row, &head.iter().map(|c| if c.is_empty() { String::new() } else { format!("**{c}**") }).collect::<Vec<_>>().join("   ")));
            i += 1;
            while i < lines.len() && lines[i].contains('|') && !lines[i].trim().is_empty() {
                out.push(block(Kind::Row, &cells(lines[i]).join("   ")));
                i += 1;
            }
            continue;
        }
        if para.is_empty() && !line.starts_with([' ', '\t']) {
            depth.clear();
        }
        if !para.is_empty() {
            // A line break the writer asked for, else the paragraph runs on.
            para.push(if lines[i - 2].ends_with("  ") || lines[i - 2].ends_with('\\') { '\n' } else { ' ' });
        }
        para.push_str(t.trim_end_matches('\\'));
    }
    end(&mut para, &mut kind, &mut out);
    out
}

/// The same as plain words (a notification's).
pub fn plain(md: &str) -> String { read(md).iter().map(|b| b.text.replace('\n', " ")).filter(|t| !t.is_empty()).collect::<Vec<_>>().join(" ") }

struct Laid {
    kind: Kind,
    mark: String,
    layout: Option<IDWriteTextLayout>,
    x: f32,
    y: f32,
    h: f32,
    ink: C,
    code: Vec<R>,
    links: Vec<(R, String)>,
}

/// Markdown laid out for a width.
pub struct Doc {
    all: Vec<Laid>,
    size: f32,
    w: f32,
    pub h: f32,
}

const VIOLET: C = C(0.68, 0.58, 1.0, 1.0);

/// The boxes a part of a layout covers, from its corner.
fn boxes(l: &IDWriteTextLayout, at: u32, len: u32) -> Vec<R> {
    let mut n = 0;
    unsafe {
        let _ = l.HitTestTextRange(at, len, 0.0, 0.0, None, &mut n);
        let mut m = vec![DWRITE_HIT_TEST_METRICS::default(); n as usize];
        if l.HitTestTextRange(at, len, 0.0, 0.0, Some(&mut m), &mut n).is_err() {
            return vec![];
        }
        m.iter().map(|m| R::new(m.left, m.top, m.width, m.height)).collect()
    }
}

impl Doc {
    pub fn new(g: &Gfx, md: &str, w: f32, size: f32) -> Doc {
        let mut all = vec![];
        let mut y = 0.0f32;
        let blocks = read(md);
        for (i, b) in blocks.iter().enumerate() {
            let (mut font, mut fs, mut x, mut ink, mut before, mut after) = (Font::Ui, size, 0.0, C::white(0.9), 0.0, 8.0);
            let mut mark = String::new();
            match b.kind {
                Kind::Head(n) => {
                    font = if n <= 2 { Font::Bold } else { Font::Semi };
                    fs = size + (7.0 - 2.0 * f32::from(n)).max(0.0);
                    ink = C::white(0.97);
                    before = 4.0;
                    after = 6.0;
                }
                Kind::Code => {
                    (font, fs, x, ink, before, after) = (Font::Mono, size - 1.5, 10.0, C::white(0.86), 12.0, 16.0);
                }
                Kind::Quote => (x, ink) = (14.0, C::white(0.62)),
                Kind::Item(d, n) => {
                    x = 20.0 * f32::from(d);
                    mark = if n > 0 { format!("{n}.") } else { "\u{2022}".into() };
                    after = if matches!(blocks.get(i + 1).map(|b| b.kind), Some(Kind::Item(..))) { 4.0 } else { 8.0 };
                }
                Kind::Row => after = if matches!(blocks.get(i + 1).map(|b| b.kind), Some(Kind::Row)) { 3.0 } else { 8.0 },
                _ => {}
            }
            y += if all.is_empty() && b.kind != Kind::Code { 0.0 } else { before };
            let right = if b.kind == Kind::Code { 10.0 } else { 0.0 };
            let layout = (b.kind != Kind::Rule).then(|| g.wrapped(if b.text.is_empty() { " " } else { &b.text }, font, fs, w - x - right)).flatten();
            let (mut code, mut links, mut h) = (vec![], vec![], fs * 1.4);
            if let Some(l) = &layout {
                unsafe {
                    // The Mac's lines: a little further apart than the font's own.
                    let line = fs * if b.kind == Kind::Code { 1.4 } else { 1.42 };
                    let _ = l.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, line, line * 0.78);
                    for s in &b.spans {
                        let r = DWRITE_TEXT_RANGE { startPosition: s.at, length: s.len };
                        if s.bold {
                            let _ = l.SetFontWeight(DWRITE_FONT_WEIGHT_SEMI_BOLD, r);
                        }
                        if s.italic {
                            let _ = l.SetFontStyle(DWRITE_FONT_STYLE_ITALIC, r);
                        }
                        if s.strike {
                            let _ = l.SetStrikethrough(true, r);
                        }
                        if s.code {
                            let mono: Vec<u16> = "Cascadia Mono\0".encode_utf16().collect();
                            let _ = l.SetFontFamilyName(PCWSTR(mono.as_ptr()), r);
                            let _ = l.SetFontSize(fs - 1.0, r);
                        }
                        if s.link.is_some() {
                            if let Ok(brush) = g.ctx.CreateSolidColorBrush(&C(0.55, 0.72, 1.0, 1.0).d2d(), None) {
                                let brush: ID2D1SolidColorBrush = brush;
                                let _ = l.SetDrawingEffect(&brush, r);
                            }
                        }
                    }
                    let mut m = DWRITE_TEXT_METRICS::default();
                    let _ = l.GetMetrics(&mut m);
                    h = m.height.ceil();
                }
                for s in &b.spans {
                    if s.code {
                        code.extend(boxes(l, s.at, s.len));
                    }
                    if let Some(to) = &s.link {
                        links.extend(boxes(l, s.at, s.len).into_iter().map(|r| (r, to.clone())));
                    }
                }
            }
            all.push(Laid { kind: b.kind, mark, layout, x, y, h, ink, code, links });
            y += h + after;
        }
        Doc { all, size, w, h: (y - 8.0).max(0.0).ceil() }
    }

    /// Draws it from (x, y), only what's between `top` and `bottom`; its links, where they are.
    pub fn draw(&self, g: &Gfx, x: f32, y: f32, top: f32, bottom: f32) -> Vec<(R, String)> {
        let mut links = vec![];
        for b in &self.all {
            let at = y + b.y;
            if at > bottom || at + b.h + 12.0 < top {
                continue;
            }
            match b.kind {
                Kind::Rule => g.text("\u{B7} \u{B7} \u{B7}", R::new(x, at, self.w, b.h), Font::Ui, self.size, C::white(0.35), Align::Center),
                Kind::Code => g.round(R::new(x, at - 10.0, self.w, b.h + 20.0), 10.0, C::white(0.1)),
                Kind::Quote => g.round(R::new(x, at + 1.0, 3.0, b.h - 2.0), 1.5, C::white(0.18)),
                Kind::Item(_, n) => {
                    let r = R::new(x + b.x - 22.0, at, 20.0, self.size * 1.42);
                    let (r, ink) = if n > 0 { (R::new(r.x - 6.0, r.y, 22.0, r.h), C::white(0.6)) } else { (R::new(r.x + 5.0, r.y, 12.0, r.h), VIOLET.a(0.95)) };
                    g.text(&b.mark, r, Font::Ui, self.size, ink, if n > 0 { Align::Right } else { Align::Left });
                }
                _ => {}
            }
            let Some(l) = &b.layout else { continue };
            for r in &b.code {
                g.round(R::new(x + b.x + r.x - 1.0, at + r.y + 1.0, r.w + 2.0, r.h - 2.0), 4.0, C::white(0.1));
            }
            unsafe {
                g.ctx.DrawTextLayout(windows_numerics::Vector2 { X: x + b.x, Y: at }, l, g.brush(b.ink), D2D1_DRAW_TEXT_OPTIONS_NONE);
            }
            links.extend(b.links.iter().map(|(r, to)| (R::new(x + b.x + r.x, at + r.y, r.w, r.h), to.clone())));
        }
        links
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_are_told_apart() {
        let b = read("# Hi there\nSome *words* on\ntwo lines.\n\n- one\n  - inner\n- two\n\n1. first\n2. second\n\n> said\n> more\n\n```rust\nfn a() {}\n```\n---\n| A | B |\n|---|---|\n| 1 | 2 |\n");
        let kinds: Vec<Kind> = b.iter().map(|b| b.kind).collect();
        use Kind::*;
        assert_eq!(kinds, [Head(1), Para, Item(1, 0), Item(2, 0), Item(1, 0), Item(1, 1), Item(1, 2), Quote, Code, Rule, Row, Row]);
        assert_eq!((b[1].text.as_str(), b[7].text.as_str(), b[8].text.as_str(), b[11].text.as_str()), ("Some words on two lines.", "said\nmore", "fn a() {}", "1   2"));
    }

    #[test]
    fn marks_become_styles() {
        let b = &read("A **bold *both*** `co*de` ~~no~~ [a [b]](https://x.y/z_(1)) https://q.r/s. snake_case_name 2 * 3 * 4 \u{1F600}**e**")[0];
        assert_eq!(b.text, "A bold both co*de no a [b] https://q.r/s. snake_case_name 2 * 3 * 4 \u{1F600}e");
        let of = |t: &str| {
            let at = units(&b.text[..b.text.find(t).unwrap()]);
            b.spans.iter().find(|s| s.at == at && s.len == units(t)).cloned().unwrap_or_else(|| panic!("no span for {t}: {:?}", b.spans))
        };
        assert!(of("both").bold && of("both").italic && of("co*de").code && of("no").strike);
        assert_eq!((of("a [b]").link.as_deref(), of("https://q.r/s").link.as_deref()), (Some("https://x.y/z_(1)"), Some("https://q.r/s")));
        assert!(b.spans.last().is_some_and(|s| s.bold && s.len == 1));
    }

    #[test]
    fn odd_text_stays_as_it_is() {
        for t in ["**", "`", "[a](", "***", "> ", "1.", "- ", "|", "_a", "```\nopen"] {
            let _ = read(t);
        }
        assert_eq!(plain("a **b\n\n`c"), "a **b `c");
    }
}
