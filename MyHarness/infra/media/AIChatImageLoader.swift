import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AIChatImageLoader {
    typealias Embed = AIMarkdownContent.ImageEmbed
    static let automaticLoadingKey = "AIChat.autoLoadRemoteImages"

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    typealias RetryRequest = @MainActor @Sendable (URL) async throws -> URLRequest

    static func thumbnail(_ source: Embed.Source, retry: RetryRequest? = nil) async throws -> CGImage {
        switch source {
        case .remote(let url):
            do {
                guard let host = url.host(), await resolvesPublicly(host) else { throw URLError(.badURL) }
                return try decode(await download(URLRequest(url: url)))
            } catch {
                try Task.checkCancellation()
                guard let retry else { throw error }
                // Never forward app credentials to the image URL. Use a new request
                // built by the authenticated API client. Neither session follows redirects.
                let request = try await retry(url)
                return try decode(await download(request))
            }
        case .base64(let payload):
            guard let data = Data(base64Encoded: payload), data.count <= Embed.byteLimit else {
                throw URLError(.cannotDecodeContentData)
            }
            return try decode(data)
        }
    }

    private static func decode(_ data: Data) throws -> CGImage {
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1280,
            kCGImageSourceShouldCache: false,
        ]
        guard let image = CGImageSourceCreateWithData(data as CFData, options as CFDictionary),
              let type = CGImageSourceGetType(image) as String?,
              let mime = UTType(type)?.preferredMIMEType, Embed.mimeTypes.contains(mime),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, height <= 40_000_000 / width,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else {
            throw URLError(.cannotDecodeContentData)
        }
        return thumbnail
    }

    private static func download(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = request.value(forHTTPHeaderField: "Authorization") == nil ? 10 : 18
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 413 || response.expectedContentLength > Int64(Embed.byteLimit) {
            throw URLError(.dataLengthExceedsMaximum)
        }
        guard response.statusCode == 200,
              let mime = response.mimeType?.lowercased(), Embed.mimeTypes.contains(mime) else {
            throw URLError(.cannotDecodeContentData)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Embed.byteLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    // Check all DNS answers before connecting, including names mapped to LAN addresses.
    private static func resolvesPublicly(_ host: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var list: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, nil, &list) == 0, let head = list else {
                    continuation.resume(returning: false)
                    return
                }
                defer { freeaddrinfo(head) }
                var cursor = list
                while let entry = cursor?.pointee {
                    guard isPublic(entry.ai_addr) else {
                        continuation.resume(returning: false)
                        return
                    }
                    cursor = entry.ai_next
                }
                continuation.resume(returning: true)
            }
        }
    }

    private static func isPublic(_ address: UnsafePointer<sockaddr>) -> Bool {
        let raw = UnsafeRawPointer(address)
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            let ip = raw.load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian
            return isPublicIPv4(ip)
        case AF_INET6:
            let ip = raw.load(as: sockaddr_in6.self).sin6_addr
            return withUnsafeBytes(of: ip) { isPublicIPv6(Array($0)) }
        default:
            return false
        }
    }

    private static func isPublicIPv4(_ ip: UInt32) -> Bool {
        switch (ip >> 24, (ip >> 16) & 255) {
        case (0, _), (10, _), (100, 64...127), (127, _), (169, 254),
             (172, 16...31), (192, 168), (198, 18...19), (224..., _): return false
        default: return true
        }
    }

    static func isPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        // IPv6-only mobile networks can synthesize a NAT64 address for an IPv4-only host.
        let prefix = bytes.prefix(12)
        if prefix.elementsEqual([0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]) ||
            prefix.elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff]) {
            return isPublicIPv4(bytes.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        }
        return bytes[0] & 0xe0 == 0x20
    }
}
