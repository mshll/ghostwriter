/// Which model proposes a proofread's fixes: the suggestion model where its examples cover the language, else
/// Apple's model when it is available, else neither, which leaves the spell checker when the suggestion model scores.
public enum FixProposer: Sendable, Equatable, CustomStringConvertible {
    case suggestionModel(ExampleProofreader)
    case apple
    case none

    public init(language: String?, suggestionModelReady: Bool, appleModelAvailable: Bool) {
        if suggestionModelReady, let proofreader = ExampleProofreader(language: language) {
            self = .suggestionModel(proofreader)
        } else {
            self = appleModelAvailable ? .apple : .none
        }
    }

    /// The suggestion model also scores the fixes, so `Corrector` runs it to propose before any scoring.
    public var runsOnTheScoringModel: Bool {
        if case .suggestionModel = self { true } else { false }
    }

    public var description: String {
        switch self {
        case .suggestionModel(let proofreader): "the suggestion model (\(proofreader.language))"
        case .apple: "Apple's model"
        case .none: "the spell checker alone"
        }
    }
}
