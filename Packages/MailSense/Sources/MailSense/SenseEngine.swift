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

        /// The person's choices, with Private Cloud Compute only in a build that has the entitlement.
        public static let chosen = Permissions(
            isOn: { SenseChoices.isOn },
            allowsPrivateCloud: { SenseChoices.isPrivateCloudEntitled && SenseChoices.allowsPrivateCloud })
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
        try await answer(request) { session, options in
            try await session.respond(to: request.prompt, generating: Output.self, options: options).content
        }
    }

    /// Answers `request` with text, the one kind of answer the permissive guardrails apply to.
    public func respondText(_ request: SenseRequest<String>) async throws(SenseFailure) -> SenseAnswer<String> {
        try await answer(request) { session, options in
            try await session.respond(to: request.prompt, options: options).content
        }
    }

    /// What the models can do here now.
    public var status: SenseStatus { SenseStatus.current(permissions) }

    // MARK: - Running

    private func answer<Output: Sendable>(
        _ request: SenseRequest<some Generable & Sendable>,
        _ ask: @escaping @Sendable (LanguageModelSession, GenerationOptions) async throws -> Output
    ) async throws(SenseFailure) -> SenseAnswer<Output> {
        guard permissions.isOn() else { throw .off }
        let result = await lanes.run(request.priority) { () async -> Result<SenseAnswer<Output>, SenseFailure> in
            switch await route(request) {
            case .success(let model): await run(request, on: model, ask)
            case .failure(let failure): .failure(failure)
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
            permissions.allowsPrivateCloud()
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
        do {
            let value = try await Self.within(request.timeout) { try await ask(session, options) }
            return .success(SenseAnswer(value: value, model: model))
        } catch {
            let failure = SenseFailure(error)
            if failure == .failed { log.error("A request to Apple's model failed", error) }
            return .failure(failure)
        }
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

    private func route(_ request: SenseRequest<some Generable & Sendable>) async -> Result<SenseModel, SenseFailure> {
        let language = Self.language(of: request.content)
        let onDevice = await Self.onDevice(request, language: language)
        let cloud: SenseRoute.Model =
            request.policy == .cloudAllowed && permissions.allowsPrivateCloud()
            ? await Self.privateCloud(request, language: language) : .notAllowed
        switch SenseRoute.choose(policy: request.policy, onDevice: onDevice, privateCloud: cloud) {
        case .use(let model): return .success(model)
        case .none(let failure): return .failure(failure)
        }
    }

    private static func onDevice(_ request: SenseRequest<some Generable & Sendable>, language: Locale.Language?)
        async -> SenseRoute.Model
    {
        let model = systemModel(for: request)
        switch model.availability {
        case .available: break
        case .unavailable(let reason): return .unavailable(SenseUnavailable(reason))
        }
        let speaks = language.map { model.supportsLocale(Locale(identifier: $0.maximalIdentifier)) } ?? true
        let fits = await fits(request, in: model)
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
        let size = (try? await model.contextSize) ?? 0
        let estimate = (request.instructions.count + request.prompt.count) / 3 + answerRoom
        return .ready(speaks: speaks, fits: estimate <= size)
    }

    /// Whether the instructions, prompt and answer fit the on-device model's context, which differs by device.
    private static func fits(_ request: SenseRequest<some Generable & Sendable>, in model: SystemLanguageModel) async
        -> Bool
    {
        do {
            let used =
                try await model.tokenCount(for: Instructions(request.instructions))
                + model.tokenCount(for: Prompt(request.prompt))
            return used + answerRoom <= model.contextSize
        } catch {
            return false
        }
    }

    /// The language the email is written in, which the model must read: Apple's framework detects it from the
    /// prompt and refuses one it doesn't support.
    static func language(of text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    /// Runs `work`, stopping it with `.timedOut` after `limit`.
    private static func within<Output: Sendable>(
        _ limit: Duration, _ work: @escaping @Sendable () async throws -> Output
    ) async throws -> Output {
        try await withThrowingTaskGroup(of: Output.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw SenseFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw SenseFailure.failed }
            return first
        }
    }
}
