import SwiftUI
import Photos

@MainActor
final class Library: ObservableObject {
    @Published var page = "Review"
    @Published var groups = [Series]()
    @Published var history = History([])
    @Published var results = Results()
    @Published var current: String?
    @Published var index = 0
    @Published var status = ""
    @Published var error: String?
    @Published var scanning = false
    @Published var updating = false
    private var db: Store?
    private var actions = [Action]()
    private var calculation: Task<Void,Never>?
    private var revision = 0
    private var acceptAfterUpdate = false
    private var splitting = false
    private var undoAfterSplit = false
    private var positions = [String:Int]()
    private(set) var reviewSeries = [Series]()
    var seriesCount: Int { reviewSeries.count }
    var reviewedCount: Int { history.reviews.count }
    func hasDecisions(_ g: Series) -> Bool { g.contains { history.choices[$0.id] != nil } }
    var canUndo: Bool { !actions.isEmpty && (!scanning || splitting) }
    var group: Series {
        guard let current, let i = positions[current] else { return [] }
        return groups[i]
    }
    func select(_ key: String?) {
        acceptAfterUpdate = false
        current = key
        index = 0
    }
    func start() {
        guard !scanning else { return }
        scanning = true
        status = "Waiting for Photos access"
        Task {
            let access = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
            guard access == .authorized || access == .limited else {
                status = "Allow DuplicatePhotoFinder in System Settings, Privacy & Security, Photos."
                scanning = false
                return
            }
            do {
                let folder = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                    appropriateFor:nil,create:true).appendingPathComponent("DuplicatePhotoFinder")
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let path = folder.appendingPathComponent("Library.sqlite").path
                let store = try Store(path)
                try loadActions(store)
                revision = try store.read("revision",Revision.self).first?.number ?? 0
                let splits = actions.filter { $0.kind == .split }
                status = "Reading cached features"
                let (series,failures) = try await Task.detached {
                    let cache = try Store(path)
                    var photos = Dictionary(uniqueKeysWithValues:try cache.read("photo",Photo.self).map { ($0.id,$0) })
                    let oldIDs = try cache.read("groups",[[String]].self).first ?? []
                    let failures = try Scanner.scan(cache,photos:&photos) { message in
                        DispatchQueue.main.async { self.status = message }
                    }
                    let dirty = try cache.read("dirty",[String].self).flatMap { $0 }
                    var changed = Set(dirty)
                    for ids in oldIDs where !changed.isDisjoint(with:ids) { changed.formUnion(ids) }
                    let old = oldIDs.map { ids in ids.compactMap { photos[$0] } }.filter { !$0.isEmpty }
                    var groups = old
                    if !changed.isEmpty || old.isEmpty {
                        if old.isEmpty { changed = Set(photos.keys) }
                        groups = Grouping().update(Array(photos.values),old:old,changed:changed,splits:splits)
                        try cache.transaction {
                            try cache.put("groups",groups.map(\.ids))
                            try cache.clearDirty()
                        }
                    }
                    return (groups,failures)
                }.value
                install(series, store:store)
                status = failures == 0 ? "" : "\(failures) unavailable photos. Scan again to retry."
                scanning = false
                recalculate()
            } catch {
                scanning = false
                self.error = error.localizedDescription
                status = "Scan stopped. Scan again to resume."
            }
        }
    }

    func loadActions(_ store: Store) throws {
        actions = try store.read("action",Action.self)
    }

    func install(_ series: [Series], store: Store) {
        db = store
        reviewSeries = series.filter { $0.count > 1 }
        groups = series
        positions = Dictionary(uniqueKeysWithValues:series.enumerated().map { ($0.element.key,$0.offset) })
        history = History(actions,positions:positions)
        if group.isEmpty { select(nil) }
    }
    func keeps(_ g: Series) -> Set<String> {
        var ids = results.predictions[g.key]?.keep ?? []
        for p in g {
            if let value = history.choices[p.id] {
                if value { ids.insert(p.id) } else { ids.remove(p.id) }
            } else if p.protected { ids.insert(p.id) }
        }
        return ids
    }
    func explanation(_ g: Series, for id: String) -> String {
        guard let first = history.first[g.key] else {
            return results.model.predict(g,choices:history.choices,explain:true).reasons[id] ?? ""
        }
        let suggestion = first.before.contains(id) ? "Keep" : "Drop"
        let original = "Original suggestion · " + suggestion
        if let details = first.details {
            if let text = details[id] { return original + " · " + text }
            return "You had already marked this photo before the series changed."
        }
        // Older reviews saved the picks alone. Replay only the evidence available before the first edit.
        let prior = actions.prefix { $0.key != g.key || ($0.kind != .accept && $0.kind != .choice) }
        let previous = History(Array(prior),positions:positions)
        let training = previous.touched.keys.compactMap { positions[$0].map { groups[$0] } }
        if training.count == previous.touched.count,
           let model = Results.calculate(training,previous)?.model {
            let replay = model.predict(g,choices:previous.choices,explain:true)
            if replay.keep == first.before, let text = replay.details[id] {
                return original + ". Recalculated · " + text
            }
        }
        return original + ". No saved confidence or reason."
    }

    func choose(_ i: Int, keep: Bool) {
        let g = group
        guard g.indices.contains(i) else { return }
        act(.choice,photos:[g[i]],keeping:keep ? g[i].id : nil)
    }

    func keepOnly(_ i: Int, in row: Range<Int>) {
        let g = group
        guard row.contains(i), row.lowerBound >= 0, row.upperBound <= g.count else { return }
        act(.choice,photos:Array(g[row]),keeping:g[i].id)
    }

    func act(_ kind: Action.Kind, photos: Series = [], keeping: String? = nil) {
        let g = group
        guard let db, !g.isEmpty, !scanning else { return }
        if kind == .accept {
            guard g.count > 1 else { return }
            if updating {
                acceptAfterUpdate = true
                return
            }
        }
        let keep = keeps(g)
        let first = history.first[g.key]
        var action = Action(kind:kind,ids:g.ids,before:keep,
                            baseline:first?.baseline ?? Model().predict(g).keep)
        if first == nil && (kind == .choice || kind == .accept) {
            action.details = results.model.predict(g,choices:history.choices,explain:true).details
        }
        switch kind {
        case .choice:
            guard !photos.isEmpty else { return }
            for photo in photos { action.choices[photo.id] = photo.id == keeping }
        case .accept:
            action.before = first?.before ?? keep
            action.choices = Dictionary(uniqueKeysWithValues:g.map { ($0.id,keep.contains($0.id)) })
        case .skip: break
        case .split:
            guard g.indices.contains(index), index > 0 else { return }
            action.boundary = g[index].id
        }
        do {
            try db.transaction {
                try db.put("action",action,id:String(format:"%012d",actions.count))
                if kind == .split { try db.put("dirty",action.ids,id:action.ids[0]) }
            }
            actions.append(action)
            history = History(actions,positions:positions)
            if kind == .accept || kind == .skip { select(nil) }
            if kind == .split { splitting = true; regroup(action) }
            else { recalculate() }
        } catch { self.error = error.localizedDescription }
    }

    func undo() {
        if splitting { undoAfterSplit = true; return }
        guard !scanning, let db, let action = actions.last else { return }
        do {
            try db.transaction {
                try db.remove("action",String(format:"%012d",actions.count-1))
                if action.kind == .split { try db.put("dirty",action.ids,id:action.ids[0]) }
            }
            actions.removeLast()
            history = History(actions,positions:positions)
            if action.kind == .split { regroup(action) }
            else {
                if positions[action.key] != nil {
                    select(action.key)
                    if action.kind == .choice {
                        index = action.ids.firstIndex { action.choices[$0] == true }
                            ?? action.ids.firstIndex { action.choices[$0] != nil } ?? 0
                    }
                }
                recalculate()
            }
        } catch { self.error = error.localizedDescription }
    }

    private func regroup(_ action: Action) {
        acceptAfterUpdate = false
        calculation?.cancel()
        revision += 1
        guard let db else { return }
        let old = groups, splits = history.splits
        scanning = true
        status = "Updating series"
        Task {
            let next = await Task.detached {
                Grouping().update(old.flatMap { $0 },old:old,changed:Set(action.ids),splits:splits)
            }.value
            do {
                try db.transaction {
                    try db.put("groups",next.map(\.ids))
                    try db.clearDirty()
                }
                install(next, store:db)
                let members = Set(action.ids)
                select(reviewSeries.first { !members.isDisjoint(with:$0.ids) }?.key)
                status = ""
            } catch { self.error = error.localizedDescription }
            splitting = false
            scanning = false
            if undoAfterSplit {
                undoAfterSplit = false
                undo()
            } else { recalculate() }
        }
    }

    private func recalculate() {
        acceptAfterUpdate = false
        calculation?.cancel()
        revision += 1
        let number = revision, series = groups, labels = history
        updating = true
        calculation = Task.detached {
            guard let output = Results.calculate(series,labels,cancelled:{ Task.isCancelled }) else { return }
            let record = Revision(number:number,model:output.model,
                                  keep:Set(output.predictions.values.flatMap { $0.keep }))
            if Task.isCancelled { return }
            await self.publish(output,record)
        }
    }
    private func publish(_ output: Results, _ record: Revision) {
        guard record.number == revision else { return }
        results = output
        if current == nil { select(output.queue.first) }
        updating = false
        if acceptAfterUpdate {
            acceptAfterUpdate = false
            act(.accept)
            return
        }
        do { try db?.put("revision",record) }
        catch { self.error = error.localizedDescription }
    }
}
