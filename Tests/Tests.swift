import Foundation
import CoreGraphics
import Photos

func check(_ value: Bool, line: Int = #line) {
    if !value { print("Failed at line",line); exit(1) }
}
func shot(_ i: Int, _ value: Float, _ time: Double = 0) -> Photo {
    var p = Photo(id:String(i),date:Date(timeIntervalSince1970:time))
    p.vector = [value,Float(0)].withUnsafeBytes { Data($0) }
    return p
}

func scene(_ rotation: CGFloat, _ brightness: CGFloat, _ other: Bool, shift: CGSize = .zero) -> CGImage {
    let c = CGContext(data:nil,width:512,height:512,bitsPerComponent:8,bytesPerRow:2048,
                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(red:0.2,green:0.4,blue:brightness,alpha:1)
    c.fill(CGRect(x:0,y:0,width:512,height:512))
    c.translateBy(x:shift.width,y:shift.height)
    c.rotate(by:rotation)
    c.setFillColor(red:0.95,green:0.8,blue:0.2,alpha:1)
    if other {
        for x in stride(from:0,to:512,by:24) { c.fill(CGRect(x:x,y:0,width:10,height:512)) }
    } else {
        c.fillEllipse(in:CGRect(x:100,y:120,width:280,height:280))
    }
    return c.makeImage()!
}

@main
struct Tests {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.contains("--library") {
            try benchmarkLibrary()
            return
        }
        try await reviewActions()
        try await recommendationHistory()
        learningChecks()
        let window = CGSize(width:860,height:370)
        check(TileRows(count:2,size:window).rows == [0..<2])
        let five = TileRows(count:5,size:window)
        check(five.rows == [0..<3,3..<5])
        check(five.move(2,by:1) == 4 && five.move(4,by:-1) == 2)
        for count in 1...100 {
            let tiles = TileRows(count:count,size:window)
            check(tiles.rows.flatMap { $0 } == Array(0..<count))
            check(tiles.rows.allSatisfy { !$0.isEmpty && $0.count <= 4 })
        }
        let grouping = Grouping()
        let photos = [shot(1,0),shot(2,0.2,80),shot(3,0.4,160),shot(4,0.8,161),shot(5,2,162)]
        let groups = grouping.update(photos,old:[],changed:Set(photos.ids),splits:[])
        check(groups.map(\.count) == [3,1,1])
        let split = Action(kind:.split,ids:groups[0].ids,boundary:"2")
        let divided = grouping.update(photos,old:groups,changed:["2"],splits:[split])
        check(divided.map(\.count) == [1,2,1,1])
        let extra = shot(6,2,163)
        let updated = grouping.update(photos+[extra],old:groups,changed:["6"],splits:[])
        check(updated.last?.ids == ["5","6"])
        check(Scanner.fresh(extra,extra) && !Scanner.fresh(nil,extra))
        var changed = extra
        changed.modified = Date()
        check(!Scanner.fresh(extra,changed))
        var a = shot(1,0), b = shot(2,0.04)
        a.aesthetic = 0.3
        b.aesthetic = -0.1
        let baseline = Model()
        check(baseline.predict([a,b]).keep == ["1"])
        check(baseline.predict([a,b],explain:true).reasons["1"]!.contains("higher aesthetic score"))
        check(baseline.predict([a,b],explain:true).reasons["2"]!.contains("visual similarity"))
        check(baseline.predict([a,b],choices:["1":false],explain:true).reasons["1"]!.contains("You chose"))
        check(baseline.predict([shot(1,0),shot(2,0)],explain:true).reasons["1"]!.contains("tied"))
        var variation = b
        variation.mouth = 0.7
        var portrait = a
        portrait.mouth = 0.1
        let pair = baseline.predict([portrait,variation],explain:true)
        check(pair.keep.count == 2 && pair.reasons["2"]!.contains("mouth openness"))
        let tie = baseline.predict([shot(1,0),shot(2,0)])
        check(tie.confidence == ["1":.low,"2":.low])
        check(baseline.predict([a,b]).confidence["1"] == .medium)
        check(Confidence.level(margin:2,agrees:true,examples:20) == .high)
        check(Confidence.level(margin:2,agrees:false,examples:20) == .low)
        b.favorite = true
        a.edited = true
        check(baseline.predict([a,b]).keep.count == 2)
        check(baseline.predict([a,b],choices:["2":false]).keep == ["1"])
        check(baseline.predict([a,b],explain:true).reasons["1"]!.contains("edits"))
        check(baseline.predict([a,b],explain:true).reasons["2"]!.contains("favorite"))
        check(baseline.predict([a,b],choices:["2":false]).confidence == ["1":.protected])
        a.edited = false
        b.favorite = false
        var model = Model()
        let prefer = Action(kind:.accept,ids:["1","2"],choices:["1":false,"2":true],before:["1"])
        for _ in 0..<25 { model.train([a,b],History([prefer])) }
        check(model.predict([a,b]).keep == ["2"])
        check(model.predict([a,b],explain:true).reasons["2"]!.contains("lower aesthetic score"))
        model = Model()
        a.mouth = 0.15
        b.mouth = 0.32
        let both = Action(kind:.accept,ids:["1","2"],choices:["1":true,"2":true],before:["1"])
        check(model.predict([a,b]).keep.count == 1)
        for _ in 0..<25 { model.train([a,b],History([both])) }
        check(model.predict([a,b]).keep.count == 2)
        let one = Action(kind:.accept,ids:["1","2"],choices:["1":true,"2":false],before:["1","2"])
        for _ in 0..<25 { model.train([a,b],History([one])) }
        check(model.predict([a,b]).keep.count == 1)
        let confirmed = History([both,one])
        check(confirmed.reviews.count == 1 && confirmed.choices["2"] == false)
        let skipped = History([Action(kind:.skip,ids:[a,b].ids)])
        let pending = Results.calculate([[a,b]],skipped)!
        check(pending.queue.isEmpty && pending.model.examples.isEmpty)
        let partial = History([Action(kind:.choice,ids:[a,b].ids,choices:["1":true],before:["2"])])
        let provisional = Results.calculate([[a,b]],partial)!
        check(provisional.model.extra.weights == baseline.extra.weights)
        check(provisional.model.rank.weights != baseline.rank.weights)
        var distant = shot(7,0.1,500)
        distant.burst = "burst"
        var burst = shot(8,0.2,0)
        burst.burst = distant.burst
        check(grouping.update([burst,distant],old:[],changed:["7"],splits:[]).first?.count == 2)
        distant.latitude = 60
        distant.longitude = 20
        burst.latitude = 60
        burst.longitude = 21
        check(grouping.update([burst,distant],old:[],changed:["7"],splits:[]).count == 2)
        var metrics = Metrics()
        metrics.record(both,both.before)
        check(metrics.matches == 1 && metrics.corrections == 1 && metrics.keepers == 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        do {
            let store = try Store(url.path)
            try store.put("photo",a,id:a.id)
            try store.put("dirty",[a.id],id:a.id)
        }
        let db = try Store(url.path)
        let cached = try db.read("photo",Photo.self)
        check(Scanner.fresh(cached.first,a))
        try db.put("action",prefer,id:"0")
        try db.put("groups",[[a.id,b.id]])
        func replay() throws -> Results {
            let store = try Store(url.path)
            let groups = try store.groups(["1":a,"2":b])
            return try Results.calculate(groups,History(store.read("action",Action.self)))!
        }
        let first = try replay()
        let second = try replay()
        check(first.model.rank.weights == second.model.rank.weights)
        check(first.predictions[[a,b].key]?.keep == second.predictions[[a,b].key]?.keep)
        try db.remove("action","0")
        let undo = try replay()
        check(undo.model.rank.weights == baseline.rank.weights && undo.model.extra.weights == baseline.extra.weights)
        check(Results.calculate(groups,History([]),cancelled:{ true }) == nil)
        print("Grouping, incremental cache, protection, learning, evaluation, restart, undo and cancellation passed.")
        for n in [59000,100000] {
            let sample = (0..<n).map { shot($0,Float($0%4)/10,Double($0/4)*100) }
            let start = Date()
            let series = grouping.update(sample,old:[],changed:Set(sample.ids),splits:[])
            let ranked = Date()
            let result = Results.calculate(series,History([prefer]))!
            print(n,"synthetic shots,",result.queue.count,"pending, grouping",ranked.timeIntervalSince(start),"s, scoring",Date().timeIntervalSince(ranked),"s")
        }
        guard CommandLine.arguments.contains("--vision") else { return }
        do {
            let shift = Scanner.alignment(scene(0,0.8,false),scene(0,0.8,false,shift:CGSize(width:22,height:15)))
            check(abs((shift?.width ?? 0)*512 + 22) < 2 && abs((shift?.height ?? 0)*512 - 15) < 2)
            print("Alignment in image coordinates",shift as Any)
            let x = try Scanner.analyze(scene(0,0.8,false),photo:a)
            let y = try Scanner.analyze(scene(0.03,0.85,false),photo:b)
            let other = try Scanner.analyze(scene(0,0.8,true),photo:extra)
            print("Vision distances",x.distance(y),x.distance(other),"feature bytes",x.vector.count)
            check(x.distance(y) < grouping.threshold && x.distance(other) > grouping.threshold)
        } catch {
            print("Vision failed:",error.localizedDescription)
            exit(1)
        }
    }
}

@MainActor
private func reviewActions() async throws {
    let pair = [shot(1,0), shot(2,0.01)]
    var rows = (1...6).map { shot($0,0) }
    rows[0].favorite = true
    rows[3].edited = true
    let store = try Store(":memory:")
    let review = Library()
    review.install([rows],store:store)
    review.results = Results.calculate([rows],History([]))!
    review.select(rows.key)
    review.keepOnly(2,in:0..<3)
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["3","4"])
    check(review.history.choices == ["1":false,"2":false,"3":true])
    review.keepOnly(2,in:0..<3)
    check(review.keeps(rows) == ["3","4"])
    review.choose(1,keep:true)
    check(review.keeps(rows) == ["2","3","4"])
    review.undo()
    review.undo()
    review.undo()
    while review.updating { await Task.yield() }
    review.choose(1,keep:true)
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["1","2","4"])
    check(review.history.choices == ["2":true])
    review.choose(2,keep:true)
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["1","2","3","4"])
    review.undo()
    review.choose(5,keep:true)
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["1","2","4","6"])
    review.choose(1,keep:false)
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["1","4","6"])
    review.undo()
    review.undo()
    while review.updating { await Task.yield() }
    check(review.keeps(rows) == ["1","2","4"] && review.index == 5)
    let reopened = Library()
    try reopened.loadActions(store)
    reopened.install([rows],store:store)
    reopened.results = Results.calculate([rows],reopened.history)!
    check(reopened.keeps(rows) == ["1","2","4"])
    reopened.select(rows.key)
    reopened.choose(2,keep:true)
    while reopened.updating { await Task.yield() }
    check(reopened.keeps(rows) == ["1","2","3","4"])

    let single = [shot(3,0)]
    let next = [shot(4,0),shot(5,0.02)]
    let library = Library()
    library.install([pair,single,next],store:try Store(":memory:"))
    library.results = Results.calculate(library.groups,History([]))!
    check(library.reviewSeries.map(\.key) == [pair.key,next.key])
    library.select(pair.key)
    library.act(.choice,photos:pair)
    check(library.history.choices == ["1":false,"2":false])
    check(library.keeps(pair).isEmpty && library.current == pair.key)
    library.undo()
    check(library.history.choices.isEmpty && !library.canUndo)
    while library.updating { await Task.yield() }
    library.select(single.key)
    library.act(.accept)
    check(library.history.reviews.isEmpty)

    library.select(pair.key)
    library.act(.choice,photos:[pair[0]])
    library.act(.accept)
    while library.updating { await Task.yield() }
    check(library.history.reviews.count == 1)
    check(library.history.choices == ["1":false,"2":false])
    check(library.explanation(pair,for:"1").contains("Original suggestion · Keep · Low confidence"))
    check(library.explanation(pair,for:"2").contains("Original suggestion · Drop · Low confidence"))

    library.undo()
    library.choose(1,keep:true)
    library.act(.accept)
    library.undo()
    while library.updating { await Task.yield() }
    check(library.history.reviews.isEmpty && library.index == 1)
    check(library.history.choices == ["1":false])

    library.choose(1,keep:true)
    library.act(.accept)
    while library.updating { await Task.yield() }
    check(library.current == next.key && library.index == 0)
    check(library.reviewedCount == 1 && library.history.choices == ["1":false,"2":true])
}

