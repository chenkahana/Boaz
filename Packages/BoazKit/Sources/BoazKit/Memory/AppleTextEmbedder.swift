import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage

/// Apple's on-device sentence embedding (`NLEmbedding`). Nothing leaves the device. Returns nil when the language
/// model isn't available, and search then falls back to words.
public struct AppleTextEmbedder: TextEmbedder {
    public init() {}

    public func embed(_ text: String) -> [Float]? {
        guard let model = NLEmbedding.sentenceEmbedding(for: .english),
              let vector = model.vector(for: String(text.prefix(1_000))) else { return nil }
        return vector.map { Float($0) }
    }
}
#endif
