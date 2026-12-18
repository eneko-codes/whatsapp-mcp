import Foundation

public struct MediaExporter: Sendable {
    public let destination: URL

    public init(destination: URL) {
        self.destination = destination
    }

    public enum ExportError: Error, Equatable {
        case destinationDenied
        case failed(reason: String, path: String)
        case incomplete(path: String)
    }

    public func export(_ source: URL, byteCount: Int64) throws -> URL {
        let name = source.lastPathComponent.displaySafe
        let staging = destination.appendingPathComponent(
            ".whatsapp-export-\(UUID().uuidString)", isDirectory: false)
        do {
            try FileManager.default.copyItem(at: source, to: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw Self.classify(error, path: staging.path)
        }
        defer { try? FileManager.default.removeItem(at: staging) }
        guard let copied = try? MediaFiles.facts(of: staging), copied.byteCount == byteCount else {
            throw ExportError.incomplete(path: staging.path)
        }
        var number = 1
        while true {
            let target = destination.appendingPathComponent(
                Self.numbered(name, number), isDirectory: false)
            do {
                try FileManager.default.moveItem(at: staging, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            } catch {
                throw Self.classify(error, path: target.path)
            }
        }
    }

    private static func classify(_ error: any Error, path: String) -> ExportError {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.fileWriteNoPermission.rawValue {
            return .destinationDenied
        }
        if nsError.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(nsError.code) {
            return .destinationDenied
        }
        return .failed(reason: error.localizedDescription, path: path)
    }

    static func numbered(_ name: String, _ number: Int) -> String {
        guard number > 1 else { return name }
        let path = name as NSString
        let stem = "\(path.deletingPathExtension) \(number)"
        return path.pathExtension.isEmpty ? stem : "\(stem).\(path.pathExtension)"
    }
}
