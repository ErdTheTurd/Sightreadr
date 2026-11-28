import CoreText
import Foundation

/// Registers bundled music fonts once at process launch.
enum FontRegistry {

    /// Registers `Bravura.otf` for the current process and logs the result.
    static func registerBundledFonts() {
        guard let url = Bundle.main.url(forResource: "Bravura", withExtension: "otf") else {
            print("[Sightread] font Bravura registered=false missing=true")
            return
        }

        var error: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)

        var postScriptName = "(unknown)"
        if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
           let descriptor = descriptors.first
        {
            let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
            postScriptName = (CTFontCopyPostScriptName(font) as String?) ?? postScriptName
        }

        if let error {
            let detail = error.takeRetainedValue().localizedDescription
            print("[Sightread] font Bravura registered=\(registered) PostScript=\(postScriptName) error=\(detail)")
        } else {
            print("[Sightread] font Bravura registered=\(registered) PostScript=\(postScriptName)")
        }
    }
}
