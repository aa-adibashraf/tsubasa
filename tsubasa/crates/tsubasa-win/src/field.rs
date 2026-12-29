//! A one-line text field: the command panel's query and the find bar. Typing arrives as WM_CHAR
//! (input methods' results included: DefWindowProc turns them into characters), editing keys as
//! WM_KEYDOWN. Positions are in chars.

#[derive(Default, Clone)]
pub struct Field {
    pub chars: Vec<char>,
    pub caret: usize,
    pub anchor: usize,
    /// Scrolled left by this many DIPs when the text is wider than the field.
    pub scroll: f32,
}

pub enum Edit {
    /// The text changed.
    Changed,
    /// Only the caret or selection moved.
    Moved,
    None,
}

fn is_word(c: char) -> bool { c.is_alphanumeric() || c == '_' }

impl Field {
    pub fn text(&self) -> String { self.chars.iter().collect() }

    pub fn set(&mut self, text: &str, select_all: bool) {
        self.chars = text.chars().collect();
        self.caret = self.chars.len();
        self.anchor = if select_all { 0 } else { self.caret };
        self.scroll = 0.0;
    }

    pub fn selection(&self) -> (usize, usize) { (self.caret.min(self.anchor), self.caret.max(self.anchor)) }
    pub fn has_selection(&self) -> bool { self.caret != self.anchor }
    pub fn selected(&self) -> String {
        let (a, b) = self.selection();
        self.chars[a..b].iter().collect()
    }

    fn delete_selection(&mut self) -> bool {
        if !self.has_selection() {
            return false;
        }
        let (a, b) = self.selection();
        self.chars.drain(a..b);
        self.caret = a;
        self.anchor = a;
        true
    }

    pub fn insert(&mut self, text: &str) -> Edit { self.put(text.chars().filter(|c| !c.is_control()).collect()) }

    /// The same for a field of several lines: line breaks and tabs stay.
    pub fn insert_lines(&mut self, text: &str) -> Edit { self.put(text.replace("\r\n", "\n").replace('\r', "\n").chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect()) }

    fn put(&mut self, clean: Vec<char>) -> Edit {
        if clean.is_empty() {
            return Edit::None;
        }
        self.delete_selection();
        for (i, c) in clean.iter().enumerate() {
            self.chars.insert(self.caret + i, *c);
        }
        self.caret += clean.len();
        self.anchor = self.caret;
        Edit::Changed
    }

    fn word_left(&self, from: usize) -> usize {
        let mut i = from;
        while i > 0 && !is_word(self.chars[i - 1]) {
            i -= 1;
        }
        while i > 0 && is_word(self.chars[i - 1]) {
            i -= 1;
        }
        i
    }

    fn word_right(&self, from: usize) -> usize {
        let n = self.chars.len();
        let mut i = from;
        while i < n && !is_word(self.chars[i]) {
            i += 1;
        }
        while i < n && is_word(self.chars[i]) {
            i += 1;
        }
        i
    }

    pub fn backspace(&mut self, word: bool) -> Edit {
        if self.delete_selection() {
            return Edit::Changed;
        }
        if self.caret == 0 {
            return Edit::None;
        }
        let to = if word { self.word_left(self.caret) } else { self.caret - 1 };
        self.chars.drain(to..self.caret);
        self.caret = to;
        self.anchor = to;
        Edit::Changed
    }

    pub fn delete(&mut self, word: bool) -> Edit {
        if self.delete_selection() {
            return Edit::Changed;
        }
        if self.caret >= self.chars.len() {
            return Edit::None;
        }
        let to = if word { self.word_right(self.caret) } else { self.caret + 1 };
        self.chars.drain(self.caret..to);
        Edit::Changed
    }

    /// ← (-1) or → (1), by a word with `word`, extending the selection with `extend`.
    pub fn step(&mut self, dir: i32, word: bool, extend: bool) -> Edit {
        let n = self.chars.len();
        let to = if !extend && self.has_selection() {
            let (a, b) = self.selection();
            if dir < 0 { a } else { b }
        } else if dir < 0 {
            if word { self.word_left(self.caret) } else { self.caret.saturating_sub(1) }
        } else if word {
            self.word_right(self.caret)
        } else {
            (self.caret + 1).min(n)
        };
        self.caret = to;
        if !extend {
            self.anchor = to;
        }
        Edit::Moved
    }

    pub fn home(&mut self, extend: bool) -> Edit {
        self.caret = 0;
        if !extend {
            self.anchor = 0;
        }
        Edit::Moved
    }

    pub fn end(&mut self, extend: bool) -> Edit {
        self.caret = self.chars.len();
        if !extend {
            self.anchor = self.caret;
        }
        Edit::Moved
    }

    pub fn select_all(&mut self) -> Edit {
        self.anchor = 0;
        self.caret = self.chars.len();
        Edit::Moved
    }

    /// Cut: the selected text, removed.
    pub fn cut(&mut self) -> Option<String> {
        if !self.has_selection() {
            return None;
        }
        let s = self.selected();
        self.delete_selection();
        Some(s)
    }

    /// The caret at char `i` (a click), extending with `extend`.
    pub fn place(&mut self, i: usize, extend: bool) {
        self.caret = i.min(self.chars.len());
        if !extend {
            self.anchor = self.caret;
        }
    }

    /// Selects the word around char `i` (a double-click).
    pub fn select_word(&mut self, i: usize) {
        let i = i.min(self.chars.len());
        let mut a = i;
        let mut b = i;
        while a > 0 && is_word(self.chars[a - 1]) {
            a -= 1;
        }
        while b < self.chars.len() && is_word(self.chars[b]) {
            b += 1;
        }
        self.anchor = a;
        self.caret = b;
    }

    /// The UTF-16 index of char `i` (DirectWrite's positions).
    pub fn utf16_at(&self, i: usize) -> u32 { self.chars[..i.min(self.chars.len())].iter().map(|c| c.len_utf16() as u32).sum() }

    /// The char index of a UTF-16 position.
    pub fn char_at_utf16(&self, u: u32) -> usize {
        let mut n = 0u32;
        for (i, c) in self.chars.iter().enumerate() {
            if n >= u {
                return i;
            }
            n += c.len_utf16() as u32;
        }
        self.chars.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edits_like_a_text_field() {
        let mut f = Field::default();
        f.insert("hello world");
        assert_eq!(f.caret, 11);
        f.backspace(true);
        assert_eq!(f.text(), "hello ");
        f.step(-1, true, false);
        assert_eq!(f.caret, 0);
        f.step(1, false, true);
        f.step(1, false, true);
        assert_eq!(f.selected(), "he");
        f.insert("J");
        assert_eq!(f.text(), "Jllo ");
        f.select_all();
        assert_eq!(f.cut().as_deref(), Some("Jllo "));
        assert!(f.text().is_empty());
        f.insert("a\u{1F600}b");
        assert_eq!(f.utf16_at(2), 3);
        assert_eq!(f.char_at_utf16(3), 2);
    }
}
