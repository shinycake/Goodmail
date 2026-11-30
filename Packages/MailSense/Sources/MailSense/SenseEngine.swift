import Foundation
public import FoundationModels
public import MailCore
import NaturalLanguage

/// An answer, and which model gave it, which a feature may say.
public struct SenseAnswer<Value: Sendable>: Sendable {
    public var value: Value
    public var model: SenseModel
}

/// The one way Goodmail asks Apple's models anything. For each request it chooses Apple's on-device model, or Private
/// Cloud Compute when the request may leave the device and the device can't take it (`SenseRoute`), runs it in a
/// fresh session off the main actor, and stops it when its time is up. Every way a request can go wrong comes back as
/// a `SenseFailure`, which features treat as "no suggestion".
///
/// Requests run concurrently, each in its own session, since a session answers one request at a time;
/// `SenseLanes` puts background work behind anything someone is waiting for.
public final class SenseEngine: Sendable {
    /// Whether this build may use Private Cloud Compute and the person allows it, read for each request.
    public struct Permissions: Sendable {
        public var isOn: @Sendable () -> Bool
        public var allowsPrivateCloud: @Sendable () -> Bool

        public init(isOn: @escaping @Sendable () -> Bool, allowsPrivateCloud: @escaping @Sendable () -> Bool) {
            self.isOn = isOn
            self.allowsPrivateCloud = allowsPrivateCloud
        }

        /// The person's choices. Private Cloud Compute is used only in a build that has the entitlement, whatever
        /// these say.
        public static let chosen = Permissions(
            isOn: { SenseChoices.isOn }, allowsPrivateCloud: { SenseChoices.allowsPrivateCloud })
    }

    /// Tokens kept free in the context for the answer.
    static let answerRoom = 512

    private let permissions: Permissions
    private let lanes = SenseLanes()
    private let log = MailLog(category: "AppleIntelligence")

    public init(permissions: Permissions = .chosen) {
        self.permissions = permissions
    }

    /// Answers `request` with a value of its output type.
    public func respond<Output>(_ request: SenseRequest<Output>) async throws(SenseFailure) -> SenseAnswer<Output> {
        try await answer(request, schema: Output.generationSchema) { session, options in
            try await session.respond(to: request.prompt, generating: Output.self, options: options).content
        }
    }

    /// Answers `request` with text, the one kind of answer the permissive guardrails apply to.
    public func respondText(_ request: SenseRequest<String>) async throws(SenseFailure) -> SenseAnswer<String> {
        try await answer(request, schema: nil) { session, options in
            try await session.respond(to: request.prompt, options: options).content
        }
    }

    /// What the models can do here now.
    public var status: SenseStatus { SenseStatus.current(permissions) }

    /// Whether a request that allows it may go to Private Cloud Compute now: only in a build with the entitlement,
    /// checked here whatever the permissions say, since calling the model without it ends the app.
    public var mayUsePrivateCloud: Bool { SenseChoices.isPrivateCloudEntitled && permissions.allowsPrivateCloud() }

    // MARK: - Running

    private func answer<Output: Sendable>(
        _ request: SenseRequest<some Generable & Sendable>, schema: GenerationSchema?,
        _ ask: @escaping @Sendable (LanguageModelSession, GenerationOptions) async throws -> Output
    ) async throws(SenseFailure) -> SenseAnswer<Output> {
        guard permissions.isOn() else { throw .off }
        let result = await lanes.run(request.priority) { () async -> Result<SenseAnswer<Output>, SenseFailure> in
            let route = await Self.bounded(request.timeout) { await self.route(request, schema: schema) }
            switch route {
            case .success(let model): return await self.run(request, on: model, ask)
            case .failure(let failure): return .failure(failure)
            }
        }
        guard let result else { throw .cancelled }
        return try result.get()
    }

    /// Runs `request` on `model`; a request too long for the device goes once to Private Cloud Compute when allowed.
    private func run<Output: Sendable>(
        _ request: SenseRequest<some Generable & Sendable>, on model: SenseModel,
        _ ask: @escaping @Sendable (LanguageModelSession, GenerationOptions) async throws -> Output
    ) async -> Result<SenseAnswer<Output>, SenseFailure> {
        let result = await attempt(request, on: model, ask)
        guard case .failure(.tooLong) = result, model == .onDevice, request.policy == .cloudAllowed,
            mayUsePrivateCloud
        else { return result }
        return await attempt(request, on: .privateCloud, ask)
    }

    private func attempt<Output: Sendable>(
        _ request: SenseRequest<some Generable & Sendable>, on model: SenseModel,
        _ ask: @escaping @Sendable (LanguageModelSession, GenerationOptions) async throws -> Output
    ) async -> Result<SenseAnswer<Output>, SenseFailure> {
        let session = session(for: request, on: model)
        // Greedy sampling gives the same answer to the same email, so a reading is repeatable and testable.
        let options = GenerationOptions(samplingMode: .greedy)
        let outcome = await Self.bounded(request.timeout) { () async -> Result<Output, SenseFailure> in
            do {
                return .success(try await ask(session, options))
            } catch {
                let failure = SenseFailure(error)
                if failure == .failed { self.log.error("A request to Apple's model failed", error) }
                return .failure(failure)
            }
        }
        return outcome.map { SenseAnswer(value: $0, model: model) }
    }

