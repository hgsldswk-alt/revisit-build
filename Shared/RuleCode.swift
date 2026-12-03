import Foundation

enum RuleCode {
    static let prefix = "REV1:"
    static let maximum = 64

    static func domainValid(_ domain: String) -> Bool {
        guard domain.count <= 253, domain == domain.lowercased(),
              domain.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }) else { return false }
        return domain.range(of: "^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil
    }

    static func nameValid(_ name: String) -> Bool {
        guard (1...24).contains(name.count), name == name.trimmingCharacters(in: .whitespaces) else { return false }
        return name.unicodeScalars.allSatisfy {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                || CharacterSet.nonBaseCharacters.contains($0) || " _-".unicodeScalars.contains($0)
        }
    }

    static func decode(_ code: String) throws -> [GroupRule] {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.count <= maximum * 4, code.count <= maximum, value.hasPrefix(prefix) else {
            throw RevisitError.invalidCode
        }
        let rules = try value.dropFirst(prefix.count).split(separator: ";", omittingEmptySubsequences: false).map { row in
            let parts = row.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, nameValid(parts[0]), domainValid(parts[1]) else { throw RevisitError.invalidCode }
            return GroupRule(group: parts[0], domain: parts[1])
        }
        guard !rules.isEmpty, Set(rules.map(\.domain)).count == rules.count else { throw RevisitError.invalidCode }
        return rules
    }

    static func encode(_ rules: [GroupRule]) throws -> String {
        let value = prefix + rules.map { $0.group + "=" + $0.domain }.joined(separator: ";")
        _ = try decode(value)
        return value
    }
}
