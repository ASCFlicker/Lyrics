import Foundation

extension URLSession {
    /// Spotify's answers hold what someone listens to, and the requests their sign-in, so neither is
    /// written to disk.
    static let spotify = URLSession(configuration: .ephemeral)

    /// Without cookies, by which the lyrics services could tell one lookup came from the same place as another.
    static let lyrics: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }()
}
