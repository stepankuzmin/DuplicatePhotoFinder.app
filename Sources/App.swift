import SwiftUI
import Photos
typealias ViewState<Value> = SwiftUI.State<Value>

private let pages = ["Review","All series","Decisions"]

@main
struct DuplicatePhotoFinder: App {
    @StateObject private var library = Library()
    var body: some Scene {
        WindowGroup {
            Content(library:library)
                .frame(minWidth:840,minHeight:560)
                .task { if library.groups.isEmpty { library.start() } }
        }.commands {
            CommandGroup(replacing:.newItem) {}
            CommandMenu("Navigate") {
                ForEach(pages.indices,id:\.self) { i in
                    Button(pages[i]) { library.page = pages[i] }
                        .keyboardShortcut(KeyEquivalent(Character(String(i+1))),modifiers:.command)
                }
            }
            CommandGroup(replacing:.undoRedo) {
                Button("Undo") { library.undo() }.keyboardShortcut("z").disabled(!library.canUndo)
            }
        }
    }
}

let requests: OperationQueue = {
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 3
    return queue
}()

func photoImage(_ id: String, full: Bool) -> NSImage? {
    let asset = PHAsset.fetchAssets(withLocalIdentifiers:[id],options:nil).firstObject
    return asset.flatMap { Scanner.image($0,size:full ? PHImageManagerMaximumSize : CGSize(width:640,height:640)) }
}

struct Preview: View {
    let id: String
    var full = false
    @ViewState private var image: NSImage?
    @ViewState private var failed = false
    @ViewState private var request: BlockOperation?
    var body: some View {
        ZStack {
            Color.black
            if let image { Image(nsImage:image).resizable().scaledToFit() }
            else if failed { Text("Photo unavailable").foregroundStyle(.white) }
            else { ProgressView() }
        }
        .onAppear {
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak operation] in
                guard operation?.isCancelled == false else { return }
                let result = photoImage(id,full:full)
                DispatchQueue.main.async { [weak operation] in
                    guard let operation, !operation.isCancelled else { return }
                    image = result
                    failed = result == nil
                }
            }
            request = operation
            requests.addOperation(operation)
        }
        .onDisappear { request?.cancel(); request = nil; image = nil }
    }
}

private struct WindowKeys: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    final class Listener: NSView {
        var monitor: Any?
        var handle: ((NSEvent) -> Bool)?
    }

    func makeNSView(context: Context) -> Listener {
        let view = Listener()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak view] event in
            guard let view, let window = view.window, event.window === window,
                  window.isKeyWindow, window.attachedSheet == nil else { return event }
            return view.handle?(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: Listener, context: Context) { view.handle = handle }

    static func dismantleNSView(_ view: Listener, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }
}

