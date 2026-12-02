/// Which model proposes a proofread's fixes. Apple's model where it is available, except in Arabic, where it
/// proposed nothing; the suggestion model in Arabic, and wherever its examples cover the language when Apple's
/// model is unavailable; else neither, which leaves the spell checker when the suggestion model scores.
public enum FixProposer: Sendable, Equatable, CustomStringConvertible {
    case suggestionModel(ExampleProofreader)
    case apple
    case none

    /// On passages with error kinds its examples do not show, the suggestion model fixed fewer errors than Apple's
    /// model in English, French, German and Spanish (`gw-eval --proofread`), so there it stands in only for Apple's.
    static let suggestionModelFirst: Set<String> = ["ar"]

    public init(language: String?, suggestionModelReady: Bool, appleModelAvailable: Bool) {
        let proofreader = suggestionModelReady ? ExampleProofreader(language: language) : nil
        if let proofreader, !appleModelAvailable || Self.suggestionModelFirst.contains(proofreader.language) {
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
