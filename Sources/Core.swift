import Foundation
import Accelerate
import CoreLocation

struct Photo: Codable, Identifiable {
    var id: String
    var modified: Date?
    var date: Date?
    var burst: String?
    var latitude: Double?
    var longitude: Double?
    var favorite = false
    var edited = false
    var version = 1
    var vector = Data()
    var sharpness: Float?
    var exposure: Float?
    var aesthetic: Float?
    var face: Float?
    var horizon: Float?
    var eyes: Float?
    var mouth: Float?
    var pose: Float?
    var framing: Float?
    var aspect: Float = 1

    var protected: Bool { favorite || edited }
    var location: CLLocation? {
        guard let latitude, let longitude else { return nil }
        return CLLocation(latitude: latitude, longitude: longitude)
    }
    func distance(_ other: Photo) -> Float {
        guard !vector.isEmpty, vector.count == other.vector.count else { return 2 }
        return vector.withUnsafeBytes { a in
            other.vector.withUnsafeBytes { b in
                var d: Float = 0
                vDSP_distancesq(a.bindMemory(to: Float.self).baseAddress!, 1,
                                b.bindMemory(to: Float.self).baseAddress!, 1,
                                &d, vDSP_Length(vector.count / 4))
                return sqrt(d)
            }
        }
    }
}

typealias Series = [Photo]
extension Array where Element == Photo {
    var ids: [String] { map(\.id) }
    var key: String { ids.joined(separator: "\n") }
}

struct Action: Codable {
    enum Kind: String, Codable { case choice, accept, split, skip }
    var kind: Kind
    var ids: [String]
    var choices: [String: Bool] = [:]
    var before: Set<String> = []
    var baseline: Set<String> = []
    var details: [String:String]?
    var boundary: String?
    var key: String { ids.joined(separator: "\n") }
}

struct History {
    var choices = [String: Bool]()
    var accepted = Set<String>()
    var skipped = Set<String>()
    var splits = [Action]()
    var reviews = [Action]()
    var first = [String: Action]()
    var touched = [String: Int]()

    init(_ actions: [Action], positions: [String:Int]? = nil) {
        var confirmed = [String:Int]()
        for (index, action) in actions.enumerated() {
            let key = action.key
            switch action.kind {
            case .skip:
                skipped.insert(key)
            case .split:
                splits.append(action)
                confirmed[key] = nil
            case .choice, .accept:
                skipped.remove(key)
                if first[key] == nil { first[key] = action }
                choices.merge(action.choices) { _, new in new }
                touched[key] = index
                confirmed[key] = action.kind == .accept ? index : nil
            }
        }
        reviews = confirmed.values.sorted().map { actions[$0] }.filter {
            $0.ids.count > 1 && (positions == nil || positions?[$0.key] != nil)
        }
        accepted = Set(reviews.map(\.key))
    }
}

struct Grouping {
    var threshold: Float = 0.53

    // Expand changes across both the old and new time windows, including burst frames.
    func update(_ photos: [Photo], old: [Series], changed: Set<String>, splits: [Action]) -> [Series] {
        let sorted = photos.sorted {
            ($0.date ?? .distantPast, $0.id) < ($1.date ?? .distantPast, $1.id)
        }
        var dirty = changed
        for group in old where group.contains(where: { changed.contains($0.id) }) {
            dirty.formUnion(group.ids)
        }
        var components = [[Photo]]()
        var burstEnd = [String: Int]()
        for (i,p) in sorted.enumerated() {
            if let burst = p.burst { burstEnd[burst] = i }
        }
        var end = -1
        for (i,p) in sorted.enumerated() {
            if i > end && (i == 0 || !near(sorted[i-1], p)) { components.append([]) }
            end = max(end, p.burst.flatMap { burstEnd[$0] } ?? i)
            components[components.count-1].append(p)
        }
        var result = [Series]()
        for component in components where component.contains(where: { dirty.contains($0.id) }) {
            dirty.formUnion(component.ids)
            result += cluster(component, splits)
        }
        result += old.filter { !$0.contains(where: { dirty.contains($0.id) }) }
        return result.sorted { ($0[0].date ?? .distantPast, $0[0].id) < ($1[0].date ?? .distantPast, $1[0].id) }
    }

    private func near(_ a: Photo, _ b: Photo) -> Bool {
        guard let x = a.date, let y = b.date else { return false }
        return abs(x.timeIntervalSince(y)) <= 90
    }

