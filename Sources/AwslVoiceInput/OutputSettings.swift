import Foundation

struct OutputSettings: Equatable {
    static let endingPunctuationKeep = ""
    static let endingPunctuationRemove = "__remove__"

    var useSenseVoiceITN: Bool
    var insertSpaceBetweenCJKAndLatin: Bool
    var endingPunctuation: String

    static let `default` = OutputSettings(
        useSenseVoiceITN: true,
        insertSpaceBetweenCJKAndLatin: false,
        endingPunctuation: endingPunctuationKeep
    )
}

@MainActor
final class OutputSettingsStore {
    private let defaults = UserDefaults.standard
    private let keyUseSenseVoiceITN = "output.useSenseVoiceITN"
    private let keyInsertSpace = "output.insertSpaceBetweenCJKAndLatin"
    private let keyEndingPunctuation = "output.endingPunctuation"

    func load() -> OutputSettings {
        OutputSettings(
            useSenseVoiceITN: defaults.object(forKey: keyUseSenseVoiceITN) as? Bool ?? OutputSettings.default.useSenseVoiceITN,
            insertSpaceBetweenCJKAndLatin: defaults.bool(forKey: keyInsertSpace),
            endingPunctuation: defaults.string(forKey: keyEndingPunctuation) ?? OutputSettings.default.endingPunctuation
        )
    }

    func save(_ settings: OutputSettings) {
        defaults.set(settings.useSenseVoiceITN, forKey: keyUseSenseVoiceITN)
        defaults.set(settings.insertSpaceBetweenCJKAndLatin, forKey: keyInsertSpace)
        defaults.set(settings.endingPunctuation, forKey: keyEndingPunctuation)
    }
}

enum OutputTextFormatter {
    static func format(_ text: String, settings: OutputSettings) -> String {
        var output = text
        if settings.insertSpaceBetweenCJKAndLatin {
            output = insertSpacesBetweenCJKAndLatin(output)
        }
        output = applyEndingPunctuation(output, mode: settings.endingPunctuation)
        return output
    }

    private static func insertSpacesBetweenCJKAndLatin(_ text: String) -> String {
        var output = ""
        var previous: Character?

        for character in text {
            if let previous, needsSpaceBetween(previous, character) {
                output.append(" ")
            }
            output.append(character)
            previous = character
        }

        return output
    }

    private static func needsSpaceBetween(_ lhs: Character, _ rhs: Character) -> Bool {
        if lhs.isWhitespaceLike || rhs.isWhitespaceLike { return false }
        if lhs.isPunctuationLike || rhs.isPunctuationLike { return false }
        return (lhs.isCJKLike && rhs.isLatinOrDigitLike) || (lhs.isLatinOrDigitLike && rhs.isCJKLike)
    }

    private static func applyEndingPunctuation(_ text: String, mode: String) -> String {
        if mode == OutputSettings.endingPunctuationKeep { return text }
        if mode == OutputSettings.endingPunctuationRemove {
            return removeEndingPunctuation(text)
        }

        let punctuation = mode.trimmingCharacters(in: .whitespacesAndNewlines)
        if punctuation.isEmpty { return text }

        return removeEndingPunctuation(text) + punctuation
    }

    private static func removeEndingPunctuation(_ text: String) -> String {
        var result = text
        while let last = result.last, last.isWhitespaceLike {
            result.removeLast()
        }
        while let last = result.last, last.isSentenceEndingPunctuation {
            result.removeLast()
        }
        return result
    }
}

private extension Character {
    var isWhitespaceLike: Bool {
        unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    var isLatinOrDigitLike: Bool {
        unicodeScalars.allSatisfy { scalar in
            (0x30...0x39).contains(scalar.value)
                || (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
        }
    }

    var isCJKLike: Bool {
        unicodeScalars.contains { scalar in
            (0x3400...0x4DBF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x20000...0x2A6DF).contains(scalar.value)
                || (0x2A700...0x2B73F).contains(scalar.value)
                || (0x2B740...0x2B81F).contains(scalar.value)
                || (0x2B820...0x2CEAF).contains(scalar.value)
        }
    }

    var isPunctuationLike: Bool {
        unicodeScalars.allSatisfy { scalar in
            CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
        }
    }

    var isSentenceEndingPunctuation: Bool {
        ["。", "！", "？", ".", "!", "?", "…"].contains(String(self))
    }
}
