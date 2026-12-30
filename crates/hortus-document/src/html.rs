//! Passive HTML in Markdown. Only consume ranges classified by pulldown-cmark.
//! All byte ranges refer to the original source, including text inside attributes.
use crate::{markdown::Kind, media::Image};
use std::ops::Range;

pub(crate) const HTML: u32 = 1 << 17;
pub(crate) const CENTER: u32 = 1 << 23;

fn entity(raw: &str) -> Option<char> {
    Some(match raw {
        "emsp" => '\u{2003}',
        "ensp" => '\u{2002}',
        "nbsp" => '\u{a0}',
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "copy" => '©',
        "reg" => '®',
        "mdash" => '—',
        "ndash" => '–',
        _ => {
            let number = raw.strip_prefix('#')?;
            let value = if let Some(hex) = number.strip_prefix(['x', 'X']) {
                u32::from_str_radix(hex, 16).ok()?
            } else {
                number.parse().ok()?
            };
            char::from_u32(value).filter(|c| !c.is_control())?
        }
    })
}

fn decode(value: &str) -> String {
    let mut out = String::new();
    for (i, part) in value.split('&').enumerate() {
        if i > 0 {
            if let Some((name, rest)) = part.split_once(';')
                && let Some(c) = entity(name)
            {
                out.push(c);
                out.push_str(rest);
                continue;
            }
            out.push('&');
        }
        out.push_str(part);
    }
    out
}

#[derive(Default)]
struct Tag {
    name: String,
    closing: bool,
    center: bool,
    src: Option<Range<usize>>,
    alt: Option<Range<usize>>,
    href: Option<Range<usize>>,
    width: Option<u32>,
}

fn tag(text: &str, start: usize, limit: usize) -> Option<(Tag, usize)> {
    let bytes = &text.as_bytes()[..limit];
    let mut i = start + 1;
    let closing = bytes.get(i) == Some(&b'/');
    i += usize::from(closing);
    let begin = i;
    while bytes.get(i).is_some_and(u8::is_ascii_alphanumeric) {
        i += 1;
    }
    if i == begin || !matches!(bytes.get(i)?, b'>' | b'/' | b' ' | b'\t' | b'\n' | b'\r') {
        return None;
    }
    let mut t = Tag {
        name: text[begin..i].to_ascii_lowercase(),
        closing,
        ..Tag::default()
    };
    loop {
        while bytes.get(i).is_some_and(u8::is_ascii_whitespace) {
            i += 1;
        }
        if bytes.get(i) == Some(&b'/') {
            i += 1;
        }
        if *bytes.get(i)? == b'>' {
            return Some((t, i + 1));
        }
        let key = i;
        while bytes
            .get(i)
            .is_some_and(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b':' | b'_'))
        {
            i += 1;
        }
        if key == i {
            return None;
        }
        let key = text[key..i].to_ascii_lowercase();
        while bytes.get(i).is_some_and(u8::is_ascii_whitespace) {
            i += 1;
        }
        if *bytes.get(i)? != b'=' {
            continue;
        }
        i += 1;
        while bytes.get(i).is_some_and(u8::is_ascii_whitespace) {
            i += 1;
        }
        let range = match *bytes.get(i)? {
            q @ (b'\'' | b'"') => {
                i += 1;
                let a = i;
                while *bytes.get(i)? != q {
                    i += 1;
                }
                i += 1;
                a..i - 1
            }
            _ => {
                let a = i;
                while !bytes.get(i)?.is_ascii_whitespace() && bytes[i] != b'>' {
                    i += 1;
                }
                a..i
            }
        };
        match key.as_str() {
            "src" => t.src = Some(range),
            "href" => t.href = Some(range),
            "alt" => t.alt = Some(range),
            "width" => t.width = text[range].parse().ok().filter(|n| *n > 0),
            "align" => t.center = text[range].eq_ignore_ascii_case("center"),
            _ => {}
        }
    }
}

