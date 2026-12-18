import Foundation

enum FileAccess: Equatable {
    case readable
    case missing
    case denied
    case other(Int32)

    static func probe(_ path: String) -> FileAccess {
        var descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        while descriptor < 0, errno == EINTR {
            descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        }
        if descriptor >= 0 {
            close(descriptor)
            return .readable
        }
        return classify(errno)
    }

    static func classify(_ code: Int32) -> FileAccess {
        switch code {
        case ENOENT, ENOTDIR: return .missing
        case EPERM, EACCES: return .denied
        default: return .other(code)
        }
    }
}
