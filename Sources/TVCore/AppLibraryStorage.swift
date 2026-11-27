import Foundation

public enum AppLibraryStorage {
    public static let isPersonalMac = Bundle.main.bundleIdentifier == "com.jj.yingxia.macos"

    public static var libraryDirectory: URL {
        #if os(tvOS)
        URL.cachesDirectory
        #elseif os(macOS)
        // The unsandboxed Mac apps otherwise put their libraries in the same directory.
        isPersonalMac
            ? URL.applicationSupportDirectory.appending(path: "com.jj.yingxia.macos", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory
        #else
        URL.applicationSupportDirectory
        #endif
    }
}