pub(crate) fn image(raw: &str) -> Option<Image> {
    let start = raw
        .match_indices('<')
        .find(|(i, _)| {
            raw.get(*i..*i + 4)
                .is_some_and(|s| s.eq_ignore_ascii_case("<img"))
        })?
        .0;
    let (t, _) = tag(raw, start, raw.len())?;
    let target = decode(raw[t.src?].trim());
    if target.is_empty() || target.starts_with(['/', '\\', '#']) || target.contains(':') {
        return None;
    }
    Some(Image {
        target,
        alt: t.alt.map_or_else(String::new, |r| decode(&raw[r])),
        wiki: false,
        width: t.width,
    })
}

// A single image in a table cell with a repeated <br> caption should be one
// attachment. The native image view already draws the alt text as its caption.
fn image_range(text: &str, range: Range<usize>, alt: &str) -> Range<usize> {
    let a = text[..range.start].rfind(['\n', '\r']).map_or(0, |i| i + 1);
    let b = text[range.end..]
        .find(['\n', '\r'])
        .map_or(text.len(), |i| range.end + i);
    let prefix = text[a..range.start].trim();
    let suffix = text[range.end..b].trim();
    if let Some((cell, n)) = tag(prefix, 0, prefix.len()).filter(|_| prefix.starts_with('<'))
        && cell.name == "td"
        && n == prefix.len()
        && let Some(label) = suffix.strip_suffix("</td>")
    {
        let label = label.trim();
        if label.is_empty()
            || ["<br>", "<br/>", "<br />"].iter().any(|br| {
                label
                    .strip_prefix(br)
                    .is_some_and(|v| decode(v.trim()) == alt)
            })
        {
            return a..b;
        }
    }
    range
}

#[derive(Default)]
pub(crate) struct Scanner {
    open: Vec<(Tag, Range<usize>)>,
    pub spans: Vec<(Kind, Range<usize>)>,
    links: Vec<(Range<usize>, Range<usize>)>,
}

impl Scanner {
    pub fn entities(&mut self, text: &str, r: Range<usize>) {
        for (offset, _) in text[r.clone()].match_indices('&') {
            let start = r.start + offset;
            let bytes = &text.as_bytes()[start + 1..r.end.min(start + 16)];
            if let Some(n) = bytes.iter().position(|b| *b == b';')
                && let Some(c) = entity(&text[start + 1..start + 1 + n])
            {
                self.spans.push((Kind::HtmlValue(c), start..start + 2 + n));
            }
        }
    }

