import Foundation
import FoundationModels

struct AIVerdict: Codable, Equatable {
    var distracting: Bool
    var category: String      // page kind, e.g. "work tool", "feed or homepage"
    var reason: String = ""   // the model's one-line explanation
    var date: Date
}

/// A correction the user made ("this was wrong"). Fed back to the model as an example.
struct Correction: Codable, Equatable, Identifiable {
    var id = UUID()
    var url: String
    var title: String
    var distracting: Bool
    var date = Date()
}

struct PageInput {
    var host: String
    var url: String
    var title: String

    /// URL without scheme / query noise, short enough for the prompt.
    var shortURL: String {
        guard let c = URLComponents(string: url) else { return host }
        var s = host + c.path
        if let q = c.queryItems?.first(where: { ["v", "id", "q"].contains($0.name) }), let v = q.value {
            s += "?\(q.name)=\(v)"
        }
        return String(s.prefix(160))
    }
}

/// Wraps Apple's on-device foundation model (macOS 26+/27, Apple Intelligence).
/// Nothing leaves the Mac; no download needed.
@MainActor
final class AIClassifier {
    struct Config {
        var useCase: SystemLanguageModel.UseCase = .general
        var reasoning = true       // generate a reason before the verdict
        var fullContext = true     // URL path + work context + rules (vs. domain + title only)
        var decomposed = true      // model describes the page; code makes the call
    }

    var config: Config
    private let model: SystemLanguageModel
    private let schema: GenerationSchema?

    init(config: Config = Config()) {
        self.config = config
        model = SystemLanguageModel(useCase: config.useCase)
        var props: [DynamicGenerationSchema.Property] = []
        if config.reasoning {
            props.append(.init(name: "reason",
                               description: "One short sentence: what this page is and whether it helps the user's work right now",
                               schema: .init(type: String.self)))
        }
        props.append(.init(name: "kind", description: "What kind of page this is",
                           schema: .init(name: "Kind", anyOf: [
                               "work tool or document", "reference or docs", "search",
                               "specific article, thread or video", "feed or homepage",
                               "entertainment", "shopping", "other"])))
        if config.decomposed {
            props.append(.init(name: "relevance",
                               description: "Is the page's subject related to what the user is working on, or technical/educational?",
                               schema: .init(name: "Relevance", anyOf: [
                                   "related to the user's work", "technical or educational", "neither"])))
        } else {
            props.append(.init(name: "verdict", description: "focus or distracting",
                               schema: .init(name: "VerdictValue", anyOf: ["focus", "distracting"])))
        }
        schema = try? GenerationSchema(root: DynamicGenerationSchema(name: "Verdict", properties: props),
                                       dependencies: [])
    }

    var isAvailable: Bool {
        if case .available = model.availability { return true }
        return false
    }

    var statusText: String {
        switch model.availability {
        case .available:
            return "Apple on-device model · ready"
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings"
            case .deviceNotEligible: return "This Mac can't run the on-device model"
            case .modelNotReady: return "Model is downloading — try again soon"
            @unknown default: return "On-device model unavailable"
            }
        }
    }

    func prewarm() {
        guard isAvailable else { return }
        LanguageModelSession(model: model).prewarm()
    }

    private func instructions(goal: String, work: String, examples: [Correction]) -> String {
        guard config.fullContext else {
            return """
            You are the judge inside a focus app that blocks distracting websites.
            The user describes what distracts them as: "\(goal)"
            Decide if the web page below is distracting for this user, or fine to use while focusing.
            When unsure, answer focus.
            """
        }
        var s = """
        You are the judge inside a focus app. For ONE web page, decide if the user should see it right now.

        What the user is working on: \(work.isEmpty ? "not specified (knowledge work on a computer)" : work)
        What distracts the user: \(goal)

        Rules, in order:
        1. Tools for doing work are ALWAYS focus: documents, spreadsheets, slides, drives, email, calendars, team chat, code hosting, issue trackers, cloud consoles, design tools, AI assistants. The topic or title of a document never makes it distracting (a Google Doc titled "Social media plan" is work).
        2. Search engines, documentation, encyclopedias, Q&A sites and research papers are focus.
        3. Home pages and endless feeds of social, video, news, forum and entertainment sites are distracting (e.g. reddit.com/, youtube.com/, a news front page, a LinkedIn feed).
        4. A single article, thread or video is focus only if it is technical, educational, or related to what the user is working on. Otherwise it is distracting.
        5. If still unsure, treat it as related to the user's work.
        """
        let recent = examples.suffix(12)
        if !recent.isEmpty {
            s += "\n\nThe user corrected you before. Follow these decisions for similar pages:"
            for e in recent {
                s += "\n- \(PageInput(host: URL(string: e.url)?.host() ?? "", url: e.url, title: e.title).shortURL) \"\(e.title.prefix(80))\" → \(e.distracting ? "distracting" : "focus")"
            }
        }
        return s
    }

    /// The decision table. Small models describe pages well but are inconsistent at the
    /// final yes/no, so the yes/no is made here from what they described.
    static func decide(kind: String, relevant: Bool) -> Bool {
        switch kind {
        case "work tool or document", "reference or docs", "search": return false
        case "feed or homepage", "shopping": return true
        case "entertainment": return !relevant
        default: return !relevant          // specific article/thread/video, other
        }
    }

    /// Returns nil when the model can't decide (unavailable / error). Callers should then allow.
    func classify(_ page: PageInput, goal: String, work: String = "", examples: [Correction] = []) async -> AIVerdict? {
        guard isAvailable, let schema else { return nil }
        let session = LanguageModelSession(model: model,
                                           instructions: instructions(goal: goal, work: work, examples: examples))
        let title = page.title.isEmpty ? "(none)" : String(page.title.prefix(200))
        let prompt = config.fullContext
            ? "URL: \(page.shortURL)\nPage title: \(title)"
            : "Domain: \(page.host)\nPage title: \(title)"
        do {
            let r = try await session.respond(to: prompt, schema: schema,
                                              options: GenerationOptions(temperature: 0))
            let kind = (try? r.content.value(String.self, forProperty: "kind")) ?? ""
            let reason = (try? r.content.value(String.self, forProperty: "reason")) ?? ""
            let distracting: Bool
            if config.decomposed {
                let rel = (try? r.content.value(String.self, forProperty: "relevance")) ?? "neither"
                distracting = Self.decide(kind: kind, relevant: rel != "neither")
            } else {
                distracting = try r.content.value(String.self, forProperty: "verdict") == "distracting"
            }
            return AIVerdict(distracting: distracting, category: kind, reason: reason, date: .now)
        } catch let e as LanguageModelSession.GenerationError {
            if case .guardrailViolation = e {
                // The model refused to look at it — almost always adult/unsafe content.
                return AIVerdict(distracting: true, category: "sensitive",
                                 reason: "The on-device model flagged this page as sensitive.", date: .now)
            }
            return nil
        } catch {
            return nil
        }
    }
}
