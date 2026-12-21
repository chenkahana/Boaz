import Foundation
import Tokenizers

private struct Fixtures: Decodable {
    let input: [String: [Int]]
}

@main
struct TokenizerProbe {
    static func main() async throws {
        enum ProbeError: Error { case arguments, config, mismatch }
        guard CommandLine.arguments.count == 3 else { throw ProbeError.arguments }
        let input = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.copyItem(at: input.appendingPathComponent("tokenizer.json"),
                                         to: scratch.appendingPathComponent("tokenizer.json"))
        let sourceConfig = try Data(contentsOf: input.appendingPathComponent("tokenizer_config.json"))
        guard var config = try JSONSerialization.jsonObject(with: sourceConfig) as? [String: Any],
              config["tokenizer_class"] as? String == "PreTrainedTokenizerFast" else { throw ProbeError.config }
        // Upstream's generic metadata otherwise chooses BPE; the pinned tokenizer.json is SentencePiece Unigram.
        config["tokenizer_class"] = "XLMRobertaTokenizer"
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
            .write(to: scratch.appendingPathComponent("tokenizer_config.json"))
        let tokenizer = try await AutoTokenizer.from(modelFolder: scratch, strict: true)
        let golden = try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: fixtures))
        var count = 0
        for (text, ids) in golden.input.sorted(by: { $0.key < $1.key }) {
            let actual = tokenizer.encode(text: text)
            if actual != ids {
                print("Fixture \(count) mismatch: expected \(ids), received \(actual)")
                throw ProbeError.mismatch
            }
            count += 1
        }
        guard count == 40 else { throw ProbeError.mismatch }
        print("Tokenizer proof: \(count)/40 Hebrew, English and cross-language input token sequences match")
    }
}
