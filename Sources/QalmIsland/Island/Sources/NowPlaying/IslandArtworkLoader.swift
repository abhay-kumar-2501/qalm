import CoreGraphics
import Foundation
import ImageIO
import Synchronization

/// A decoded album cover, downscaled for the Island, with the color the bars take from it.
/// Immutable: safe to hand between the loader and the main actor.
final class IslandAlbumArt: @unchecked Sendable {
    let key: String
    let image: CGImage
    /// The cover's dominant saturated color (nil: a grey cover; the tint falls back to the app's).
    let tint: IslandMusicTint.RGB?

    init(key: String, image: CGImage, tint: IslandMusicTint.RGB?) {
        self.key = key
        self.image = image
        self.tint = tint
    }
}

/// Fetches an artwork URL's bytes, never more than `maxBytes`, never from (or redirected to) a
/// host outside `hosts` (`IslandArtworkLoader.acceptableURL`).
protocol IslandArtworkFetching: Sendable {
    func fetch(_ url: URL, maxBytes: Int, hosts: Set<String>?) async throws -> Data
}

/// Small least-recently-used cache. Pure value type.
struct IslandLRU<Value> {
    let capacity: Int
    private(set) var keys: [String] = []
    private var values: [String: Value] = [:]

    init(capacity: Int) { self.capacity = max(1, capacity) }

    var count: Int { values.count }

    mutating func get(_ key: String) -> Value? {
        guard let value = values[key] else { return nil }
        keys.removeAll { $0 == key }
        keys.append(key)
        return value
    }

    mutating func set(_ key: String, _ value: Value) {
        keys.removeAll { $0 == key }
        keys.append(key)
        values[key] = value
        while keys.count > capacity { values.removeValue(forKey: keys.removeFirst()) }
    }

    mutating func remove(_ key: String) {
        guard values.removeValue(forKey: key) != nil else { return }
        keys.removeAll { $0 == key }
    }
}

