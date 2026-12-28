//! Which files are images a program shows or is drawn from, told by their paths alone. For setting them apart in a list of
//! changes, so a wrong guess costs a file its place in the list, no more.
//!
//! The same rules are in `Sources/Dif/Core/ImageFiles.swift`; the cases of both are in `Tests/TestFiles/images.txt`.

/// Whether the file at `path`, from the repository's top, is an image or comes with one.
pub fn is_image(path: &str) -> bool {
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    let Some((name, folders)) = parts.split_last() else { return false };
    let name = name.to_lowercase();
    // Unity keeps how it imports a file beside it: "cart.png.meta".
    let name = name.strip_suffix(".meta").unwrap_or(&name);
    if let Some((_, kind)) = name.rsplit_once('.').filter(|(stem, _)| !stem.is_empty()) {
        if KINDS.contains(&kind) {
            return true;
        }
        // Android's drawings are XML; what the others in those folders say, such as states and shapes, is read.
        if let ("xml", [.., "res", folder]) = (kind, folders) {
            if is_density(folder, "mipmap") || is_density(folder, "drawable") && name.starts_with("ic_") {
                return true;
            }
        }
    }
    // One image of an Xcode catalog: its sizes, and the list of them.
    folders.iter().any(|folder| CATALOGS.iter().any(|kind| folder.ends_with(kind)))
}

const KINDS: [&str; 32] = [
    "png", "apng", "jpg", "jpeg", "jfif", "gif", "webp", "bmp", "ico", "icns", "cur", "svg", "svgz", "heic", "heif", "avif", "jxl", "tif", "tiff", "tga",
    "dds", "ktx", "ktx2", "hdr", "exr", "psd", "psb", "ai", "eps", "xcf", "sketch", "fig",
];
const CATALOGS: [&str; 4] = [".imageset", ".appiconset", ".iconset", ".launchimage"];

/// "drawable", or one of its variants such as "drawable-night".
fn is_density(folder: &str, name: &str) -> bool {
    folder.strip_prefix(name).is_some_and(|rest| rest.is_empty() || rest.starts_with('-'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_shared_cases() {
        let (images, others) = crate::test_files::tests::check(include_str!("../../../../Tests/TestFiles/images.txt"), is_image);
        assert!(images > 20 && others > 20, "{images} and {others}");
    }
}