    pub fn scan(&mut self, text: &str, r: Range<usize>) {
        let mut pos = r.start;
        while let Some(offset) = text[pos..r.end].find('<') {
            let start = pos + offset;
            self.entities(text, pos..start);
            if text[start..r.end].starts_with("<!--") {
                if let Some(i) = text[start..r.end].find("-->") {
                    pos = start + i + 3;
                    self.spans.push((Kind::HtmlTag, start..pos));
                } else {
                    pos = r.end;
                }
                continue;
            }
            let Some((t, end)) = tag(text, start, r.end) else {
                pos = start + 1;
                continue;
            };
            pos = end;
            let span = start..end;
            let style = match t.name.as_str() {
                "b" | "strong" | "summary" | "th" => Some(Kind::Strong),
                "i" | "em" => Some(Kind::Emphasis),
                "s" | "del" | "strike" => Some(Kind::Strike),
                "code" | "kbd" => Some(Kind::InlineCode),
                "mark" => Some(Kind::Highlight),
                "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    Some(Kind::Heading(t.name.as_bytes()[1] - b'0'))
                }
                "a" | "div" | "span" | "center" | "p" | "details" | "picture" | "table"
                | "tbody" | "thead" | "tr" | "td" => None,
                "script" | "style" | "iframe" | "object" | "pre" => {
                    // Never interpret tag-shaped strings inside opaque HTML content.
                    if !t.closing {
                        let close = format!("</{}>", t.name);
                        let end = text.as_bytes()[pos..r.end]
                            .windows(close.len())
                            .position(|w| w.eq_ignore_ascii_case(close.as_bytes()))
                            .map_or(r.end, |n| pos + n + close.len());
                        if t.name != "pre" {
                            self.spans.push((Kind::HtmlTag, start..end));
                        }
                        pos = end;
                    }
                    continue;
                }
                "source" => {
                    self.spans.push((Kind::HtmlTag, span));
                    continue;
                }
                "br" => {
                    self.spans.push((Kind::HtmlValue('\u{2028}'), span));
                    continue;
                }
                "img" => {
                    if let Some(img) = image(&text[span.clone()]) {
                        let range = image_range(text, span, &img.alt);
                        self.spans.push((Kind::HtmlImage, range));
                    } else if let Some(alt) = t.alt.filter(|s| !s.is_empty()) {
                        self.spans.push((Kind::HtmlTag, start..alt.start));
                        self.entities(text, alt.clone());
                        self.spans.push((Kind::HtmlTag, alt.end..end));
                    } else {
                        self.spans.push((Kind::HtmlValue('▧'), span));
                    }
                    continue;
                }
                _ => continue,
            };
            if !t.closing {
                if self.open.len() < 64 {
                    self.open.push((t, span));
                }
                continue;
            }
            let Some(index) = self.open.iter().rposition(|(op, _)| op.name == t.name) else {
                continue;
            };
            let (op, first) = self.open.remove(index);
            let inner = first.end..start;
            let full = first.start..end;
            self.spans.push((Kind::HtmlTag, first));
            self.spans.push((Kind::HtmlTag, span));
            if op.center || t.name == "center" {
                self.spans.push((Kind::HtmlCenter, full.clone()));
            }
            if let Some(kind) = style {
                self.spans.push((
                    kind,
                    if matches!(kind, Kind::Heading(_)) {
                        full.clone()
                    } else {
                        inner.clone()
                    },
                ));
            }
            if t.name == "a"
                && let Some(href) = op.href.filter(|h| safe_link(&decode(&text[h.clone()])))
            {
                self.spans.push((Kind::Link, inner));
                self.links.push((full, href));
            }
        }
        self.entities(text, pos..r.end);
    }
}

fn safe_link(raw: &str) -> bool {
    let s = raw.trim();
    !s.is_empty()
        && !s.chars().any(char::is_control)
        && !s.starts_with("//")
        && s.split_once(':').is_none_or(|(scheme, _)| {
            matches!(
                scheme.to_ascii_lowercase().as_str(),
                "http" | "https" | "mailto"
            )
        })
}

