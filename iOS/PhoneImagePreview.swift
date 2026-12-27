import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fetch only a T3-issued image from the paired server. No cookies, access
/// tokens, signed URLs or original files are included in the Watch reply.
enum PhoneImagePreview {
    private static let maxInputBytes = 20 * 1024 * 1024
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 18
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: AssetDelegate(), delegateQueue: nil)
    }()

    private final class AssetDelegate: NSObject, URLSessionDownloadDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > maxInputBytes { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }

    static func assetURL(base: String, relative: String) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, relative.hasPrefix("/api/assets/"),
              parts[3].range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              parts[3] != ".", parts[3] != "..",
              let name = parts[4].removingPercentEncoding, !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
              let origin = URL(string: base), ["https", "http"].contains(origin.scheme),
              origin.host != nil, origin.user == nil, origin.password == nil,
              let url = URL(string: relative, relativeTo: origin)?.absoluteURL,
              url.host == origin.host, url.port == origin.port, url.scheme == origin.scheme,
              url.query == nil, url.fragment == nil else { throw PreviewError.unavailable }
        return url
    }

    static func load(_ request: ThreadImageRequest) async throws -> Data {
        struct Asset: Decodable { let relativeUrl: String }
        guard let env = KeychainStore.loadEnvironments().first(where: { $0.id == request.environmentId }) else {
            throw PreviewError.unavailable
        }
        let result = try await T3CommandRelay.shared.resolveImage(request)
        let asset = try JSONDecoder().decode(Asset.self, from: result)
        let url = try assetURL(base: env.httpBaseURL, relative: asset.relativeUrl)
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else {
            throw PreviewError.unavailable
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, size <= maxInputBytes else { throw PreviewError.tooLarge }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw PreviewError.unavailable }
        return try encode(source)
    }

    // Keep enough detail for Crown zoom without a second download. Image I/O
    // subsamples the original and applies EXIF orientation before compression.
    static func encode(_ source: CGImageSource) throws -> Data {
        guard let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "public.heic", "public.heif", "org.webmproject.webp",
               "com.compuserve.gif", "public.avif"].contains(type),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else {
            throw PreviewError.unavailable
        }
        guard width <= 100_000_000 / height else { throw PreviewError.tooLarge }

        for limit in [896, 640, 448, 320, 224] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw PreviewError.unavailable
            }
            if type == UTType.png.identifier, let png = compressed(thumb, type: .png, options: [:]) { return png }
            for quality in [0.82, 0.58] {
                let jpegOptions: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: quality,
                    kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)
                ]
                if let jpeg = compressed(thumb, type: .jpeg, options: jpegOptions) { return jpeg }
            }
        }
        throw PreviewError.tooLarge
    }

    private static func compressed(_ image: CGImage, type: UTType, options: [CFString: Any]) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= ThreadImageRequest.maxReplyBytes else { return nil }
        return output as Data
    }
}
