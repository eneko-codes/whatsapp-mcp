import Foundation

enum ProtobufWire {
    struct Field: Equatable {
        let number: Int
        let integer: UInt64?
        let bytes: Data?

        var string: String? { bytes.flatMap { String(data: $0, encoding: .utf8) } }
    }

    static func fields(_ data: Data) -> [Field] {
        var result: [Field] = []
        var index = data.startIndex
        let end = data.endIndex

        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < end, shift < 64 {
                let byte = data[index]
                index = data.index(after: index)
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        while index < end {
            guard let key = varint(), key >> 3 > 0, key >> 3 <= UInt64(Int32.max) else { return [] }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return [] }
                result.append(Field(number: number, integer: value, bytes: nil))
            case 1, 5:
                let width = (key & 7) == 1 ? 8 : 4
                guard end - index >= width else { return [] }
                index = data.index(index, offsetBy: width)
            case 2:
                guard let length = varint(), length <= UInt64(end - index) else { return [] }
                let stop = data.index(index, offsetBy: Int(length))
                result.append(Field(number: number, integer: nil, bytes: data[index..<stop]))
                index = stop
            default:
                return []
            }
        }
        return result
    }
}