    private func cluster(_ photos: Series, _ splits: [Action]) -> [Series] {
        var groups = [Series]()
        var active = [Int]()
        var bursts = [String: Set<Int>]()
        for p in photos {
            active.removeAll { !near(groups[$0].last!, p) }
            let candidates = Set(active).union(p.burst.flatMap { bursts[$0] } ?? [])
            var best: Int?
            var minimum = Float.infinity
            for i in candidates.sorted() {
                let g = groups[i], last = g.last!
                if let a = p.location, let b = last.location, a.distance(from: b) > 250 { continue }
                let d = p.distance(last)
                guard d <= threshold, d < minimum,
                      p.distance(g[0]) <= threshold * 1.15,
                      p.distance(g[g.count/2]) <= threshold * 1.1 else { continue }
                best = i
                minimum = d
            }
            let i = best ?? groups.count
            if best == nil { groups.append([]) }
            groups[i].append(p)
            if !active.contains(i) { active.append(i) }
            if let burst = p.burst { bursts[burst, default: []].insert(i) }
        }
        for split in splits {
            guard let boundary = split.boundary, let cut = split.ids.firstIndex(of:boundary) else { continue }
            let left = Set(split.ids[..<cut]), right = Set(split.ids[cut...])
            groups = groups.flatMap { group -> [Series] in
                guard group.contains(where:{ left.contains($0.id) }),
                      let index = group.firstIndex(where:{ right.contains($0.id) }), index > 0 else { return [group] }
                return [Array(group[..<index]),Array(group[index...])]
            }
        }
        return groups
    }
}

// Fixed centers and scales keep the same units across online updates and restarts.
func z(_ value: Float?, _ center: Float, _ scale: Float) -> Float {
    guard let value else { return 0 }
    return min(3, max(-3, (value-center)/scale))
}

struct Logistic: Codable {
    var prior: [Float]
    var weights: [Float]
    init(_ prior: [Float]) { self.prior = prior; weights = prior }
    func score(_ x: [Float]) -> Float { vDSP.dot(weights, x) }
    mutating func fit(_ x: [Float], _ yes: Bool, _ weight: Float) {
        let error = (yes ? Float(1) : 0) - 1/(1+exp(-score(x)))
        let gradient = vDSP.add(vDSP.multiply(error,x), vDSP.multiply(0.025,vDSP.subtract(prior,weights)))
        weights = vDSP.add(weights, vDSP.multiply(0.32*weight,gradient))
    }
}

extension Photo {
    var quality: [Float] {
        [z(sharpness,0.12,0.1), z(exposure,0.92,0.1), z(aesthetic,0,0.4),
         z(face,0.5,0.25), z(eyes,0.28,0.14), -abs(z(horizon,0,0.1)),
         z(mouth,0.2,0.16), z(framing,0.2,0.18), z(aspect,1,0.5)]
    }
    func extra(_ other: Photo, count: Int) -> [Float] {
        func difference(_ a: Float?, _ b: Float?, _ scale: Float) -> Float {
            guard let a, let b else { return 0 }
            return min(3,abs(a-b)/scale)
        }
        return [1, z(distance(other),0.18,0.15), difference(eyes,other.eyes,0.14),
                difference(mouth,other.mouth,0.18), difference(pose,other.pose,0.4),
                difference(framing,other.framing,0.14), difference(aspect,other.aspect,0.4),
                face == nil ? 0 : 1, z(log(Float(count)),1.5,1)] + quality
    }
}

enum Confidence: String, Codable {
    case low = "Low", medium = "Medium", high = "High"

    case protected = "Protected"

    var label: String { self == .protected ? rawValue : rawValue + " confidence" }

    // These are relative strengths of evidence, not calibrated probabilities.
    static func level(margin: Float, agrees: Bool, examples: Int) -> Confidence {
        if !agrees || margin < 0.35 { return .low }
        if margin >= 1 && examples >= 10 { return .high }
        return .medium
    }
}

struct Prediction {
    var confidence: [String:Confidence]
    var keep: Set<String>
    var uncertainty: Float
    var reasons = [String:String]()

    var details: [String:String] {
        var labels = [String:String]()
        for (id,level) in confidence {
            if let reason = reasons[id] { labels[id] = "\(level.label). \(reason)" }
        }
        return labels
    }
}

// Ranking distinguishes photos within a series. This decision needs absolute quality.
struct SeriesPreference: Codable {
    private var keepAny = Logistic([2,0.2,0.2,0.4,0.2,0.1])
    private(set) var rejections = 0

    private func features(_ group: Series) -> [Float] {
        let quality = group.map { $0.quality }
        return [1] + (0..<5).map { i in tanh(quality.map { $0[i] }.max() ?? 0) }
    }

    mutating func train(_ group: Series, kept: Bool, weight: Float) {
        if !kept { rejections += 1 }
        keepAny.fit(features(group),kept,weight)
    }

