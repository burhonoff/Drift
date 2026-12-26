/// Таблица в формате CSV (RFC 4180): запятые между полями, CRLF между строками.
public struct CSV: Sendable {
    /// С меткой порядка байтов Excel правильно открывает кириллицу.
    public private(set) var text = "\u{FEFF}"

    public init(header: [String]) { append(header) }

    public mutating func append(_ fields: [String]) {
        text += fields.map(Self.escape).joined(separator: ",")
        text += "\r\n"
    }

    private static func escape(_ field: String) -> String {
        // Сравниваем скаляры: «\r\n» в Swift — один символ, отличный и от «\r», и от «\n».
        guard field.unicodeScalars.contains(where: { ",\"\r\n".unicodeScalars.contains($0) }) else { return field }
        var quoted = "\""
        for scalar in field.unicodeScalars {
            if scalar == "\"" { quoted.unicodeScalars.append(scalar) }
            quoted.unicodeScalars.append(scalar)
        }
        return quoted + "\""
    }
}
