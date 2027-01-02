// Copyright 2026 The Hum Authors
// SPDX-License-Identifier: Apache-2.0

import Foundation
import HumConfig
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The AI helper in edit mode (off by default). It only ever makes a *proposal*:
/// model output → `ProposalChecker` (tidies the tiles) → a list to choose from → the user taps Add.
///
/// Only text is sent: the user's request plus the labels, phrases and function tags of the boards.
/// Photos and recordings are never sent. On-device mode keeps everything on the device; Private Cloud
/// Compute sends the text to Apple's PCC, which doesn't store it.
enum AIHelper {
    enum Mode: String, CaseIterable, Sendable { case onDevice, privateCloud }

    enum Availability: Equatable {
        case available
        /// Plain-language reason, shown to the user. The rest of Hum works normally.
        case unavailable(String)
    }

    enum Task: Sendable {
        /// "Tiles for a train trip, like 'all aboard!' and 'window seat'."
        case describe(String)
        /// Words or phrases to use exactly, plus where or when they are used.
        case capture(phrases: [String], context: String)
    }

    struct Proposal {
        var tiles: [ProposedTile]
        var notes: [String]
        var userPhrases: [String]
    }

    /// Private Cloud Compute daily allowance, for the status line.
    struct QuotaInfo: Equatable {
        enum Level: Equatable { case fine, approaching, reached }
        var level: Level
        var resetDate: Date?
        var canShowOptions: Bool
    }

    /// For any AAC user: every age, and words, phrases or sentences. What someone wants to say is theirs to
    /// choose, so there are no rules here about which words are allowed.
    static let instructions = """
        You help set up Hum, an AAC (augmentative and alternative communication) app. People of any age \
        tap tiles, and each tile speaks. A tile can say a single word, a phrase or a full sentence. \
        Rules you must follow:
        1. Match what the user asks for. If they want single words, suggest single words; if they want \
        phrases or sentences, suggest those. Don't assume the user's age or how they use language.
        2. Words the user puts in quotes or lists one per line are exact. Use each one as its own tile, \
        word for word. Never split, shorten or correct them.
        3. Write tiles as the person speaking would say them, for example "I need a break" or "more".
        4. spokenText is everything the tile says. label is 1 to 4 short words shown on the tile.
        5. function is one of: protest, request, connection, comment, regulation, other.
        6. Only suggest new tiles. Never suggest removing or moving tiles.
        7. Suggest at most 12 tiles. Use boardName only when a new sub-board clearly helps (e.g. "Trains").
        """

