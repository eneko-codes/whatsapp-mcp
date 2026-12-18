import Foundation

public enum JIDDisplay {

    public static func identity(
        _ jid: String, profileNames: [String: String]
    ) -> Identity {
        Identity(jid: jid, displayName: render(jid, profileNames: profileNames))
    }

    public static func render(_ jid: String, profileNames: [String: String]) -> String {
        if let name = profileNames[jid], !name.isEmpty {
            return name
        }
        return phoneNumber(jid) ?? jid
    }

    private static func phoneNumber(_ jid: String) -> String? {
        guard let atIndex = jid.firstIndex(of: "@") else { return nil }
        let domain = jid[jid.index(after: atIndex)...]
        guard domain == "s.whatsapp.net" else { return nil }
        let prefix = jid[jid.startIndex..<atIndex]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return nil }
        return "+\(prefix)"
    }

    public static func mentions(in text: String, profileNames: [String: String])
        -> (text: String, mentions: [Mention])
    {
        guard text.contains("@") else { return (text, []) }
        var result = ""
        var found: [Mention] = []
        var remainder = Substring(text)
        while let atIndex = remainder.firstIndex(of: "@") {
            result += remainder[remainder.startIndex..<atIndex]
            let afterAt = remainder.index(after: atIndex)
            let digits = remainder[afterAt...].prefix { $0.isNumber }
            if digits.count >= 5 {
                let name = profileNames["\(digits)@lid"].flatMap { $0.isEmpty ? nil : $0 }
                found.append(Mention(digits: String(digits), name: name))
                if let name {
                    result += "@\(name) (\(digits))"
                } else {
                    result += remainder[atIndex..<digits.endIndex]
                }
            } else {
                result += remainder[atIndex..<digits.endIndex]
            }
            remainder = remainder[digits.endIndex...]
        }
        result += remainder
        return (result, found)
    }
}
