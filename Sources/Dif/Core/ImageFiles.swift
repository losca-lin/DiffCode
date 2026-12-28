import Foundation

/// Which files are images a program shows or is drawn from, told by their paths alone. For setting them apart in a list of
/// changes, so a wrong guess costs a file its place in the list, no more.
///
/// The same rules are in `windows/crates/core/src/image_files.rs`; the cases of both are in `Tests/TestFiles/images.txt`.
enum ImageFiles {
    /// Whether the file at `path`, from the repository's top, is an image or comes with one.
    static func holds(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard var name = parts.last?.lowercased() else { return false }
        // Unity keeps how it imports a file beside it: "cart.png.meta".
        if name.hasSuffix(".meta") { name.removeLast(5) }
        let folders = parts.dropLast()
        if let dot = name.lastIndex(of: "."), dot > name.startIndex {
            let kind = name[name.index(after: dot)...]
            if kinds.contains(String(kind)) { return true }
            // Android's drawings are XML; what the others in those folders say, such as states and shapes, is read.
            if kind == "xml", folders.dropLast().last == "res", let folder = folders.last {
                if isDensity(folder, "mipmap") || isDensity(folder, "drawable") && name.hasPrefix("ic_") { return true }
            }
        }
        // One image of an Xcode catalog: its sizes, and the list of them.
        return folders.contains { folder in catalogs.contains { folder.hasSuffix($0) } }
    }

    private static let kinds: Set<String> = [
        "png", "apng", "jpg", "jpeg", "jfif", "gif", "webp", "bmp", "ico", "icns", "cur", "svg", "svgz", "heic", "heif", "avif", "jxl", "tif", "tiff",
        "tga", "dds", "ktx", "ktx2", "hdr", "exr", "psd", "psb", "ai", "eps", "xcf", "sketch", "fig",
    ]
    private static let catalogs = [".imageset", ".appiconset", ".iconset", ".launchimage"]

    /// "drawable", or one of its variants such as "drawable-night".
    private static func isDensity(_ folder: Substring, _ name: String) -> Bool { folder == name || folder.hasPrefix(name + "-") }
}
