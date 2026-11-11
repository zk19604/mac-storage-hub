import Foundation

/// Plain-text presentation for untrusted local labels and paths; never used as a filesystem path.
public enum DisplayText {
    public static func escaped(_ value: String) -> String {
        var result = "", bytes = 0
        for scalar in value.unicodeScalars {
            let piece: String
            if scalar == "\\" { piece = "\\\\" }
            else if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format ||
                        scalar.properties.generalCategory == .lineSeparator || scalar.properties.generalCategory == .paragraphSeparator {
                piece = "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else { piece = String(scalar) }
            guard bytes + piece.utf8.count <= 4096 else { return result + "…" }
            bytes += piece.utf8.count
            result += piece
        }
        return result
    }
}