    private func session(for request: SenseRequest<some Generable & Sendable>, on model: SenseModel)
        -> LanguageModelSession
    {
        switch model {
        case .onDevice:
            LanguageModelSession(model: Self.systemModel(for: request), instructions: request.instructions)
        case .privateCloud:
            LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: request.instructions)
        }
    }

    private static func systemModel(for request: SenseRequest<some Generable & Sendable>) -> SystemLanguageModel {
        let useCase: SystemLanguageModel.UseCase =
            switch request.useCase {
            case .general: .general
            case .contentTagging: .contentTagging
            }
        let guardrails: SystemLanguageModel.Guardrails =
            switch request.guardrails {
            case .standard: .default
            case .permissiveTransformations: .permissiveContentTransformations
            }
        return SystemLanguageModel(useCase: useCase, guardrails: guardrails)
    }

    // MARK: - Choosing a model

    private func route(_ request: SenseRequest<some Generable & Sendable>, schema: GenerationSchema?) async
        -> Result<SenseModel, SenseFailure>
    {
        let language = Self.language(of: request.content)
        let onDevice = await Self.onDevice(request, schema: schema, language: language)
        let cloud: SenseRoute.Model =
            request.policy == .cloudAllowed && mayUsePrivateCloud
            ? await Self.privateCloud(request, language: language) : .notAllowed
        switch SenseRoute.choose(policy: request.policy, onDevice: onDevice, privateCloud: cloud) {
        case .use(let model): return .success(model)
        case .none(let failure): return .failure(failure)
        }
    }

    private static func onDevice(
        _ request: SenseRequest<some Generable & Sendable>, schema: GenerationSchema?, language: Locale.Language?
    ) async -> SenseRoute.Model {
        let model = systemModel(for: request)
        switch model.availability {
        case .available: break
        case .unavailable(let reason): return .unavailable(SenseUnavailable(reason))
        }
        let speaks = language.map { model.supportsLocale(Locale(identifier: $0.maximalIdentifier)) } ?? true
        // A count that fails says the model can't answer now, not that the email is too long for it.
        guard let fits = await fits(request, schema: schema, in: model) else { return .unavailable(.notReady) }
        return .ready(speaks: speaks, fits: fits)
    }

    private static func privateCloud(_ request: SenseRequest<some Generable & Sendable>, language: Locale.Language?)
        async -> SenseRoute.Model
    {
        let model = PrivateCloudComputeLanguageModel()
        switch model.availability {
        case .available: break
        case .unavailable(let reason): return .unavailable(SenseUnavailable(reason))
        }
        if case .limitReached = model.quotaUsage.status { return .quotaReached(resetsAt: model.quotaUsage.resetDate) }
        let speaks: Bool
        do {
            if let language {
                speaks = try await model.supportsLocale(Locale(identifier: language.maximalIdentifier))
            } else {
                speaks = true
            }
        } catch {
            return .unavailable(.notReady)
        }
        // Private Cloud Compute counts no tokens ahead, so the prompt is reckoned at three characters a token.
        guard let size = try? await model.contextSize else { return .unavailable(.notReady) }
        let estimate = (request.instructions.count + request.prompt.count) / 3 + answerRoom
        return .ready(speaks: speaks, fits: estimate <= size)
    }

    /// Whether the instructions, prompt, the schema guided generation adds to them, and the answer fit the on-device
    /// model's context, which differs by device. `nil` when the model couldn't count.
    private static func fits(
        _ request: SenseRequest<some Generable & Sendable>, schema: GenerationSchema?, in model: SystemLanguageModel
    ) async -> Bool? {
        do {
            var used =
                try await model.tokenCount(for: Instructions(request.instructions))
                + model.tokenCount(for: Prompt(request.prompt))
            if let schema { used += try await model.tokenCount(for: schema) }
            return used + answerRoom <= model.contextSize
        } catch {
            return nil
        }
    }

    /// The language the email is written in, when it is clear, which the model must read: Apple's framework detects
    /// it from the prompt and refuses one it doesn't support. Short or code-like text ("LY315 TLV–FCO 14:30") reads
    /// as no language, so a guess never turns away a model that would have read it.
    static func language(of text: String) -> Locale.Language? {
        guard text.count(where: \.isLetter) >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }),
            best.value >= 0.8
        else { return nil }
        return Locale.Language(identifier: best.key.rawValue)
    }

    /// `work`'s result, or `.timedOut` once `limit` passes even if the work ignores cancellation, as a reported
    /// Foundation Models hang does (`Deadline`).
    private static func bounded<Value: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async -> Result<Value, SenseFailure>
    ) async -> Result<Value, SenseFailure> {
        guard let result = await Deadline.run(within: limit, work) else {
            return .failure(Task.isCancelled ? .cancelled : .timedOut)
        }
        return result
    }
}
