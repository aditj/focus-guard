import Accelerate
import Foundation
import NaturalLanguage

/// A small model of *your* judgement that sits in front of Apple's model and is retrained from scratch
/// (weights and all) every time you correct a decision.
///
/// Input for each page:
///   • an on-device sentence embedding of the title + host + path words (what the page is about)
///   • the embedding of what you're working on today, and its interaction with the page
///     (so "LinkedIn profile" can be fine while hiring and distracting while coding)
///   • hashed site and site-section features (so corrections generalise across a site's pages)
///   • whether it was opened from another app, and the time of day
/// Labels: your corrections (weight 5) plus the rules' and Apple model's verdicts (weak labels).
/// It's a weighted logistic regression: tiny, retrains in well under a second, and only takes over
/// when it is confident; otherwise Apple's model decides as before.
@MainActor
final class PersonalModel {
    struct Example: Codable {
        var key: String          // PageInput.shortURL
        var url: String
        var title: String
        var work: String
        var fromApp: Bool
        var hour: Int
        var distracting: Bool
        var weight: Float
        var source: String       // "correction", "ai", "rule"
        var date: Date
        var e: [Float]           // cached page embedding
    }

    struct Prediction {
        var pDistracting: Float
        var confident: Bool
        var nearest: Example?    // closest correction, for the explanation
        var nearestSim: Float
    }

    struct Status: Equatable {
        var corrections = 0
        var weak = 0
        var trained = false
        var cvCorrect = 0        // corrections predicted right when held out
        var cvTotal = 0
        var lastTrained: Date?
    }

    static let threshold: Float = 0.9          // decide only when ≥ 90% sure either way
    static let correctionWeight: Float = 5
    static let aiWeight: Float = 0.5
    static let ruleWeight: Float = 0.3
    static let maxWeak = 2000

    private(set) var examples: [Example] = []
    private(set) var status = Status()
    var onStatusChange: ((Status) -> Void)?

    private let file: URL?
    private let embedder = NLEmbedding.sentenceEmbedding(for: .english)
    private var weights: [Float]?
    private var workCache: [String: [Float]] = [:]
    private var predictionCache: [String: Prediction] = [:]
    private var weakSinceTrain = 0
    private var training = false
    private var retrainQueued = false

    static let embDim = 512
    static let buckets = 512
    static var dim: Int { embDim * 3 + buckets + 5 }   // page, work, page⊙work, hashed site, extras

    var isAvailable: Bool { embedder != nil }

    init(file: URL?) {
        self.file = file
        load()
    }

    // MARK: - Data

    private func load() {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        var byKey: [String: Example] = [:]
        for line in text.split(separator: "\n") {
            if let ex = try? d.decode(Example.self, from: Data(line.utf8)), ex.e.count == Self.embDim { byKey[ex.key + "|" + ex.work] = ex }
        }
        examples = byKey.values.sorted { $0.date < $1.date }
        updateCounts()
    }