struct Content: View {
    @ObservedObject var library: Library
    @ViewState private var pair: (a:Int,b:Int)?
    @ViewState private var mode = CompareMode.switchPhoto
    @ViewState private var peeking = false
    @ViewState private var opacity = 0.5
    @ViewState private var scale: CGFloat = 1
    @ViewState private var offset = CGSize.zero
    @ViewState private var shortcuts = false
    @ViewState private var rowIndex = 0
    @ViewState private var visiblePhotos = Set<String>()
    @ViewState private var gridSize = CGSize.zero
    @ViewState private var viewing = false
    var body: some View {
        VStack(spacing:0) {
            if shortcuts {
                keyboardHelp
            } else if let pair, library.group.indices.contains(pair.a), library.group.indices.contains(pair.b) {
                comparison(library.group,pair.a,pair.b)
            } else if viewing && library.group.indices.contains(library.index) {
                viewer(library.group)
            } else if viewing && library.group.isEmpty && library.updating {
                ZStack {
                    Color.black
                    ProgressView("Updating suggestions…")
                }.preferredColorScheme(.dark)
            } else {
                browser
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(WindowKeys(handle:handle))
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in
            peeking = false
        }
        .onChange(of:library.page) { _,_ in
            shortcuts = false
            pair = nil
            viewing = false
            rowIndex = 0
        }
        .onChange(of:library.current) { _,_ in
            pair = nil
            peeking = false
        }
        .onChange(of:library.index) { _,i in
            if let pair, i != pair.a && i != pair.b { self.pair = nil }
        }
        .onChange(of:library.updating) { _,busy in
            if !busy && library.group.isEmpty { viewing = false }
        }
        .alert("DuplicatePhotoFinder",isPresented:Binding(get:{ library.error != nil },set:{ _ in library.error = nil })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }

    private var visibleSeries: [Series] {
        library.page == "All series" ? library.reviewSeries : library.groups.filter(library.hasDecisions)
    }

    private var browser: some View {
        VStack(spacing:16) {
            HStack {
                Picker("",selection:$library.page) {
                    ForEach(pages,id:\.self) { Text($0) }
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                if library.updating { ProgressView().controlSize(.small) }
                Text("\(library.reviewedCount) of \(library.seriesCount) series reviewed")
                    .foregroundStyle(.secondary)
                Button("Shortcuts  ?") { shortcuts = true }
                Button("Scan again") { library.start() }.disabled(library.scanning || library.updating)
            }
            if !library.status.isEmpty { Text(library.status).textSelection(.enabled) }
            if library.scanning {
                Spacer()
                ProgressView()
                Spacer()
            } else if library.page == "Review" {
                review
            } else {
                if library.page == "Decisions" { evaluation }
                let groups = visibleSeries
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(groups.indices,id:\.self) { i in
                                let g = groups[i]
                                Button {
                                    library.select(g.key)
                                    library.page = "Review"
                                } label: {
                                    HStack {
                                        Preview(id:g[0].id).frame(width:94,height:64).id(g[0].id)
                                        Text(title(g))
                                        Spacer()
                                        Text("\(library.keeps(g).count) to keep")
                                        Text(state(g)).foregroundStyle(.secondary).frame(width:115)
                                    }.padding(6).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).focusable(false)
                                .background(rowIndex == i ? Color.accentColor.opacity(0.25) : .clear)
                                .id(i)
                            }
                        }
                    }
                    .onChange(of:groups.count,initial:true) { _,count in
                        rowIndex = min(rowIndex,max(0,count-1))
                    }
                    .onChange(of:rowIndex) { _,i in reader.scrollTo(i) }
                    .overlay {
                        if groups.isEmpty {
                            ContentUnavailableView(library.page == "Decisions" ? "No decisions yet" : "No series",
                                systemImage:"photo.on.rectangle",description:Text("Press Esc to return to Review."))
                        }
                    }
                }.id(library.page)
            }
            HStack {
                Button("Undo") { library.undo(); library.page = "Review" }.disabled(!library.canUndo)
                Spacer()
                if library.page == "Review" && !library.group.isEmpty && !library.scanning {
                    Button("Fill Window  F") { toggleViewer() }
                    Button("Compare  Z") { toggleCompare() }.disabled((selectedRow?.count ?? 0) < 2)
                    Button("Split  B") { library.act(.split) }.disabled(library.index == 0)
                        .help("Split before the selected photo")
                    Button("Skip  S") { library.act(.skip) }
                    Button("Accept and next  Return") { library.act(.accept) }
                        .buttonStyle(.borderedProminent).disabled(library.group.count < 2)
                }
            }
        }
        .padding(20)

    }

