import CryptoKit
import Foundation

enum DownloadError: LocalizedError {
    case invalidURL(String)
    case httpStatus(Int, String)
    case checksumMismatch(expected: String, actual: String)
    case allMirrorsFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let s): return "无效下载地址: \(s)"
        case .httpStatus(let code, let url): return "下载失败 (HTTP \(code)): \(url)"
        case .checksumMismatch(let expected, let actual):
            return "文件完整性校验未通过 (预期 \(expected.prefix(12))..., 实际 \(actual.prefix(12))...)"
        case .allMirrorsFailed(let detail):
            return "所有可用镜像均下载失败：\(detail)"
        }
    }
}

final class DownloadEngine {
    static let shared = DownloadEngine()

    let cacheDirectory: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDirectory = caches.appendingPathComponent("VibeEnvStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func cacheSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearCache() throws {
        let contents = try FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
        for item in contents {
            try FileManager.default.removeItem(at: item)
        }
    }

    /// 按顺序尝试主源与备源，支持 Range 断点续传与可选 SHA-256 校验
    func download(
        urls: [String],
        fileName: String,
        expectedSha256: String? = nil,
        onProgress: @escaping @Sendable (Int64, Int64, Double) -> Void
    ) async throws -> URL {
        let finalURL = cacheDirectory.appendingPathComponent(fileName)

        // 若本地已有完整缓存且校验通过则直接复用
        if FileManager.default.fileExists(atPath: finalURL.path) {
            if let expected = expectedSha256, !expected.isEmpty {
                let actual = try computeSha256(fileURL: finalURL)
                if actual.caseInsensitiveCompare(expected) == .orderedSame {
                    let size = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                    onProgress(size, max(size, 1), 0)
                    return finalURL
                } else {
                    try? FileManager.default.removeItem(at: finalURL)
                }
            } else {
                let size = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                if size > 1024 {
                    onProgress(size, size, 0)
                    return finalURL
                }
            }
        }

        var errors: [String] = []
        for urlString in urls {
            guard let url = URL(string: urlString) else {
                errors.append("无效链接 \(urlString)")
                continue
            }
            do {
                let file = try await downloadSingle(url: url, destination: finalURL, onProgress: onProgress)
                if let expected = expectedSha256, !expected.isEmpty {
                    let actual = try computeSha256(fileURL: file)
                    if actual.caseInsensitiveCompare(expected) != .orderedSame {
                        try? FileManager.default.removeItem(at: file)
                        throw DownloadError.checksumMismatch(expected: expected, actual: actual)
                    }
                }
                return file
            } catch {
                errors.append("\(url.host ?? urlString): \(error.localizedDescription)")
            }
        }

        throw DownloadError.allMirrorsFailed(errors.joined(separator: " | "))
    }

    private func downloadSingle(
        url: URL,
        destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64, Double) -> Void
    ) async throws -> URL {
        let partURL = destination.appendingPathExtension("part")
        var existingBytes: Int64 = 0
        if FileManager.default.fileExists(atPath: partURL.path),
           let attr = try? FileManager.default.attributesOfItem(atPath: partURL.path),
           let size = attr[.size] as? Int64 {
            existingBytes = size
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue("VibeEnvStudio/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if existingBytes > 0 {
            request.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
        }

        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DownloadError.httpStatus(-1, url.absoluteString)
        }

        let isResumed = (http.statusCode == 206 && existingBytes > 0)
        if http.statusCode == 416 {
            // Range 越界，清理旧分片重下
            try? FileManager.default.removeItem(at: partURL)
            return try await downloadSingle(url: url, destination: destination, onProgress: onProgress)
        }
        guard (200...299).contains(http.statusCode) else {
            throw DownloadError.httpStatus(http.statusCode, url.absoluteString)
        }

        if !isResumed {
            existingBytes = 0
            try? FileManager.default.removeItem(at: partURL)
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }

        let expectedAdditional = http.expectedContentLength
        let totalExpected: Int64 = expectedAdditional > 0 ? (existingBytes + expectedAdditional) : -1

        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        if isResumed {
            try handle.seekToEnd()
        }

        var received = existingBytes
        var buffer = Data()
        buffer.reserveCapacity(65_536)

        var lastReportTime = Date()
        var lastReportBytes = received

        for try await byte in asyncBytes {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                let now = Date()
                let elapsed = now.timeIntervalSince(lastReportTime)
                if elapsed >= 0.25 {
                    let speed = Double(received - lastReportBytes) / elapsed
                    onProgress(received, totalExpected, speed)
                    lastReportTime = now
                    lastReportBytes = received
                }
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
            buffer.removeAll()
        }
        onProgress(received, max(totalExpected, received), 0)

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partURL, to: destination)
        return destination
    }

    func computeSha256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
