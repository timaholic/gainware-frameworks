// ResourceBundle.swift: load a SwiftPM resource bundle in a shipped app.
//
// For apps built with `swift build` (BUILD_SYSTEM=spm). SwiftPM's generated
// `Bundle.module` only looks at the .app root and the build folder on the
// developer's Mac, so in a shipped app it hits fatalError. build-app.sh copies
// every `<Package>_<Target>.bundle` into Contents/Resources (the only place a
// signed app may hold it); this finds it there.
//
//   let image = NSImage(named: "Logo", in: .appResources("MyApp_MyApp"))   // hypothetical names
//   let url = Bundle.appResources("MyApp_MyApp").url(forResource: "defaults", withExtension: "json")
//
// The name is "<package name>_<target name>": look in .build/<arch>/release/
// for the .bundle folder. Xcode builds don't need this: their accessor already
// looks in Contents/Resources.

import Foundation

extension Bundle {
    /// The resource bundle named `name` ("<Package>_<Target>") from the app's
    /// Contents/Resources, falling back to SwiftPM's build folder for
    /// `swift run`. Crashes with a clear message if neither has it, the same
    /// as Bundle.module would, so a missing bundle shows up on the first test.
    static func appResources(_ name: String) -> Bundle {
        let file = name + ".bundle"
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL { candidates.append(resources.appendingPathComponent(file)) }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(file))   // swift run: next to the binary
        for url in candidates {
            if let bundle = Bundle(url: url) { return bundle }
        }
        fatalError("resource bundle \(file) not found in \(candidates.map(\.path))")
    }
}