    private var keyboardHelp: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Keyboard shortcuts").font(.title)
            Grid(alignment:.leading,horizontalSpacing:32,verticalSpacing:8) {
                ForEach([
                    ["Command 1 / 2 / 3","Review / All series / Decisions"],
                    ["Arrow keys","Move between photos, or up and down the series list"],
                    ["Return","Accept and advance, or open a highlighted series"],
                    ["S","Skip this series"],
                    ["K","Keep this photo"],
                    ["D or R","Drop this photo"],
                    ["Shift+D","Drop all visible photos"],
                    ["Space","Keep this photo and drop the others in its row"],
                    ["F","Fill the window or return to the grid"],
                    ["Z","Compare two photos in this row or exit Compare"],
                    ["Hold Tab","Show the other photo in Compare"],
                    ["Left / Right in Compare","Change B while A stays fixed, or switch a pair"],
                    ["+ or = / − / 0","Zoom in / out / reset"],
                    ["Shift and arrows","Pan during comparison"],
                    ["B","Split before this photo"],
                    ["Command Z","Undo"],
                    ["? / Esc","Toggle shortcuts / Return to the previous view"]
                ],id:\.self) { row in
                    GridRow { Text(row[0]).bold(); Text(row[1]) }
                }
            }
            Button("Done") { shortcuts = false }
        }
    }

    private var selectedRow: Range<Int>? {
        TileRows(count:library.group.count,size:gridSize).rows.first { $0.contains(library.index) }
    }

    private var activeIndex: Int {
        guard peeking, let pair else { return library.index }
        return library.index == pair.a ? pair.b : pair.a
    }

    private func toggleCompare() {
        peeking = false
        if pair != nil { pair = nil; return }
        guard let row = selectedRow, row.count > 1 else { return }
        let i = library.index
        pair = (i,row.contains(i+1) ? i+1 : i-1)
        mode = .switchPhoto
        scale = 1
        offset = .zero
        opacity = 0.5
    }

    private func moveComparison(_ delta: Int) {
        guard let pair, let row = selectedRow else { return }
        peeking = false
        if row.count == 2 {
            library.index = library.index == pair.a ? pair.b : pair.a
            return
        }
        var next = pair.b
        repeat {
            next += delta
            if next == row.upperBound { next = row.lowerBound }
            if next < row.lowerBound { next = row.upperBound-1 }
        } while next == pair.a
        self.pair = (pair.a,next)
        library.index = next
    }

    private func toggleViewer() {
        if pair != nil { pair = nil; peeking = false; viewing = true }
        else { viewing.toggle() }
    }

    private func comparison(_ g: Series, _ a: Int, _ b: Int) -> some View {
        let keep = library.keeps(g)
        let active = activeIndex
        return VStack(spacing:0) {
            HStack(spacing:12) {
                ForEach([a,b],id:\.self) { i in
                    Button { library.index = i } label: {
                        HStack {
                            Text(i == a ? "A  ·  Photo \(i+1)" : "B  ·  Photo \(i+1)").bold()
                            Text(keep.contains(g[i].id) ? "Keep" : "Drop")
                                .foregroundStyle(keep.contains(g[i].id) ? Color.green : .red)
                        }
                        .padding(.horizontal,12).padding(.vertical,7)
                        .background(active == i ? Color.accentColor.opacity(0.25) : .clear,in:RoundedRectangle(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).stroke(active == i ? Color.accentColor : .secondary))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Picker("Mode",selection:$mode) {
                    ForEach(CompareMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button("Done  Esc") { toggleCompare() }
            }.padding(12)
            Comparison(reference:g[a].id,candidate:g[b].id,mode:peeking ? .switchPhoto : mode,
                       showingB:active == b,opacity:opacity,scale:scale,offset:$offset)
                .id(g[a].id)
            HStack(spacing:12) {
                Text("Hold Tab to switch")
                if mode == .overlay {
                    Text("B  \(Int(opacity*100))%").monospacedDigit()
                    Slider(value:$opacity,in:0.05...0.95).frame(width:100).accessibilityLabel("Photo B opacity")
                } else if mode == .split {
                    Text("Drag the divider")
                } else if (selectedRow?.count ?? 0) > 2 {
                    Text("Left / Right to change B")
                }
                Spacer()
                Button("−") { scale = max(1,scale-0.5) }
                Text("\(scale,specifier:"%.1f")×").monospacedDigit()
                Button("+") { scale = min(8,scale+0.5) }
                Button("Reset  0") { scale = 1; offset = .zero }
            }.padding(12)
            HStack {
                Text("Photo \(active+1)").bold()
                Button("Keep  K") { library.choose(active,keep:true) }
                Button("Drop  D") { library.choose(active,keep:false) }
                Spacer()
                Text("Space  Keep only this photo in its row").foregroundStyle(.secondary)
            }.padding([.horizontal,.bottom],12)
        }.background(Color(white:0.09)).preferredColorScheme(.dark)
    }

    private func decision(_ p: Photo, keep: Bool) -> String {
        let label = keep ? "Keep" : "Drop"
        if library.history.choices[p.id] != nil { return "Your choice · " + label }
        guard !library.updating, let key = library.current,
              let level = library.results.predictions[key]?.confidence[p.id] else { return label + " · Updating…" }
        return label + " · " + level.label
    }

    private func reason(_ g: Series) -> String {
        guard g.indices.contains(library.index) else { return "" }
        if library.updating { return "Updating suggestions…" }
        return library.explanation(g,for:g[library.index].id)
    }

    private let choiceHint = "K  Keep     D  Drop     Space  Keep only this photo in its row"

    private func viewer(_ g: Series) -> some View {
        let photo = g[library.index]
        let keep = library.keeps(g).contains(photo.id)
        return Preview(id:photo.id,full:true).id(photo.id)
            .onTapGesture(count:2) { viewing = false }
            .overlay(alignment:.bottom) {
                HStack(spacing:14) {
                    Text("Photo \(library.index+1) of \(g.count)").monospacedDigit()
                    Text(decision(photo,keep:keep)).bold().foregroundStyle(keep ? Color.green : .red)
                    Spacer()
                    Text(choiceHint)
                    Button("Esc  Exit") { viewing = false }
                }.padding(10).background(.black.opacity(0.65))
            }
            .preferredColorScheme(.dark)
    }

    private func dropVisible() {
        let g = library.group
        if let pair, mode != .switchPhoto && !peeking {
            library.act(.choice,photos:[g[pair.a],g[pair.b]])
        } else if viewing || pair != nil {
            library.choose(activeIndex,keep:false)
        } else {
            library.act(.choice,photos:g.filter { visiblePhotos.contains($0.id) })
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if event.keyCode == 48, pair != nil, !shortcuts, flags.intersection([.command,.control,.option]).isEmpty {
            peeking = event.type == .keyDown
            return true
        }
        guard event.type == .keyDown else { return false }
        guard flags.intersection([.control,.option]).isEmpty,
              let character = event.charactersIgnoringModifiers?.lowercased().first else { return false }
        let key = KeyEquivalent(character)
        let shift = flags.contains(.shift)
        if flags.contains(.command) {
            guard !shift else { return false }
            switch key {
            case "1": library.page = pages[0]
            case "2": library.page = pages[1]
            case "3": library.page = pages[2]
            case "z": if !event.isARepeat && library.canUndo { library.undo() }
            default: return false
            }
            return true
        }
        let arrows: [KeyEquivalent] = [.leftArrow,.rightArrow,.upArrow,.downArrow]
        guard arrows.contains(key) || ["?","s","b","z","+","=","-","0","k","r","d","f",.return,.space,.escape].contains(key)
                || (shift && key == "/") else { return false }
        if event.isARepeat && !arrows.contains(key) && !["+","=","-"].contains(key) { return true }
        if key == "?" || (shift && key == "/") {
            peeking = false
            shortcuts.toggle()
            return true
        }
        if shortcuts {
            if key == .escape { shortcuts = false }
            return true
        }
        guard !library.scanning else { return true }
        if library.page != "Review" {
            if key == .escape { library.page = "Review"; return true }
            let groups = visibleSeries
            guard groups.indices.contains(rowIndex) else { return true }
            switch key {
            case .upArrow: rowIndex = max(0,rowIndex-1)
            case .downArrow: rowIndex = min(groups.count-1,rowIndex+1)
            case .return:
                library.select(groups[rowIndex].key)
                library.page = "Review"
            default: return true
            }
            return true
        }
        let g = library.group, i = library.index
        guard g.indices.contains(i) else { return true }
        if shift && key == "d" {
            dropVisible()
            return true
        }
        if pair != nil && shift && arrows.contains(key) {
            switch key {
            case .leftArrow: offset.width += 40
            case .rightArrow: offset.width -= 40
            case .upArrow: offset.height += 40
            case .downArrow: offset.height -= 40
            default: break
            }
            return true
        }
        if let pair, arrows.contains(key) {
            if key == .leftArrow || key == .rightArrow { moveComparison(key == .leftArrow ? -1 : 1) }
            else { library.index = key == .upArrow ? pair.a : pair.b }
            return true
        }
        switch key {
        case .leftArrow: library.index = max(0,i-1)
        case .rightArrow: library.index = min(g.count-1,i+1)
        case .upArrow,.downArrow:
            let delta = key == .upArrow ? -1 : 1
            if viewing { library.index = min(g.count-1,max(0,i+delta)) }
            else { library.index = TileRows(count:g.count,size:gridSize).move(i,by:delta) }
        case .return: library.act(.accept)
        case "s": library.act(.skip)
        case "b": library.act(.split)
        case "z": toggleCompare()
        case "+","=","-":
            if pair == nil { toggleCompare() }
            scale = min(8,max(1,scale + (key == "-" ? -0.5 : 0.5)))
        case "0" where pair != nil: scale = 1; offset = .zero
        case .space:
            if let row = selectedRow { library.keepOnly(activeIndex,in:row) }
        case "k","r","d": library.choose(activeIndex,keep:key == "k")
        case "f": toggleViewer()
        case .escape where pair != nil: toggleCompare()
        case .escape where viewing: viewing = false
        default: return true
        }
        return true
    }

    func title(_ g: Series) -> String {
        let date = g.first?.date?.formatted(date:.long,time:.shortened) ?? "Unknown date"
        return "\(date) · \(g.count) \(g.count == 1 ? "photo" : "photos")"
    }
    func state(_ g: Series) -> String {
        let h = library.history
        if h.accepted.contains(g.key) { return "Accepted" }
        if h.skipped.contains(g.key) { return "Skipped" }
        if library.hasDecisions(g) { return "In progress" }
        return "Suggested"
    }
    @ViewBuilder var review: some View {
        let g = library.group
        if g.isEmpty {
            Spacer()
            Text(library.updating ? "Updating suggestions" : "No series waiting for review")
            Spacer()
        } else {
            let keep = library.keeps(g)
            HStack {
                Text(title(g)).font(.title2)
                if let p = g.first, let lat = p.latitude, let lon = p.longitude {
                    Text(String(format:"%.3f°, %.3f°",lat,lon)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Drop all visible photos   Shift+D") { dropVisible() }
                    .fixedSize()
                    .disabled(visiblePhotos.isEmpty)
            }
            HStack {
                Text("Photo \(library.index+1) · \(reason(g))")
                Spacer()
                Text(choiceHint).font(.callout).foregroundStyle(.secondary).fixedSize()
            }
            GeometryReader { proxy in
                let tiles = TileRows(count:g.count,size:proxy.size)
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:12) {
                            ForEach(tiles.rows,id:\.lowerBound) { row in
                                HStack(spacing:12) {
                                    ForEach(row,id:\.self) { i in
                                        card(g[i],i,keep.contains(g[i].id))
                                            .frame(maxWidth:.infinity)
                                    }
                                }.frame(height:tiles.height).id(row.lowerBound)
                            }
                        }.padding(.horizontal,3)
                    }
                    .onChange(of:proxy.size,initial:true) { _,size in gridSize = size }
                    .onChange(of:library.index,initial:true) { _,i in
                        if let row = tiles.rows.first(where:{ $0.contains(i) }) { reader.scrollTo(row.lowerBound) }
                    }
                    .onChange(of:library.current) { _,_ in reader.scrollTo(0,anchor:.top) }
                }
            }
        }
    }
    func card(_ p: Photo, _ i: Int, _ keep: Bool) -> some View {
        let color = keep ? Color.green : Color.red
        return VStack(spacing:0) {
            Preview(id:p.id)
                .onScrollVisibilityChange(threshold:0.01) { visible in
                    if visible { visiblePhotos.insert(p.id) }
                    else { visiblePhotos.remove(p.id) }
                }
                .onDisappear { visiblePhotos.remove(p.id) }
                .id(p.id)
                .contentShape(Rectangle())
                .overlay(alignment:.topLeading) {
                    if p.protected {
                        Text([p.favorite ? "Favorite" : "",p.edited ? "Edited" : ""].filter { !$0.isEmpty }.joined(separator:" · "))
                            .padding(5).background(.regularMaterial,in:Capsule()).padding(6)
                    }
                }
                .overlay(alignment:.topTrailing) {
                    Text("\(i+1)").monospacedDigit().padding(5).background(.regularMaterial,in:Circle()).padding(6)
                }
                .onTapGesture(count:2) { library.index = i; viewing = true }
                .onTapGesture { library.index = i }
            VStack(spacing:4) {
                Text(decision(p,keep:keep))
                    .font(.caption)
                HStack {
                    ForEach([true,false],id:\.self) { value in
                        Button(value ? "Keep" : "Drop") {
                            library.index = i
                            library.choose(i,keep:value)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(keep == value ? color : .gray.opacity(0.35))
                        .focusable(false)
                    }
                }
            }.padding(8).frame(maxWidth:.infinity).background(color.opacity(0.13))
        }.clipShape(RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).stroke(i == library.index ? Color.accentColor : .clear,lineWidth:3))
    }
    var evaluation: some View {
        let h = library.history
        let total = h.reviews.count+h.splits.count
        return VStack(alignment:.leading) {
            Text("Series split: \(h.splits.count) of \(total) (\(100*h.splits.count/max(1,total))%)")
            ForEach([25,50,100,200,h.reviews.count].filter { $0 > 0 && $0 <= h.reviews.count }.reduce(into:[Int]()) {
                if !$0.contains($1) { $0.append($1) }
            },id:\.self) { n in
                let sample = h.reviews.prefix(n)
                let learned = sample.reduce(into:Metrics()) { $0.record($1,$1.before) }
                let original = sample.reduce(into:Metrics()) { $0.record($1,$1.baseline) }
                let count = n == 1 ? "1 review" : "\(n) reviews"
                Text("\(count) · Personalized · \(learned.summary)")
                Text("\(count) · Initial · \(original.summary)").foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
