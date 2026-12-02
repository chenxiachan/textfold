import Foundation
import FoundationModels

public struct AppleModelProvider: ModelProvider {
    public let id = "apple-foundation-models"
    public let name = "Apple Intelligence"

    public init() {}

    public var unavailableReason: String? {
        guard #available(iOS 27.0, macOS 27.0, *) else {
            return "Apple Intelligence requires a newer operating system. Choose another model."
        }
        return switch SystemLanguageModel.default.availability {
        case .available:
            nil
        case .unavailable(.deviceNotEligible):
            "This device does not support Apple Intelligence. Choose another model in AI settings."
        case .unavailable(.appleIntelligenceNotEnabled):
            "Turn on Apple Intelligence in Settings or choose another model."
        case .unavailable(.modelNotReady):
            "The on-device model is still preparing. Try again when it is ready."
        case .unavailable:
            "The on-device model is unavailable. Try again or choose another model."
        }
    }

    public func generate(_ request: ModelRequest) async throws -> Data {
        if let unavailableReason {
            throw IntelligenceError.modelUnavailable(unavailableReason)
        }

        guard #available(iOS 27.0, macOS 27.0, *) else {
            throw IntelligenceError.modelUnavailable("Apple Intelligence requires a newer operating system.")
        }
        let session = LanguageModelSession(instructions: Instructions(request.instructions))
        do {
            let response = try await session.respond(
                to: Prompt(request.inputJSON),
                schema: request.schema,
                options: GenerationOptions(samplingMode: .greedy)
            )
            return Data(response.content.jsonString.utf8)
        } catch {
            try Task.checkCancellation()
            if let unavailableReason { throw IntelligenceError.modelUnavailable(unavailableReason) }
            if case LanguageModelError.contextSizeExceeded = error {
                throw IntelligenceError.contextTooLarge
            }
            throw IntelligenceError.modelFailed
        }
    }
}