private func learningChecks() {
    var a = shot(10,0), b = shot(11,0.04)
    a.aesthetic = -0.75
    b.aesthetic = -0.8
    let pair = [a,b]
    let rejected = Action(kind:.accept,ids:pair.ids,choices:[a.id:false,b.id:false],before:[a.id])
    let confirmed = History([rejected])
    let change = Action(kind:.choice,ids:pair.ids,choices:[a.id:true])
    let reopened = History([rejected,change])
    check(reopened.reviews.isEmpty && reopened.accepted.isEmpty)
    check(History([rejected,change,rejected]).reviews.count == 1)
    check(History([rejected,Action(kind:.split,ids:pair.ids,boundary:b.id)]).reviews.isEmpty)
    var model = Model()
    let last = model.predict(pair,choices:[a.id:false])
    check(last.confidence[b.id] == .low)
    model.train(pair,confirmed)
    check(!model.predict(pair).keep.isEmpty)
    for _ in 0..<12 { model.train(pair,confirmed) }
    check(model.predict(pair).keep.isEmpty)
    check(model.predict(pair,choices:[a.id:true]).keep.contains(a.id))
    a.favorite = true
    b.edited = true
    check(model.predict([a,b]).keep.count == 2)
    a.favorite = false
    b.edited = false
    a.aesthetic = 0.9
    b.aesthetic = 0.8
    check(!model.predict([a,b]).keep.isEmpty)
    let samples = (0..<14).map { i in
        pair.map { p in
            var copy = p
            copy.id = "\(i)-" + p.id
            return copy
        }
    }
    let actions = samples.dropLast().map { g in
        Action(kind:.accept,ids:g.ids,choices:[g[0].id:false,g[1].id:false],before:[g[0].id])
    }
    let unseen = samples.last!
    let trained = Results.calculate(samples,History(actions))!
    check(trained.queue == [unseen.key])
    let drop = trained.model.predict(unseen,explain:true)
    check(drop.keep.isEmpty && drop.details.count == 2 && drop.details.values.allSatisfy { $0.contains("13 series") && $0.contains("aesthetic") })
    check(!Results.calculate(samples,History(Array(actions.prefix(2))))!.predictions[unseen.key]!.keep.isEmpty)
    let missing = [shot(20,0),shot(21,0)]
    check(!trained.model.predict(missing).keep.isEmpty)
    var repeated = trained.model
    for _ in 0..<100 { repeated.train(pair,confirmed) }
    check(!repeated.predict(missing).keep.isEmpty)
    var portrait = unseen
    portrait[0].face = 0.6
    check(!trained.model.predict(portrait).keep.isEmpty)
    check(trained.model.predict([unseen[0]]).keep == [unseen[0].id])
    let accepted = Action(kind:.accept,ids:pair.ids,choices:[a.id:true,b.id:false],before:[])
    for _ in 0..<25 { model.train(pair,History([accepted])) }
    check(!model.predict(pair).keep.isEmpty)
}

