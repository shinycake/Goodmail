public import FoundationModels
public import MailCore

/// One request to Apple's models: what a feature asks, and how it may be answered. A feature supplies the words and
/// the shape of the answer; `SenseEngine` chooses the model, runs it and turns every failure into a `SenseFailure`.
public struct SenseRequest<Output: Generable & Sendable>: Sendable {
    /// Which of the system model's tunings answers it on the device.
    public enum UseCase: Sendable {
        case general
        /// Always answers with tags, for sorting and labelling.
        case contentTagging
    }

    /// How strictly the system model's safety guardrails read the request and its answer on the device.
    public enum Guardrails: Sendable {
        case standard
        /// Lets the model transform text people wrote, such as summarizing an email, more freely. Apple applies it
        /// to text answers only: an answer of a generated type runs the standard guardrails anyway.
        case permissiveTransformations
    }

    /// The app's own words only. The model follows instructions over the prompt, so nothing from an email goes here
    /// (Apple's safety guidance: it would let an email steer the model).
    public var instructions: String
    /// What to read, with anything from an email framed by the app's own words.
    public var prompt: String
    public var policy: SenseRoute.Policy
    public var priority: SensePriority
    public var useCase: UseCase
    public var guardrails: Guardrails
    /// How long the model may take before the request stops, which also guards against a reported framework hang.
    public var timeout: Duration
    /// The text the prompt carries from the email, which decides the language the model must read.
    public var content: String

    public init(
        instructions: String, prompt: String, content: String, policy: SenseRoute.Policy,
        priority: SensePriority = .interactive, useCase: UseCase = .general, guardrails: Guardrails = .standard,
        timeout: Duration = .seconds(15)
    ) {
        self.instructions = instructions
        self.prompt = prompt
        self.content = content
        self.policy = policy
        self.priority = priority
        self.useCase = useCase
        self.guardrails = guardrails
        self.timeout = timeout
    }
}
