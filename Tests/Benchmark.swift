import Foundation

@MainActor
func benchmarkLibrary() throws {
    let path = URL.applicationSupportDirectory.appendingPathComponent("DuplicatePhotoFinder/Library.sqlite").path
    let start = Date()
    let store = try Store(path, readOnly:true)
    let photos = try store.read("photo",Photo.self)
    let actions = try store.read("action",Action.self)
    let loaded = Date()
    let ids = Set(photos.ids)
    let groups = Grouping().update(photos,old:[],changed:ids,splits:actions.filter { $0.kind == .split })
    let positions = Dictionary(uniqueKeysWithValues:groups.enumerated().map { ($0.element.key,$0.offset) })
    let history = History(actions,positions:positions)
    let grouped = Date()
    let output = Results.calculate(groups,history)!
    let scored = Date()
    print(photos.count,"cached photos,",groups.count,"groups,",output.queue.count,"pending")
    print("Load",loaded.timeIntervalSince(start),"s, group",grouped.timeIntervalSince(loaded),"s, score",scored.timeIntervalSince(grouped),"s")
    check(ids.count == photos.count && photos.count == groups.reduce(0) { $0+$1.count })
    check(Set(groups.flatMap { $0.ids }) == ids)
    var automatic = 0, protected = 0, forced = 0
    for group in groups {
        let keep = output.predictions[group.key]!.keep
        if group.count == 2, keep.count == 1, group.allSatisfy({ !$0.protected && history.choices[$0.id] == nil }),
           let winner = keep.first, let other = group.first(where:{ $0.id != winner }) {
            let prediction = output.model.predict(group,choices:[winner:false])
            check(prediction.confidence[other.id] == .low)
            forced += 1
        }
        for photo in group {
            let hasConfidence = output.predictions[group.key]!.confidence[photo.id] != nil
            check(hasConfidence == (history.choices[photo.id] == nil))
            if hasConfidence { automatic += 1 }
            if let choice = history.choices[photo.id] { check(keep.contains(photo.id) == choice) }
            else if photo.protected {
                check(keep.contains(photo.id) && output.predictions[group.key]?.confidence[photo.id] == .protected)
                protected += 1
            }
        }
    }
    print(protected,"protected photos,",forced,"lone candidates with low confidence")
    print(automatic,"automatic choices with confidence,",history.reviews.count,"completed series")
    let library = Library()
    try library.loadActions(store)
    library.install(groups,store:store)
    library.results = output
    var replayed = 0
    for action in history.reviews {
        let series = groups[positions[action.key]!]
        for id in action.ids {
            let text = library.explanation(series,for:id)
            if text.contains("Recalculated") { replayed += 1 }
        }
    }
    print(replayed,"recalculated explanations for older reviews")
    guard let key = output.queue.first, let group = groups.first(where:{ $0.key == key }) else { return }
    let photo = group[0]
    let before = output.predictions[key]!.keep
    let choice = Action(kind:.choice,ids:group.ids,choices:[photo.id:!before.contains(photo.id)],before:before)
    let scratch = try Store(":memory:")
    let feedback = Date()
    try scratch.put("action",choice)
    let labels = History(actions+[choice],positions:positions)
    let saved = Date()
    let new = Results.calculate(groups,labels)!
    let record = Revision(number:1,model:new.model,keep:Set(new.predictions.values.flatMap { $0.keep }))
    try scratch.put("revision",record)
    print("In-memory choice",saved.timeIntervalSince(feedback)*1000,"ms, rescore and serialize",Date().timeIntervalSince(saved),"s")
    check(new.predictions[key]!.keep.contains(photo.id) != before.contains(photo.id))
    let undo = Results.calculate(groups,history)!
    check(undo.queue == output.queue && undo.predictions.mapValues(\.keep) == output.predictions.mapValues(\.keep))
    let incremental = Grouping().update(photos,old:groups,changed:[photo.id],splits:history.splits)
    check(incremental.map(\.ids) == groups.map(\.ids))
    let persisted = try store.read("groups",[[String]].self).first
    if let persisted { check(persisted == groups.map(\.ids)) }
    let savedRevision = try store.read("revision",Revision.self).first
    if let savedRevision {
        check(savedRevision.keep == Set(output.predictions.values.flatMap { $0.keep }))
    }
    print("Protection, choice, undo and incremental grouping passed.")
}