@MainActor
private func recommendationHistory() async throws {
    let store = try Store(":memory:")
    let library = Library()
    let pair = [shot(1,0),shot(2,0.01)]
    library.install([pair],store:store)
    library.results = Results.calculate([pair],History([]))!
    library.select(pair.key)
    library.act(.accept)
    while library.updating { await Task.yield() }
    check(library.reviewedCount == 1)
    library.select(pair.key)
    library.act(.choice,photos:[pair[0]])
    check(library.history.reviews.count == library.reviewedCount)
    library.undo()
    while library.updating { await Task.yield() }
    check(library.history.reviews.count == 1)

    let before = library.explanation(pair,for:"1")
    check(before.contains("Low confidence") && before.contains("tied"))
    var updated = pair
    updated[1].aesthetic = 1
    let restored = Library()
    try restored.loadActions(store)
    restored.install([updated],store:store)
    check(restored.explanation(updated,for:"1") == before)
    restored.install([[pair[0]],[pair[1]]],store:store)
    check(restored.reviewedCount == 0 && restored.history.accepted.isEmpty)
    check(restored.history.choices.count == 2)
    restored.install([pair],store:store)
    check(restored.reviewedCount == 1)
    restored.select(pair.key)
    restored.index = 1
    restored.act(.split)
    while restored.scanning || restored.updating { await Task.yield() }
    check(restored.reviewedCount == 0 && restored.seriesCount == 0)
    restored.undo()
    while restored.scanning || restored.updating { await Task.yield() }
    check(restored.reviewedCount == 1 && restored.seriesCount == 1)

    restored.index = 1
    restored.act(.split)
    check(restored.canUndo)
    restored.undo()
    while restored.scanning || restored.updating { await Task.yield() }
    check(restored.reviewedCount == 1 && restored.seriesCount == 1)

    let old = try Store(":memory:")
    var action = library.history.reviews[0]
    action.details = nil
    try old.put("action",action)
    let legacy = Library()
    try legacy.loadActions(old)
    legacy.install([pair],store:old)
    check(legacy.explanation(pair,for:"1").contains("Recalculated · Low confidence"))
    legacy.install([updated],store:old)
    check(legacy.explanation(updated,for:"1").contains("No saved confidence or reason"))
    print("Original suggestions, replay, split, undo and rescan counts passed.")
}
