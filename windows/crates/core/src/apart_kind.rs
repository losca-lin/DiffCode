//! The files a list may set apart, each kind under a header of its own: a review leaves them for last.

use crate::git::{ChangeKind, FileChange};
use crate::{image_files, test_files};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ApartKind {
    Tests,
    Images,
}

impl ApartKind {
    /// In the order they are listed in.
    pub const ALL: [ApartKind; 2] = [ApartKind::Tests, ApartKind::Images];

    /// None for most files. A file in conflict has none either: it waits for an answer.
    pub fn of(change: &FileChange) -> Option<ApartKind> {
        if change.kind == ChangeKind::Conflicted {
            None
        } else if test_files::is_test(&change.path) {
            Some(ApartKind::Tests)
        } else {
            image_files::is_image(&change.path).then_some(ApartKind::Images)
        }
    }
}

/// How many files of a list may be set apart, and how many others there are: counted no further than it matters.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ApartMix {
    apart: usize,
    others: usize,
}

impl ApartMix {
    pub fn of(changes: &[FileChange]) -> Self {
        let mut mix = ApartMix::default();
        for change in changes {
            *(if ApartKind::of(change).is_some() { &mut mix.apart } else { &mut mix.others }) += 1;
            if mix.is_worth_a_tip() {
                break;
            }
        }
        mix
    }

    /// With none to set apart, or no others, a list is left as it is.
    pub fn is_mixed(self) -> bool {
        self.apart > 0 && self.others > 0
    }

    /// Enough of both to point out that they can be set apart (`FeatureTip`).
    pub fn is_worth_a_tip(self) -> bool {
        self.apart >= 2 && self.others >= 3
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mix(paths: &[&str]) -> ApartMix {
        ApartMix::of(&paths.iter().map(|p| FileChange::new(*p, None, ChangeKind::Modified)).collect::<Vec<_>>())
    }

    #[test]
    fn an_image_of_the_tests_is_one_of_the_tests() {
        let kind = |path: &str, kind| ApartKind::of(&FileChange::new(path, None, kind));
        assert_eq!(kind("Tests/Snapshots/cart.png", ChangeKind::Modified), Some(ApartKind::Tests));
        assert_eq!(kind("docs/cart.png", ChangeKind::Modified), Some(ApartKind::Images));
        assert_eq!(kind("src/cart.rs", ChangeKind::Modified), None);
        assert_eq!(kind("docs/cart.png", ChangeKind::Conflicted), None, "it waits for an answer");
        assert_eq!(kind("tests/cart.rs", ChangeKind::Conflicted), None);
    }

    #[test]
    fn a_list_is_mixed_with_others_beside_those_set_apart() {
        let mixed = |paths: &[&str]| mix(paths).is_mixed();
        assert!(!mixed(&[]));
        assert!(!mixed(&["a.rs", "b.rs"]));
        assert!(!mixed(&["a_test.rs", "tests/b.rs"]));
        assert!(!mixed(&["a_test.rs", "b.png"]), "nothing would be left to look at");
        assert!(mixed(&["a.rs", "tests/b.rs"]));
        assert!(mixed(&["tests/b.rs", "c.rs"]));
        assert!(mixed(&["b.png", "c.rs"]));
    }

    #[test]
    fn a_list_with_enough_of_both_is_worth_a_tip() {
        assert!(!mix(&["a.rs", "b.rs", "c.rs", "d.rs", "d.png"]).is_worth_a_tip());
        assert!(!mix(&["a.rs", "b.rs", "tests/a.rs", "tests/b.rs", "d.png"]).is_worth_a_tip());
        assert!(mix(&["a.rs", "b.rs", "tests/a.rs", "c.rs", "d.png"]).is_worth_a_tip());
    }
}
