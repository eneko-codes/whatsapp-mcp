import Foundation
import UniformTypeIdentifiers

public struct MediaFiles: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public init(containerDirectory: URL) {
        self.root = containerDirectory.appendingPathComponent("Message/Media", isDirectory: true)
    }

    public func contained(_ candidate: String) -> URL? {
        Self.contained(candidate, in: root)
    }

    static func contained(_ candidate: String, in root: URL) -> URL? {
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(resolvedRoot.path + "/"),
            FileManager.default.fileExists(atPath: resolved.path)
        else { return nil }
        return resolved
    }

    public struct FileFacts: Sendable, Equatable {
        public var mimeType: String
        public var byteCount: Int64
    }

    public enum FileError: Error, Equatable {
        case notARegularFile
        case accessDenied(String)
    }

    public static func facts(of url: URL) throws -> FileFacts {
        if FileAccess.probe(url.path) == .denied { throw FileError.accessDenied(url.path) }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, let size = values.fileSize
        else { throw FileError.notARegularFile }
        return FileFacts(mimeType: mimeType(of: url), byteCount: Int64(size))
    }

    public static func mimeType(of url: URL) -> String {
        UTType(filenameExtension: url.pathExtension.lowercased())?.preferredMIMEType
            ?? "application/octet-stream"
    }
}
