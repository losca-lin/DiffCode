//! A line of a file the user marked (#221). Files are changed elsewhere all the time, so a mark is found again by its text and
//! by the lines around it, not by its number; where none of that is left, it is in no line rather than in a wrong one.
//!
//! The same rules are in `Sources/Dif/Core/LineMark.swift`; the cases of both are in `Tests/LineMarks`.

use crate::text_editing::LineEdit;

const LONGEST: usize = 200;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LineMark {
    /// Where the line was seen last, 0-based.
    pub line: usize,
    /// The line without the blanks at its ends, and no more than its start when it is long.
    pub text: String,
    /// The nearest lines above and below that say something (`tells`), in the same form; empty when there is none.
    pub before: String,
    pub after: String,
}

fn trimmed(line: &str) -> &str {
    line.trim_matches([' ', '\t', '\r'])
}

fn tidy(line: &str) -> String {
    let whole = trimmed(line);
    // As many bytes as that hold no more characters.
    if whole.len() <= LONGEST {
        whole.to_string()
    } else {
        whole.chars().take(LONGEST).collect()
    }
}

fn is_line(line: &str, text: &str) -> bool {
    let line = trimmed(line);
    if line.len() == text.len() {
        return line == text;
    }
    line.len() > LONGEST && line.len() > text.len() && tidy(line) == text
}

/// Whether a line is one of few like it: it has some letters or digits, more than a bracket or "end" does.
fn tells(line: &str) -> bool {
    let mut weight = 0;
    line.chars().any(|c| {
        weight += if c.is_ascii_alphanumeric() { 1 } else if c.is_ascii() { 0 } else { 3 };
        weight >= 6
    })
}

fn above<T: AsRef<str>>(line: usize, lines: &[T]) -> String {
    lines[..line].iter().rfind(|l| tells(l.as_ref())).map(|l| tidy(l.as_ref())).unwrap_or_default()
}

fn below<T: AsRef<str>>(line: usize, lines: &[T]) -> String {
    lines[line + 1..].iter().find(|l| tells(l.as_ref())).map(|l| tidy(l.as_ref())).unwrap_or_default()
}

impl LineMark {
    /// The mark of a line of a text.
    pub fn new<T: AsRef<str>>(line: usize, lines: &[T]) -> Self {
        Self { line, text: tidy(lines[line].as_ref()), before: above(line, lines), after: below(line, lines) }
    }

    /// Whether the line has its old number, with the lines around it the ones the mark knows.
    pub fn is_where_it_was<T: AsRef<str>>(&self, lines: &[T]) -> bool {
        lines.get(self.line).is_some_and(|l| is_line(l.as_ref(), &self.text))
            && above(self.line, lines) == self.before
            && below(self.line, lines) == self.after
    }

    /// The line of `lines` that is the marked one, None when it is not there any more.
    pub fn place<T: AsRef<str>>(&self, lines: &[T]) -> Option<usize> {
        // Mostly nothing has moved.
        if self.is_where_it_was(lines) {
            return Some(self.line);
        }
        // How many of the lines around a line are the ones the mark knows.
        let known = |line: usize| {
            usize::from(!self.before.is_empty() && above(line, lines) == self.before)
                + usize::from(!self.after.is_empty() && below(line, lines) == self.after)
        };
        let mut same = 0;
        let mut best: Option<(usize, usize)> = None;
        for (index, _) in lines.iter().enumerate().filter(|(_, l)| is_line(l.as_ref(), &self.text)) {
            same += 1;
            let found = known(index);
            let better = best.is_none_or(|(line, known)| found > known || (found == known && index.abs_diff(self.line) < line.abs_diff(self.line)));
            if better {
                best = Some((index, found));
            }
        }
        if let Some((line, 2)) = best {
            return Some(line);
        }
        // Rewritten where it was: the one line that says something between the two the mark knows.
        if tells(&self.text) && !self.before.is_empty() && !self.after.is_empty() {
            let telling: Vec<usize> = (0..lines.len()).filter(|&i| tells(lines[i].as_ref())).collect();
            let between = telling.windows(3).filter(|w| is_line(lines[w[0]].as_ref(), &self.before) && is_line(lines[w[2]].as_ref(), &self.after));
            if let Some(nearest) = between.map(|w| w[1]).min_by_key(|l| l.abs_diff(self.line)) {
                return Some(nearest);
            }
        }
        // One of several like it, with nothing around it that is known, says nothing, unless it is where it was.
        best.filter(|&(line, known)| known > 0 || same == 1 || line == self.line).map(|(line, _)| line)
    }