/// Turns what a player gives (a URL or image bytes) into an `IslandAlbumArt`, off the main thread.
///
/// - Network: only the URL the player itself provides, only `https`, an ephemeral session with
///   no cookies and no cache, a 5 s timeout, at most `maxBytes` (1 MB) read; redirects only to
///   `https`.
/// - Decoding: ImageIO thumbnails at `pixelSide` (the largest cover drawn, ×2), never the full image.
/// - Memory only: the last `cacheCapacity` covers by key, nothing written to disk.
actor IslandArtworkLoader {
    nonisolated static let maxBytes = 1_000_000
    /// Bytes a player hands over directly (Music) may be larger; they are still only thumbnailed.
    nonisolated static let maxLocalBytes = 10_000_000
    nonisolated static let cacheCapacity = 8
    /// The expanded header's 32 pt cover at 2× (the wing's 22 pt cover uses the same image).
    nonisolated static let pixelSide = 64

    private let fetcher: any IslandArtworkFetching
    private var cache = IslandLRU<IslandAlbumArt>(capacity: cacheCapacity)
    /// Fetches started (tests: a cached cover is never fetched again; a refused URL is never fetched).
    private(set) var fetches = 0

    init(fetcher: any IslandArtworkFetching) { self.fetcher = fetcher }

    var cachedCount: Int { cache.count }
    var cachedKeys: [String] { cache.keys }

    /// The URL a player gave, if the Island may fetch it: `https`, a DNS name (never localhost
    /// or an IP literal) and, when `hosts` is given, one of those hosts or a subdomain. Pure.
    nonisolated static func acceptableURL(_ text: String, hosts: Set<String>? = nil) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let raw = url.host(percentEncoded: true), !raw.isEmpty else { return nil }
        let host = raw.lowercased()
        // Plain DNS letters only: no percent escapes (`%00`, an encoded `.` or `#`), brackets or
        // other bytes that a decoder could turn into a different host than the one matched here.
        guard host.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-" }),
              !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              host.contains("."), host != "localhost", !host.hasSuffix(".localhost"), !host.contains(":"),
              !isIPv4(host) else { return nil }
        if let hosts {
            guard hosts.contains(where: { allowed in host == allowed || host.hasSuffix("." + allowed) }) else { return nil }
        }
        return url
    }

    /// Dotted digits (`127.0.0.1`, `10.0.0.1`). Pure.
    nonisolated static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
            || host.allSatisfy { $0.isNumber || $0 == "." }
    }

    /// Largest pixel side decoded: larger images are refused before any decoding.
    nonisolated static let maxPixelSide = 4096

    /// The cover for `artwork` under `key`: from the cache, else fetched or taken from the bytes,
    /// decoded and tinted. nil when it cannot be had (refused URL, too large, not an image).
    /// `hosts`: the player's own artwork hosts (required: there is no "any host" default).
    func art(key: String, artwork: IslandTrackInfo.Artwork, hosts: Set<String>) async -> IslandAlbumArt? {
        if let hit = cache.get(key) { return hit }
        let data: Data
        switch artwork {
        case .unchanged:
            return nil
        case .data(let bytes):
            guard bytes.count <= Self.maxLocalBytes else { return nil }
            data = bytes
        case .url(let text):
            guard let url = Self.acceptableURL(text, hosts: hosts) else { return nil }
            fetches += 1
            guard let bytes = try? await fetcher.fetch(url, maxBytes: Self.maxBytes, hosts: hosts), bytes.count <= Self.maxBytes else {
                return nil
            }
            data = bytes
        }
        guard let art = Self.decode(data, key: key) else { return nil }
        cache.set(key, art)
        return art
    }

    /// Image bytes as a cover: an ImageIO thumbnail at `pixelSide`, and its tint. Pure.
    nonisolated static func decode(_ data: Data, key: String, pixelSide: Int = pixelSide) -> IslandAlbumArt? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= maxPixelSide, height <= maxPixelSide else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return IslandAlbumArt(key: key, image: image, tint: dominantColor(image))
    }

    /// The cover's dominant saturated color (`IslandAppIcon.dominantColor(rgba:)`, drawn at 24 × 24).
    nonisolated static func dominantColor(_ image: CGImage) -> IslandMusicTint.RGB? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn, let c = IslandAppIcon.dominantColor(rgba: pixels) else { return nil }
        return IslandMusicTint.RGB(r: c.r, g: c.g, b: c.b)
    }
}

// MARK: - Live

/// The one network call of the music face: the artwork URL the player gave.
struct LiveIslandArtworkFetcher: IslandArtworkFetching {
    struct Refused: Error {}

    nonisolated static let timeout: TimeInterval = 5
    /// Fetches this process started (tests assert it never moves).
    nonisolated static let fetches = Mutex(0)

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()

    func fetch(_ url: URL, maxBytes: Int, hosts: Set<String>?) async throws -> Data {
        guard IslandArtworkLoader.acceptableURL(url.absoluteString, hosts: hosts) != nil else { throw Refused() }
        Self.fetches.withLock { $0 += 1 }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await Self.session.bytes(for: request, delegate: HTTPSOnlyRedirects(hosts: hosts))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url.flatMap({ IslandArtworkLoader.acceptableURL($0.absoluteString, hosts: hosts) }) != nil,
              http.expectedContentLength <= Int64(maxBytes) else { throw Refused() }
        var data = Data()
        data.reserveCapacity(http.expectedContentLength > 0 ? Int(http.expectedContentLength) : 64 * 1024)
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes { throw Refused() }
        }
        return data
    }

    /// Follows a redirect only to another acceptable `https` URL on an allowed host.
    private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        let hosts: Set<String>?
        init(hosts: Set<String>?) { self.hosts = hosts }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.flatMap { IslandArtworkLoader.acceptableURL($0.absoluteString, hosts: hosts) } == nil ? nil : request
        }
    }
}