    static func availability(mode: Mode) -> Availability {
        #if canImport(FoundationModels)
        if mode == .privateCloud {
            #if compiler(>=6.4)
            if #available(iOS 27.0, macOS 27.0, *) {
                switch PrivateCloudComputeLanguageModel().availability {
                case .available: return .available
                case .unavailable(.deviceNotEligible): return .unavailable(String(localized: "This device can't use Private Cloud Compute."))
                case .unavailable: return .unavailable(String(localized: "Private Cloud Compute isn't ready yet. Check that Apple Intelligence is on and you're online."))
                }
            }
            #endif
            return .unavailable(String(localized: "Private Cloud Compute needs iOS, iPadOS or macOS 27 or later."))
        }
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible): return .unavailable(String(localized: "This device doesn't support Apple Intelligence."))
            case .unavailable(.appleIntelligenceNotEnabled): return .unavailable(String(localized: "Turn on Apple Intelligence in Settings to use the helper."))
            case .unavailable(.modelNotReady): return .unavailable(String(localized: "Apple Intelligence is still getting ready (it may still be downloading). Try again later."))
            case .unavailable: return .unavailable(String(localized: "Apple Intelligence isn't available right now."))
            }
        }
        #endif
        return .unavailable(String(localized: "The AI helper needs iOS, iPadOS or macOS 26 or later with Apple Intelligence."))
    }

    /// True when at least one mode can run on this device (the helper is hidden otherwise).
    static var isSupportedOnThisDevice: Bool {
        if case .available = availability(mode: .onDevice) { return true }
        if case .available = availability(mode: .privateCloud) { return true }
        return false
    }

    /// What the model returned, already mapped to `ProposedTile`.
    struct Generation: Sendable {
        var tiles: [ProposedTile]
        /// Private Cloud Compute couldn't be reached, so the on-device model answered.
        var usedOnDeviceFallback = false
    }

    /// Runs one prompt. Tests pass a fake; the app uses Foundation Models.
    typealias Generator = @MainActor (_ prompt: String, _ mode: Mode) async throws -> Generation

    /// The prompt for a task: the user's request plus the existing tiles (so the model doesn't repeat
    /// them). `short` lists fewer tiles, for when the full prompt is too long for the on-device model.
    static func prompts(for task: Task, existing: HumDocument) -> (userPhrases: [String], full: String, short: String) {
        let userPhrases: [String]
        let request: String
        switch task {
        case .describe(let text):
            userPhrases = quotedPhrases(in: text)
            request = "The user asks: \(text)\nSuggest tiles for this."
        case .capture(let phrases, let context):
            userPhrases = phrases
            request = """
                Make one tile for each of these, word for word:
                \(phrases.map { "- \($0)" }.joined(separator: "\n"))
                When they are used: \(context.isEmpty ? "not given" : context)
                Give each tile a short label and a function tag.
                """
        }
        return (userPhrases,
                request + "\n\nTiles already on the boards (don't repeat them):\n" + boardsSummary(existing),
                request + "\n\nSome tiles already on the boards (don't repeat them):\n" + boardsSummary(existing, limit: 30))
    }

    /// Asks the model, then tidies what it returned.
    @MainActor
    static func propose(_ task: Task, mode: Mode, existing: HumDocument, generator: Generator? = nil) async throws -> Proposal {
        let (userPhrases, prompt, shortPrompt) = prompts(for: task, existing: existing)
        let generate = generator ?? foundationModelsGenerator
        let result: Generation
        do {
            result = try await generate(prompt, mode)
        } catch AIError.contextTooLong {
            // Big setups can overflow the on-device model's context: retry with fewer existing tiles.
            result = try await generate(shortPrompt, mode)
        }
        let checked = ProposalChecker.check(result.tiles, userPhrases: userPhrases, existing: existing)
        var notes = checked.notes.map(\.localizedText)
        if result.usedOnDeviceFallback {
            notes.insert(String(localized: "Private Cloud Compute couldn't be reached. Hum made these suggestions on this device instead."), at: 0)
        }
        return Proposal(tiles: checked.tiles, notes: notes, userPhrases: userPhrases)
    }

    /// The real model (Foundation Models), or `unavailable` on systems without it.
    @MainActor
    static func foundationModelsGenerator(_ prompt: String, _ mode: Mode) async throws -> Generation {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let (raw, fallback) = try await generate(prompt: prompt, mode: mode)
            return Generation(tiles: raw.map(\.proposedTile), usedOnDeviceFallback: fallback)
        }
        #endif
        throw AIError.unavailable
    }

    /// Text-only summary of the boards for the prompt (no photos, no recordings).
    static func boardsSummary(_ doc: HumDocument, limit: Int = 150) -> String {
        var lines: [String] = []
        var count = 0
        for board in doc.boards {
            lines.append("Board \"\(board.name)\"\(board.isHome ? " (Home)" : ""):")
            for tile in board.tiles where count < limit {
                count += 1
                lines.append("- \(tile.label) = \"\(tile.spokenText)\"\(tile.function.map { " [\($0.rawValue)]" } ?? "")")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Words the user put in quotes ("all aboard!", 'go') are kept exactly. An apostrophe inside a word
    /// (let's, don't) is not a quote.
    static func quotedPhrases(in text: String) -> [String] {
        let double = #"["“”„«»]([^"“”„«»]{1,200})["“”«»]"#
        let single = #"(?<![\p{L}\p{N}])['‘]((?:[^'‘’"“”]|['’](?=\p{L})){1,200})['’](?![\p{L}\p{N}])"#
        guard let regex = try? NSRegularExpression(pattern: double + "|" + single) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            (Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text))
                .map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
        }.filter { !$0.isEmpty }
    }

    enum AIError: LocalizedError, Equatable {
        case unavailable
        case stillDownloading
        case contextTooLong
        case cantHelpWithThat
        case unsupportedLanguage
        case busy
        case quotaReached(resetDate: Date?)
        case cloudUnreachable
        case other

        var errorDescription: String? {
            switch self {
            case .unavailable: return String(localized: "The AI helper isn't available on this device right now.")
            case .stillDownloading: return String(localized: "Apple Intelligence is still downloading on this device. Try again a little later.")
            case .contextTooLong: return String(localized: "That's too much for the helper at once. Try a shorter description or fewer phrases.")
            case .cantHelpWithThat: return String(localized: "The helper couldn't make suggestions for that. Try describing what you need in a different way.")
            case .unsupportedLanguage: return String(localized: "The helper doesn't support this language yet.")
            case .busy: return String(localized: "The helper is busy. Try again in a moment.")
            case .quotaReached(let date):
                if let date {
                    return String(localized: "You've used today's Private Cloud Compute requests. They refresh \(date.formatted(.relative(presentation: .named))). You can switch to “On this device” now.")
                }
                return String(localized: "You've used today's Private Cloud Compute requests. You can switch to “On this device” now.")
            case .cloudUnreachable: return String(localized: "Private Cloud Compute couldn't be reached. The helper on this device isn't available either. Check your internet connection and try again.")
            case .other: return String(localized: "Something went wrong. Please try again, or ask for less at once.")
            }
        }
    }

    // MARK: Quota (Private Cloud Compute only)

    @MainActor
    static func quotaInfo() -> QuotaInfo? {
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, *) {
            let usage = PrivateCloudComputeLanguageModel().quotaUsage
            let level: QuotaInfo.Level
            switch usage.status {
            case .limitReached: level = .reached
            case .belowLimit(let info): level = info.isApproachingLimit ? .approaching : .fine
            @unknown default: level = .fine
            }
            return QuotaInfo(level: level, resetDate: usage.resetDate, canShowOptions: usage.limitIncreaseSuggestion != nil)
        }
        #endif
        return nil
    }

    /// Shows Apple's own options for more Private Cloud Compute requests (iCloud+). Hum sells nothing.
    @MainActor
    static func showQuotaOptions() {
        #if canImport(FoundationModels) && compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, *) {
            PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion?.show()
        }
        #endif
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable
struct AITileSuggestion {
    @Guide(description: "1 to 4 short words shown on the tile")
    var label: String
    @Guide(description: "Everything the tile says: a word, a phrase or a sentence. Exactly as written when the user gave the words.")
    var spokenText: String
    @Guide(description: "What the words are for", .anyOf(["protest", "request", "connection", "comment", "regulation", "other"]))
    var function: String
    @Guide(description: "Optional sub-board name like Trains or Food. Empty for the current board.")
    var boardName: String?
    @Guide(description: "One emoji that pictures the words, like 🚂 for a train")
    var emoji: String?

