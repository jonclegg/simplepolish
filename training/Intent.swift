import Accelerate
import CoreML
import Foundation

/// Experimental only. Score a short example before cleanup without replacing
/// the keyboard's Core ML package or changing the installed keyboard.
struct Intent {
    struct Score {
        let name: Float
        let preserve: Float
        let restart: Float
    }

    enum Failure: Error {
        case invalidWeights(String)
        case unexpectedOutput
        case unsupportedExample
    }

    private static let width = 5001
    private let name: [Float]
    private let preserve: [Float]
    private let restart: [Float]

    init(directory: URL) throws {
        func load(_ decision: String) throws -> [Float] {
            let data = try Data(contentsOf: directory.appendingPathComponent(decision + ".bin"))
            guard data.count == (Self.width + 1) * MemoryLayout<Float>.size else {
                throw Failure.invalidWeights(decision)
            }
            let weights = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard weights.allSatisfy(\.isFinite) else { throw Failure.invalidWeights(decision) }
            return weights
        }
        name = try load("name")
        preserve = try load("preserve")
        restart = try load("restart")
    }

    func scores(_ words: [String], runner: EditTaggerRunner) throws -> [Score] {
        let encoded = runner.tokenizer.encodeGECToRWords(["$START"] + words)
        guard encoded.wordStartIndices.count == words.count + 1 else { throw Failure.unsupportedExample }
        let output = try runner.runForwardPass(tokenIds: encoded.tokenIds, maskIndex: 0).labelLogits
        guard output.shape.map(\.intValue) == [1, 128, Self.width],
              output.dataType == .float16 || output.dataType == .float32 else { throw Failure.unexpectedOutput }
        let strides = output.strides.map(\.intValue)
        var row = [Float](repeating: 0, count: Self.width)
        return output.withUnsafeBytes { buffer in
            encoded.wordStartIndices.dropFirst().map { position in
                let start = position * strides[1]
                if output.dataType == .float16 {
                    let data = buffer.bindMemory(to: Float16.self)
                    for index in row.indices { row[index] = Float(data[start + index * strides[2]]) }
                } else {
                    let data = buffer.bindMemory(to: Float.self)
                    for index in row.indices { row[index] = data[start + index * strides[2]] }
                }
                func classify(_ weights: [Float]) -> Float {
                    var value: Float = 0
                    vDSP_dotpr(row, 1, weights, 1, &value, vDSP_Length(Self.width))
                    return value + weights[Self.width]
                }
                return Score(name: classify(name), preserve: classify(preserve), restart: classify(restart))
            }
        }
    }
}
