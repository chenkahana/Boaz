import CoreML
import Foundation

/// Local runner for the pinned multilingual E5 small Core ML graph. The owner supplies a verified compiled model
/// and a parity-tested tokenizer, independently of whether the assets are bundled or provisioned separately.
/// Tokenization takes the whole E5-prefixed text and returns ids including beginning/end markers, without padding.
public final class CoreMLPageMemoryEmbedding: PageMemorySemanticEmbedding, @unchecked Sendable {
    public let version: String
    public var dimensions: Int { Self.outputWidth }
    private static let outputWidth = 384
    private static let sequenceLength = 256
    private static let padID: Int32 = 1
    private static let endID: Int32 = 2
    private static let vocabularySize = 250_002

    private let model: MLModel
    private let tokenizer: @Sendable (String) throws -> [Int]
    private let calibration: @Sendable (Float) -> Double
    // Background re-embedding and a foreground query may use the same model. Serialize access to Core ML.
    private let inferenceLock = NSLock()

    public enum ModelError: Error {
        case invalidModelLocation, incompatibleModel, invalidTokens, invalidModelOutput
    }

    public init(compiledModel: URL, version: String, tokenizer: @escaping @Sendable (String) throws -> [Int],
                calibration: @escaping @Sendable (Float) -> Double) throws {
        guard compiledModel.isFileURL, compiledModel.pathExtension == "mlmodelc", !version.isEmpty else {
            throw ModelError.invalidModelLocation
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let model = try MLModel(contentsOf: compiledModel, configuration: config)
        let description = model.modelDescription
        let inputs = description.inputDescriptionsByName
        let outputs = description.outputDescriptionsByName
        guard Set(inputs.keys) == Set(["input_ids", "attention_mask"]),
              ["input_ids", "attention_mask"].allSatisfy({ name in
                  guard let constraint = inputs[name]?.multiArrayConstraint else { return false }
                  return constraint.dataType == .int32 && constraint.shape.map(\.intValue) == [1, Self.sequenceLength]
              }), let result = outputs["embeddings"]?.multiArrayConstraint,
              result.shape.map(\.intValue) == [1, Self.outputWidth] else { throw ModelError.incompatibleModel }
        self.model = model
        self.version = version
        self.tokenizer = tokenizer
        self.calibration = calibration
    }

    public func embed(_ text: String, as input: PageMemorySemanticInput) throws -> [Float]? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let prefix: String
        switch input {
        case .passage: prefix = "passage: "
        case .query: prefix = "query: "
        }
        // Capture already limits primary passages; cap pathological unusually long summaries/query inputs before
        // tokenization too. Truncating token ids below always keeps EOS at the end of the last real token.
        let tokens = try tokenizer(prefix + String(text.prefix(8_000)))
        guard tokens.first == 0, tokens.last == Int(Self.endID),
              tokens.allSatisfy({ (0..<Self.vocabularySize).contains($0) }) else { throw ModelError.invalidTokens }
        let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: Self.sequenceLength)], dataType: .int32)
        let mask = try MLMultiArray(shape: [1, NSNumber(value: Self.sequenceLength)], dataType: .int32)
        let length = min(tokens.count, Self.sequenceLength)
        for index in 0..<Self.sequenceLength {
            let token: Int32
            if index >= length { token = Self.padID }
            else if index == length - 1 { token = Self.endID }
            else { token = Int32(tokens[index]) }
            inputIDs[index] = NSNumber(value: token)
            mask[index] = NSNumber(value: index < length ? 1 : 0)
        }
        let features = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIDs), "attention_mask": MLFeatureValue(multiArray: mask),
        ])
        let prediction = try inferenceLock.withLock { try model.prediction(from: features) }
        guard let output = prediction.featureValue(for: "embeddings")?.multiArrayValue,
              output.count == dimensions else { throw ModelError.invalidModelOutput }
        let vector = (0..<dimensions).map { output[$0].floatValue }
        guard vector.allSatisfy(\.isFinite), vector.contains(where: { $0 != 0 }) else {
            throw ModelError.invalidModelOutput
        }
        return vector
    }

    public func confidence(forCosine cosine: Float) -> Double { calibration(cosine) }
}