pub fn link_at(text: &str, offset: usize) -> Option<(String, Range<usize>)> {
    use pulldown_cmark::{Event, Parser, Tag};
    if !text.contains('<') {
        return None;
    }
    let base = crate::markdown::body_start(text);
    let mut scanner = Scanner::default();
    for (event, r) in Parser::new_ext(
        &text[base..],
        pulldown_cmark::Options::ENABLE_TABLES | pulldown_cmark::Options::ENABLE_MATH,
    )
    .into_offset_iter()
    {
        if matches!(event, Event::Start(Tag::HtmlBlock) | Event::InlineHtml(_)) {
            scanner.scan(text, base + r.start..base + r.end);
        }
    }
    let mut utf16 = 0;
    let byte = text.char_indices().find_map(|(i, c)| {
        utf16 += c.len_utf16();
        (utf16 > offset).then_some(i)
    })?;
    for (span, href) in scanner.links {
        if span.contains(&byte) {
            let start = text[..span.start].encode_utf16().count();
            let end = start + text[span].encode_utf16().count();
            return Some((decode(text[href].trim()), start..end));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{media, reading::Cache};

    #[test]
    fn mixed_readme() {
        let source = "<div align='center'>\n    <img src=\"./images/封面.png\" alt=\"横幅\" width=\"100%\">\n    <h1>🌳 Title</h1>\n    <p><em>First &amp; last</em></p>\n    <a href=\"./other.md\"><img src=\"https://example.com/img\" alt=\"切换语言\"></a>\n</div>\n\n&emsp;&emsp;Hello <strong>world</strong>.\n\n<details>\n<summary><b>Q?</b></summary>\n\nAnswer\n</details>\n";
        let model = Cache::default().model(source, false);
        let display = model
            .blocks
            .iter()
            .map(|b| b.content.text.as_str())
            .collect::<String>();
        assert!(!display.contains(['<', '>']), "{display:?}");
        assert!(
            display.contains("First & last")
                && display.contains("\u{2003}\u{2003}Hello world.")
                && display.contains("Q?")
                && display.contains("Answer"),
            "{display:?}"
        );
        assert!(
            model
                .blocks
                .iter()
                .flat_map(|b| &b.content.runs)
                .any(|r| r.mask >> 24 == 1 && r.mask & CENTER != 0)
        );
        let images = model
            .blocks
            .iter()
            .flat_map(|b| &b.content.media)
            .collect::<Vec<_>>();
        assert_eq!(images.len(), 1);
        assert!(
            matches!(&images[0].kind,media::Kind::Image(i) if i.target=="./images/封面.png" && i.width.is_none())
        );
        let pos = source
            .split("切换语言")
            .next()
            .unwrap()
            .encode_utf16()
            .count();
        assert_eq!(link_at(source, pos).unwrap().0, "./other.md");
        let badge = model
            .blocks
            .iter()
            .find(|b| b.content.text.contains("切换语言"))
            .unwrap();
        assert!(
            badge
                .content
                .runs
                .iter()
                .any(|run| run.mask & 128 != 0 && badge.source.start + run.source.start == pos)
        );
    }

    #[test]
    fn cell_caption_and_inline_markup() {
        let text = "<div align=\"center\">\n  <table>\n    <tr>\n      <td align=\"center\"><img src=\"./群.jpg\" alt=\"社群\" width=\"280\"><br>社群</td>\n    </tr>\n  </table>\n</div>\n\n| Topic |\n| --- |\n| <strong>Part 1</strong> |\n";
        let model = Cache::default().model(text, false);
        let items = model
            .blocks
            .iter()
            .flat_map(|b| &b.content.media)
            .collect::<Vec<_>>();
        assert_eq!(items.len(), 2);
        assert!(
            matches!(&items[0].kind,media::Kind::Image(i) if i.width==Some(280) && i.alt=="社群")
        );
        assert!(!model.blocks.iter().any(|b| b.content.text.contains("社群")));
        let media::Kind::Table(table) = &items[1].kind else {
            panic!()
        };
        assert_eq!(table.rows[1][0].text, "Part 1");
        assert!(table.rows[1][0].runs[0].mask & 2 != 0);
    }

    #[test]
    fn numeric_entity_is_not_a_hashtag() {
        let source = "🌳 &#x1F33F; <span>A<br>B</span>";
        let model = Cache::default().model(source, false);
        assert_eq!(model.blocks[0].content.text, "🌳 🌿 A\u{2028}B");
        assert!(
            crate::markdown::runs(source)
                .iter()
                .all(|r| r.mask & Kind::Tag.mask() == 0)
        );
    }

    #[test]
    fn leaves_code_and_unknown_markup_literal() {
        let text = "~~~html\n<div><img src='x.jpg'>&amp;</div>\n~~~\n\nCODE <unknown> a < b\n\n<a href='javascript:alert(1)'>bad</a>\n";
        let model = Cache::default().model(text, false);
        let display = model
            .blocks
            .iter()
            .map(|b| b.content.text.as_str())
            .collect::<String>();
        assert!(
            display.contains("<div><img src='x.jpg'>&amp;</div>")
                && display.contains("<unknown> a < b"),
            "{display:?}"
        );
        assert!(model.blocks.iter().all(|b| b.content.media.is_empty()));
        assert!(link_at(text, text.find("bad").unwrap()).is_none());
    }
}