    var proposedTile: ProposedTile {
        ProposedTile(label: label, spokenText: spokenText,
                     function: TileFunction(rawValue: function.lowercased()),
                     boardName: boardName?.isEmpty == true ? nil : boardName,
                     symbol: emoji)
    }
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
struct AITileProposal {
    @Guide(description: "New tiles to suggest", .maximumCount(12))
    var tiles: [AITileSuggestion]
}

extension AIHelper {
    /// Runs the request. Private Cloud Compute falls back to the on-device model when the network or the
    /// service is unavailable; a used-up daily quota is reported to the user instead.
    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    static func generate(prompt: String, mode: Mode) async throws -> (tiles: [AITileSuggestion], usedOnDeviceFallback: Bool) {
        #if compiler(>=6.4)
        if mode == .privateCloud, #available(iOS 27.0, macOS 27.0, *) {
            do {
                let session = LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: instructions)
                let response = try await session.respond(to: prompt, generating: AITileProposal.self)
                return (response.content.tiles, false)
            } catch let error as PrivateCloudComputeLanguageModel.Error {
                switch error {
                case .quotaLimitReached(let info):
                    throw AIError.quotaReached(resetDate: info.resetDate)
                case .networkFailure, .serviceUnavailable:
                    guard case .available = availability(mode: .onDevice) else { throw AIError.cloudUnreachable }
                    return (try await onDevice(prompt), true)
                @unknown default:
                    // Any new cloud failure: still try on-device rather than leaving the user stuck.
                    guard case .available = availability(mode: .onDevice) else { throw AIError.other }
                    return (try await onDevice(prompt), true)
                }
            }
        }
        #endif
        return (try await onDevice(prompt), false)
    }

    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    private static func onDevice(_ prompt: String) async throws -> [AITileSuggestion] {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        do {
            return try await session.respond(to: prompt, generating: AITileProposal.self).content.tiles
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: throw AIError.contextTooLong
            case .assetsUnavailable: throw AIError.stillDownloading
            case .guardrailViolation, .refusal, .decodingFailure: throw AIError.cantHelpWithThat
            case .unsupportedLanguageOrLocale: throw AIError.unsupportedLanguage
            case .rateLimited, .concurrentRequests: throw AIError.busy
            default: throw AIError.other
            }
        }
    }
}
#endif