    func dropReason(_ group: Series) -> String {
        let impact = vDSP.multiply(keepAny.weights,features(group))
        let i = impact.indices.dropFirst().min { impact[$0] < impact[$1] }!
        let size = group.count > 5 ? "6 or more photos" : "2 to 5 photos"
        let faces = group.contains { $0.face != nil } ? "with face scores" : "without face scores"
        return "You dropped all photos in \(rejections) series of \(size) \(faces). The strongest reason to drop this series was its \(Model.qualityNames[i-1]) score."
    }

    func score(_ group: Series) -> Float? {
        guard rejections >= 3 else { return nil }
        let x = features(group)
        guard x.dropFirst().contains(where: { $0 != 0 }) else { return nil }
        let score = keepAny.score(x)
        // The rejection rate alone cannot justify dropping every photo.
        return max(score,score - keepAny.weights[0])
    }
}

struct Model: Codable {
    private var preferences: [Int:SeriesPreference]?
    var rank = Logistic([0.45,0.35,0.75,0.55,0.2,0.15,0,0,0])
    var extra = Logistic([-1.45,1.05,1,1.35,1,1,1.5,0,0,0.12,0.1,0.2,0.1,0.1,0.05,0,0,0])
    var examples = [Int: Int]()
    func scene(_ g: Series) -> Int {
        (g.contains { $0.face != nil } ? 2 : 0) + (g.count > 5 ? 1 : 0)
    }
    func ordered(_ g: Series) -> Series {
        let scored: [(photo:Photo, score:Float)] = g.map { ($0,rank.score($0.quality)) }
        return scored.sorted {
            $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1
        }.map { $0.0 }
    }
    func nearest(_ p: Photo, _ selected: Series) -> Photo {
        selected.min { p.distance($0) < p.distance($1) }!
    }

    mutating func train(_ g: Series, _ history: History) {
        let labeled = ordered(g.filter { history.choices[$0.id] != nil })
        guard !labeled.isEmpty else { return }
        examples[scene(g),default: 0] += 1
        let yes = labeled.filter { history.choices[$0.id] == true }
        let no = labeled.filter { history.choices[$0.id] == false }
        let unchanged = history.accepted.contains(g.key) && history.first[g.key]?.before == Set(yes.ids)
        let weight: Float = unchanged ? 0.2 : 1
        if history.accepted.contains(g.key), g.count > 1, labeled.count == g.count,
           !g.contains(where: { $0.protected }) {
            if preferences == nil { preferences = [:] }
            let bucket = scene(g)
            preferences?[bucket,default:SeriesPreference()].train(g,kept:!yes.isEmpty,weight:weight)
        }
        if yes.isEmpty || no.isEmpty {
            // Compare a lone label with a neutral reference, never with an unreviewed prediction.
            for p in labeled { rank.fit(p.quality,!yes.isEmpty,weight/Float(labeled.count)) }
        } else {
            let n = max(yes.count,no.count)
            for i in 0..<n {
                let diff = vDSP.subtract(yes[i % yes.count].quality,no[i % no.count].quality)
                rank.fit(diff,true,weight/Float(n))
            }
        }
        var selected = Series()
        for p in yes {
            if !selected.isEmpty {
                extra.fit(p.extra(nearest(p,selected), count:g.count),true,weight/Float(max(1,labeled.count-1)))
            }
            selected.append(p)
        }
        if !selected.isEmpty {
            for p in no {
                extra.fit(p.extra(nearest(p,selected), count:g.count),false,weight/Float(max(1,labeled.count-1)))
            }
        }
    }