    private func save() {
        guard let file else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let lines = examples.compactMap { try? enc.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    func reset() {
        examples = []; weights = nil; predictionCache = [:]
        if let file { try? FileManager.default.removeItem(at: file) }
        status = Status(); onStatusChange?(status)
    }

    /// Adds (or replaces) a labeled page. Corrections retrain immediately; weak labels in batches.
    func add(_ p: PageInput, work: String, fromApp: Bool, distracting: Bool, source: String, at date: Date = Date()) {
        guard let e = embed(p) else { return }
        let w: Float = source == "correction" ? Self.correctionWeight : source == "rule" ? Self.ruleWeight : Self.aiWeight
        let ex = Example(key: p.shortURL, url: p.url, title: p.title, work: work, fromApp: fromApp,
                         hour: Calendar.current.component(.hour, from: date), distracting: distracting,
                         weight: w, source: source, date: date, e: e)
        // A correction replaces anything we had for this page; a weak label never replaces a correction.
        if let i = examples.firstIndex(where: { $0.key == ex.key && $0.work == ex.work }) {
            if examples[i].source == "correction" && source != "correction" { return }
            examples.remove(at: i)
        }
        examples.append(ex)
        let weak = examples.filter { $0.source != "correction" }
        if weak.count > Self.maxWeak, let oldest = weak.first, let i = examples.firstIndex(where: { $0.key == oldest.key && $0.date == oldest.date }) {
            examples.remove(at: i)
        }
        save()
        updateCounts()
        if source == "correction" { retrain(crossValidate: true) } else {
            weakSinceTrain += 1
            if weakSinceTrain >= 25 || weights == nil { retrain(crossValidate: false) }
        }
    }

    private func updateCounts() {
        status.corrections = examples.filter { $0.source == "correction" }.count
        status.weak = examples.count - status.corrections
        onStatusChange?(status)
    }

    /// Enough signal to trust it? Needs both kinds of page, and at least a few of your own corrections.
    var isReady: Bool {
        guard weights != nil, status.corrections >= 3 else { return false }
        let d = examples.filter(\.distracting).count
        return d >= 5 && examples.count - d >= 5
    }

    // MARK: - Features

    private func pageText(_ p: PageInput) -> String {
        let path = URLComponents(string: p.url)?.path ?? ""
        let words = path.split(whereSeparator: { "/-_.+".contains($0) })
            .filter { $0.count <= 20 && $0.filter(\.isNumber).count * 2 < $0.count }
            .prefix(6).joined(separator: " ")
        let host = p.host.replacingOccurrences(of: ".", with: " ")
        return [p.title, host, words].filter { !$0.isEmpty }.joined(separator: ". ")
    }

    private func vector(_ text: String) -> [Float]? {
        guard let embedder, !text.isEmpty, let v = embedder.vector(for: text) else { return nil }
        var f = v.map(Float.init)
        var n: Float = 0; vDSP_svesq(f, 1, &n, vDSP_Length(f.count)); n = sqrt(max(n, 1e-9))
        vDSP_vsdiv(f, 1, &n, &f, 1, vDSP_Length(f.count))
        return f
    }

    private func embed(_ p: PageInput) -> [Float]? { vector(pageText(p)) }

    private func workVector(_ work: String) -> [Float] {
        let w = work.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty { return [Float](repeating: 0, count: Self.embDim) }
        if let v = workCache[w] { return v }
        let v = vector(w) ?? [Float](repeating: 0, count: Self.embDim)
        workCache[w] = v
        return v
    }

    private static func bucket(_ s: String) -> Int {
        var h: UInt64 = 1469598103934665603            // FNV-1a: stable across launches
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Int(h % UInt64(buckets))
    }

    private func features(e: [Float], url: String, work: String, fromApp: Bool, hour: Int) -> [Float] {
        let d = Self.embDim
        var x = [Float](repeating: 0, count: Self.dim)
        let w = workVector(work)
        let inter = sqrt(Float(d))
        for i in 0..<d {
            x[i] = e[i]
            x[d + i] = w[i]
            x[2 * d + i] = e[i] * w[i] * inter
        }
        // Site and site-section, hashed. (Domain.normalize drops www.)
        let host = Domain.normalize(url) ?? ""
        let seg = (URLComponents(string: url)?.path ?? "").split(separator: "/").first.map(String.init) ?? ""
        x[3 * d + Self.bucket(host)] += 1
        x[3 * d + Self.bucket(host + "/" + seg)] += 1
        let o = 3 * d + Self.buckets
        var sim: Float = 0; vDSP_dotpr(e, 1, w, 1, &sim, vDSP_Length(d))
        x[o] = sim * 3
        x[o + 1] = fromApp ? 1 : 0
        x[o + 2] = sin(Float(hour) / 24 * 2 * .pi) * 0.5
        x[o + 3] = cos(Float(hour) / 24 * 2 * .pi) * 0.5
        x[o + 4] = 1   // bias
        return x
    }

    private func features(_ ex: Example) -> [Float] {
        features(e: ex.e, url: ex.url, work: ex.work, fromApp: ex.fromApp, hour: ex.hour)
    }

    // MARK: - Predict

    func predict(_ p: PageInput, work: String, fromApp: Bool) -> Prediction? {
        guard let weights, isReady else { return nil }
        let cacheKey = p.shortURL + "|" + work + "|" + (fromApp ? "1" : "0")
        if let c = predictionCache[cacheKey] { return c }
        guard let e = embed(p) else { return nil }
        let x = features(e: e, url: p.url, work: work, fromApp: fromApp, hour: Calendar.current.component(.hour, from: Date()))
        var z: Float = 0; vDSP_dotpr(x, 1, weights, 1, &z, vDSP_Length(x.count))
        let prob = 1 / (1 + exp(-z))
        // Closest correction, for "why".
        var best: Example?; var bestSim: Float = -1
        for ex in examples where ex.source == "correction" {
            var s: Float = 0; vDSP_dotpr(e, 1, ex.e, 1, &s, vDSP_Length(Self.embDim))
            if s > bestSim { bestSim = s; best = ex }
        }
        let pred = Prediction(pDistracting: prob, confident: prob >= Self.threshold || prob <= 1 - Self.threshold,
                              nearest: best, nearestSim: bestSim)
        predictionCache[cacheKey] = pred
        return pred
    }

    // MARK: - Train

    func retrain(crossValidate: Bool) {
        if training { retrainQueued = true; return }
        guard examples.count >= 2 else { return }
        training = true
        weakSinceTrain = 0
        let X = examples.map(features)
        let y = examples.map { $0.distracting ? Float(1) : 0 }
        let sw = examples.map(\.weight)
        let strongIdx = examples.indices.filter { examples[$0].source == "correction" }
        Task.detached(priority: .utility) {
            let w = Self.fit(X: X, y: y, sw: sw)
            let cv = crossValidate && strongIdx.count >= 3
                ? Self.crossValidate(X: X, y: y, sw: sw, strong: strongIdx) : (0, 0)
            await MainActor.run {
                self.weights = w
                self.predictionCache = [:]
                self.status.trained = true
                self.status.lastTrained = Date()
                if crossValidate && strongIdx.count >= 3 { self.status.cvCorrect = cv.0; self.status.cvTotal = cv.1 }
                self.training = false
                self.onStatusChange?(self.status)
                if self.retrainQueued { self.retrainQueued = false; self.retrain(crossValidate: false) }
            }
        }
    }

    /// Weighted, L2-regularised logistic regression by full-batch gradient descent (Adam).
    nonisolated static func fit(X: [[Float]], y: [Float], sw: [Float], epochs: Int = 300, l2: Float = 1e-3) -> [Float] {
        let n = X.count, d = X.first?.count ?? 0
        guard n > 0, d > 0 else { return [] }
        let flat = X.flatMap { $0 }
        let total = sw.reduce(0, +)
        var w = [Float](repeating: 0, count: d)
        var m = [Float](repeating: 0, count: d), v = [Float](repeating: 0, count: d)
        var z = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n), g = [Float](repeating: 0, count: d)
        let lr: Float = 0.05, b1: Float = 0.9, b2: Float = 0.999
        for t in 1...epochs {
            // z = X·w
            cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(n), Int32(d), 1, flat, Int32(d), w, 1, 0, &z, 1)
            for i in 0..<n { r[i] = (1 / (1 + exp(-z[i])) - y[i]) * sw[i] / total }
            // g = Xᵀ·r + l2·w
            cblas_sgemv(CblasRowMajor, CblasTrans, Int32(n), Int32(d), 1, flat, Int32(d), r, 1, 0, &g, 1)
            for j in 0..<(d - 1) { g[j] += l2 * w[j] }          // don't regularise the bias
            let c1 = 1 - pow(b1, Float(t)), c2 = 1 - pow(b2, Float(t))
            for j in 0..<d {
                m[j] = b1 * m[j] + (1 - b1) * g[j]
                v[j] = b2 * v[j] + (1 - b2) * g[j] * g[j]
                w[j] -= lr * (m[j] / c1) / (sqrt(v[j] / c2) + 1e-7)
            }
        }
        return w
    }

    /// Held-out check: each correction is predicted by a model trained without it (up to 5 folds).
    nonisolated static func crossValidate(X: [[Float]], y: [Float], sw: [Float], strong: [Int]) -> (Int, Int) {
        let folds = min(5, strong.count)
        var correct = 0
        for f in 0..<folds {
            let test = Set(strong.enumerated().filter { $0.offset % folds == f }.map(\.element))
            let train = X.indices.filter { !test.contains($0) }
            let w = fit(X: train.map { X[$0] }, y: train.map { y[$0] }, sw: train.map { sw[$0] }, epochs: 200)
            for i in test {
                var z: Float = 0; vDSP_dotpr(X[i], 1, w, 1, &z, vDSP_Length(w.count))
                if (z > 0) == (y[i] > 0.5) { correct += 1 }
            }
        }
        return (correct, strong.count)
    }

    /// Synchronous train for tests and the eval CLI.
    func trainNow() {
        weights = Self.fit(X: examples.map(features), y: examples.map { $0.distracting ? 1 : 0 }, sw: examples.map(\.weight))
        predictionCache = [:]
        status.trained = true
    }
}