    /// The marks after the text was edited here: they go along with their lines, and know them as they are now. Those of lines
    /// that were deleted are in none.
    pub fn follow<T: AsRef<str>>(marks: &[Option<LineMark>], edits: &[LineEdit], lines: &[T]) -> Vec<Option<LineMark>> {
        let followed = |mark: &LineMark| {
            // A step over several lines may have moved them, or be a version from disk: the text tells which one it is.
            // (After several steps `lines` is not what the first of them left.)
            let text = (edits.len() == 1).then_some(mark.text.as_str());
            let line = edits.iter().try_fold(mark.line, |line, edit| line_after(line, edit, text, lines))?;
            (line < lines.len()).then(|| LineMark::new(line, lines))
        };
        marks.iter().map(|mark| mark.as_ref().and_then(followed)).collect()
    }
}

fn line_after<T: AsRef<str>>(line: usize, edit: &LineEdit, text: Option<&str>, lines: &[T]) -> Option<usize> {
    if line < edit.start {
        return Some(line);
    }
    if line >= edit.start + edit.removed {
        return line.checked_add_signed(edit.delta());
    }
    let offset = line - edit.start;
    if let Some(text) = text.filter(|t| tells(t) && (edit.removed > 1 || edit.inserted > 1)) {
        let region = edit.start..(edit.start + edit.inserted).min(lines.len());
        if let Some(found) = region.filter(|&i| is_line(lines[i].as_ref(), text)).min_by_key(|i| i.abs_diff(line)) {
            return Some(found);
        }
    }
    // Joined with the line above, its text ends the last of the new lines.
    if edit.removed > edit.inserted && offset > 0 && offset == edit.removed - 1 && edit.inserted > 0 {
        return Some(edit.start + edit.inserted - 1);
    }
    (offset < edit.inserted).then_some(line)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Case {
        name: String,
        old: Vec<String>,
        new: Vec<String>,
        marked: usize,
        found: Option<usize>,
        is_edit: bool,
    }

    /// The lines of a part, and the one with ">". The blank ones at its end only set it apart from what follows.
    fn part(lines: &[&str]) -> (Vec<String>, Option<usize>) {
        let end = lines.iter().rposition(|l| !l.is_empty()).map_or(0, |i| i + 1);
        let lines = &lines[..end];
        (lines.iter().map(|l| l.chars().skip(1).collect()).collect(), lines.iter().position(|l| l.starts_with('>')))
    }

    /// The cases both programs share, with the ends of lines git may have changed for Windows.
    fn cases() -> Vec<Case> {
        let text = include_str!("../../../../Tests/LineMarks/cases.txt").replace("\r\n", "\n");
        let case = |block: &str| {
            let lines: Vec<&str> = block.split('\n').collect();
            let middle = lines.iter().position(|l| matches!(*l, "--" | "~~")).unwrap();
            let ((old, marked), (new, found)) = (part(&lines[1..middle]), part(&lines[middle + 1..]));
            Case { name: lines[0].to_string(), old, new, marked: marked.unwrap(), found, is_edit: lines[middle] == "~~" }
        };
        text.split("\n== ").skip(1).map(case).collect()
    }

    /// The lines that differ, as an edit of them.
    fn edit(old: &[String], new: &[String]) -> LineEdit {
        let head = old.iter().zip(new).take_while(|(a, b)| a == b).count();
        let tail = old[head..].iter().rev().zip(new[head..].iter().rev()).take_while(|(a, b)| a == b).count();
        LineEdit { start: head, removed: old.len() - head - tail, inserted: new.len() - head - tail }
    }

    #[test]
    fn the_line_is_found_again() {
        let cases = cases();
        assert!(cases.len() > 25);
        for case in cases {
            let mark = LineMark::new(case.marked, &case.old);
            if !case.is_edit {
                assert_eq!(mark.place(&case.new), case.found, "{}", case.name);
                continue;
            }
            let after = LineMark::follow(&[Some(mark), None], &[edit(&case.old, &case.new)], &case.new);
            assert_eq!(after, [case.found.map(|line| LineMark::new(line, &case.new)), None], "{}", case.name);
        }
    }

    #[test]
    fn a_long_line_is_known_by_its_start() {
        let long = "字".repeat(300);
        let mark = LineMark::new(1, &["one line".to_string(), format!("  {long}x"), "another".to_string()]);
        assert_eq!(mark.text.chars().count(), LONGEST);
        assert_eq!(mark.place(&["changed", "too", &format!("{long}y"), "nothing"]), Some(2));
        assert_eq!(mark.place(&["changed", &"字".repeat(150), "nothing"]), None);
    }

    #[test]
    fn several_steps_at_once() {
        let old = ["import Shop", "func load() {", "    read(file)", "}"];
        let new = ["// Orders", "import Shop", "func load() {", "    check(file)", "    read(file)", "}"];
        let edits = [LineEdit { start: 2, removed: 0, inserted: 1 }, LineEdit { start: 0, removed: 0, inserted: 1 }];
        assert_eq!(LineMark::follow(&[Some(LineMark::new(2, &old))], &edits, &new), [Some(LineMark::new(4, &new))]);
    }
}