    func predict(_ g: Series, choices: [String: Bool] = [:], explain: Bool = false) -> Prediction {
        var reasons = [String:String]()
        if explain {
            for p in g {
                if let choice = choices[p.id] {
                    reasons[p.id] = choice ? "You chose to keep this photo." : "You chose to drop this photo."
                } else if p.protected {
                    reasons[p.id] = p.favorite ? "You marked this photo as a favorite." : "This photo has edits in Photos."
                }
            }
        }
        let sorted = ordered(g)
        var selected = sorted.filter { choices[$0.id] ?? $0.protected }
        var pool = sorted.filter { choices[$0.id] == nil && !$0.protected }
        let feedback = examples[scene(g),default: 0]
        var confidence = [String:Confidence]()
        for p in selected where choices[p.id] == nil { confidence[p.id] = .protected }
        var winner: Photo?
        var margin: Float = 5
        var disagreement: Float = 0
        let sparse = 1/sqrt(1+Float(feedback))
        var seriesMargin = Float.infinity
        if selected.isEmpty, pool.count == g.count, g.count > 1,
           let preference = preferences?[scene(g)], let score = preference.score(g) {
            seriesMargin = abs(score)
            if score < 0 {
                let level = Confidence.level(margin:-score,agrees:true,examples:preference.rejections)
                let reason = explain ? preference.dropReason(g) : nil
                for p in pool {
                    confidence[p.id] = level
                    reasons[p.id] = reason
                }
                return Prediction(confidence:confidence,keep:[],
                                  uncertainty:1/(1-score)+0.35*sparse,reasons:reasons)
            }
        }
        if selected.isEmpty && !pool.isEmpty {
            let first = pool.removeFirst()
            selected.append(first)
            winner = first
            confidence[first.id] = .low
            margin = 0
            if explain { reasons[first.id] = "No other photo remains for comparison." }
            if let second = pool.first {
                let diff = vDSP.subtract(first.quality,second.quality)
                margin = rank.score(diff)
                if explain {
                    reasons[first.id] = rankReason(first,second,in:g,diff:diff)
                }
                let agrees = vDSP.dot(rank.prior,diff) >= 0
                confidence[first.id] = .level(margin:min(margin,seriesMargin),agrees:agrees,examples:feedback)
                if !agrees { disagreement = 1 }
            }
        }
        for p in pool {
            let reference = nearest(p,selected)
            let x = p.extra(reference,count:g.count)
            let score = extra.score(x)
            if explain {
                reasons[p.id] = extraReason(reference,in:g,features:x,keep:score > 0)
            }
            margin = min(margin,abs(score))
            var agrees = (score > 0) == (vDSP.dot(extra.prior,x) > 0)
            if !agrees { disagreement = 1 }
            var strength = score > 0 ? min(abs(score),seriesMargin) : abs(score)
            if score <= 0, let winner {
                // A near tie makes it uncertain which duplicate to drop.
                let diff = vDSP.subtract(winner.quality,p.quality)
                strength = min(strength,rank.score(diff))
                agrees = agrees && vDSP.dot(rank.prior,diff) >= 0
            }
            confidence[p.id] = .level(margin:strength,agrees:agrees,examples:feedback)
            if score > 0 { selected.append(p) }
        }
        margin = min(margin,seriesMargin)
        return Prediction(confidence:confidence,keep:Set(selected.ids), uncertainty:1/(1+margin)+0.25*disagreement+0.35*sparse, reasons:reasons)
    }
}

extension Model {
    // Match the order of Photo.quality. A missing measurement contributes the neutral value.
    fileprivate static let qualityNames = [
        "sharpness", "exposure", "aesthetic", "face quality", "eye openness",
        "horizon alignment", "mouth openness", "face size", "width-to-height ratio"
    ]

    private func rankReason(_ winner: Photo, _ runner: Photo, in group: Series, diff: [Float]) -> String {
        let number = group.firstIndex { $0.id == runner.id }! + 1
        guard rank.score(winner.quality) != rank.score(runner.quality) else {
            return "This photo tied with photo \(number). The photo ID broke the tie."
        }
        let impact = vDSP.multiply(rank.weights,diff)
        let i = impact.indices.max { impact[$0] < impact[$1] }!
        let name = Self.qualityNames[i]
        let direction = diff[i] > 0 ? "higher" : "lower"
        let available: (Photo) -> Bool = { p in
            [p.sharpness,p.exposure,p.aesthetic,p.face,p.eyes,p.horizon,p.mouth,p.framing,p.aspect][i] != nil
        }
        if !available(winner) || !available(runner) {
            return "The \(name) score tipped the choice over photo \(number). One photo lacks that measurement, so it received a neutral score."
        }
        return "The \(direction) \(name) score gave this photo its biggest advantage over photo \(number)."
    }

    private func extraReason(_ reference: Photo, in group: Series, features: [Float], keep: Bool) -> String {
        let number = group.firstIndex { $0.id == reference.id }! + 1
        let names = ["", "visual difference", "eye openness", "mouth openness", "head angle",
                     "face size", "framing", "face detection", "series size"] + Self.qualityNames
        let impact = vDSP.multiply(extra.weights,features)
        let sign: Float = keep ? 1 : -1
        let i = impact.indices.dropFirst().max { sign*impact[$0] < sign*impact[$1] }!
        if sign*impact[i] <= 0 {
            return keep ? "Your preference for additional keepers favored keeping both photos." :
                "Compared with photo \(number), the differences did not justify another keeper."
        }
        let factor: String
        switch i {
        case 1: factor = features[i] > 0 ? "the visual difference" : "the visual similarity"
        case 2...6: factor = "the difference in \(names[i])"
        case 7,8: factor = names[i]
        default: factor = "the \(names[i]) score"
        }
        let outcome = keep ? "keeping both" : "keeping only photo \(number) from this pair"
        return "Compared with photo \(number), \(factor) most strongly favored \(outcome)."
    }
}
