import Foundation

extension String {
    var displaySafe: String {
        var result = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
                result.append(" ")
            case 0x00...0x1F, 0x7F...0x9F:
                continue
            case 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF,
                0x2060...0x2064, 0x061C, 0x180E, 0xFFF9...0xFFFB, 0x00AD, 0x034F,
                0xE0000...0xE007F:
                continue
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    var quotedBlock: String {
        let lines = replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: "\n\r\u{85}\u{2028}\u{2029}"))
        return lines.map { "  │ " + $0.displaySafe }.joined(separator: "\n")
    }
}
