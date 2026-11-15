import Foundation

/// JSON files in `LyricsTests/Fixtures`, shaped like Spotify's responses under the February
/// 2026 Development Mode rules. Add a file there and load it by name (without `.json`).
enum Fixtures {
    private final class BundleToken {}

    static func data(_ name: String) -> Data {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: name, withExtension: "json")
            ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
        else {
            fatalError("Missing fixture \(name).json in LyricsTests/Fixtures")
        }
        return try! Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type, from name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: data(name))
    }
}
