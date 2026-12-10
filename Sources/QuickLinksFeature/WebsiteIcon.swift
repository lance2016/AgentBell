import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WebsiteIcon {
    private static let maxDownload = 512 * 1024
    private static let maxUpload = 12 * 1024 * 1024

    static func find(in destinations: [URL]) async -> Data? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var fetchedIcons: Set<URL> = []
        for destination in destinations {
            guard !Task.isCancelled, var page = URLComponents(url: destination, resolvingAgainstBaseURL: false) else { break }
            page.fragment = nil
            page.query = nil
            page.user = nil
            page.password = nil
            guard let pageURL = page.url else { continue }
            let response = await fetch(pageURL, using: session)
            let base = response?.url ?? pageURL
            let html = response.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
            var candidates = declaredIcons(in: html, relativeTo: base)
            if let fallback = URL(string: "/favicon.ico", relativeTo: base)?.absoluteURL {
                candidates.append(fallback)
            }
            for url in candidates where fetchedIcons.insert(url).inserted {
                guard !Task.isCancelled else { return nil }
                if let result = await fetch(url, using: session), let icon = thumbnail(result.data) {
                    return icon
                }
            }
        }
        return nil
    }

    static func declaredIcons(in html: String, relativeTo page: URL) -> [URL] {
        let tags = /(?i)<link\b(?:[^>"']|"[^"]*"|'[^']*')*>/
        let attributes = /(?i)([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/
        return html.matches(of: tags).prefix(80).compactMap { tag in
            var values: [String: String] = [:]
            for match in tag.output.matches(of: attributes) {
                values[match.1.lowercased()] = String(match.2 ?? match.3 ?? match.4 ?? "")
            }
            guard let rel = values["rel"]?.lowercased().split(whereSeparator: \.isWhitespace),
                  rel.contains(where: { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"].contains($0) }),
                  let href = values["href"], !href.isEmpty,
                  let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.user == nil, url.password == nil
            else { return nil }
            return url
        }
    }

    private static func fetch(_ url: URL, using session: URLSession) async -> (data: Data, url: URL)? {
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let finalURL = http.url, http.expectedContentLength <= maxDownload
            else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maxDownload, !Task.isCancelled else { return nil }
                data.append(byte)
            }
            return (data, finalURL)
        } catch {
            return nil
        }
    }

    static func importImage(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxUpload,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= maxUpload
        else { return nil }
        return thumbnail(data)
    }

    private static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 96
              ] as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, nil)
        return CGImageDestinationFinalize(writer) ? output as Data : nil
    }
}
