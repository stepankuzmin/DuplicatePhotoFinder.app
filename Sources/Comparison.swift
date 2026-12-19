import SwiftUI

enum CompareMode: String, CaseIterable {
    case switchPhoto = "Switch", split = "Split", overlay = "Overlay"
}

struct Comparison: View {
    let reference: String
    let candidate: String
    let mode: CompareMode
    let showingB: Bool
    let opacity: Double
    let scale: CGFloat
    @Binding var offset: CGSize
    @GestureState private var drag = CGSize.zero
    @ViewState private var divider = 0.5
    @ViewState private var a: CGImage?
    @ViewState private var b: CGImage?
    @ViewState private var shift: CGSize?
    @ViewState private var failed = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Color.black
                if let a, let b {
                    let fit = min(size.width/CGFloat(a.width),size.height/CGFloat(a.height))
                    let frame = CGSize(width:CGFloat(a.width)*fit,height:CGFloat(a.height)*fit)
                    layer(a,frame:frame,shift:.zero)
                        .opacity(mode == .switchPhoto && showingB ? 0 : 1)
                    layer(b,frame:frame,shift:shift ?? .zero)
                        .opacity(mode == .overlay ? opacity : mode == .split || showingB ? 1 : 0)
                        .mask(alignment:.trailing) {
                            Rectangle().frame(width:size.width * (mode == .split ? 1-divider : 1))
                        }
                    if shift == nil {
                        Text("Couldn’t align these photos").padding(6).background(.black.opacity(0.7))
                            .frame(maxHeight:.infinity,alignment:.top)
                    }
                } else if failed {
                    Text("Photo unavailable")
                } else {
                    ProgressView("Loading comparison…")
                }
            }
            .frame(width:size.width,height:size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture().updating($drag) { value,state,_ in state = value.translation }
                .onEnded { value in
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                })
            .overlay(alignment:.leading) {
                if mode == .split {
                    ZStack {
                        Rectangle().fill(.white).frame(width:2)
                        Image(systemName:"arrow.left.and.right").padding(7).background(.black,in:Circle())
                    }
                    .frame(width:36).contentShape(Rectangle())
                    .offset(x:divider*size.width-18)
                    .gesture(DragGesture(minimumDistance:0,coordinateSpace:.named("comparison"))
                        .onChanged { divider = min(0.98,max(0.02,$0.location.x / max(1,size.width))) })
                }
            }
            .coordinateSpace(name:"comparison")
        }
        .task(id:candidate) {
            b = nil
            failed = false
            async let next = Self.load(candidate)
            if a == nil { a = await Self.load(reference) }
            guard let a, let image = await next else {
                if !Task.isCancelled { failed = true }
                return
            }
            guard !Task.isCancelled else { return }
            let translation = await Task.detached { Scanner.alignment(a,image) }.value
            guard !Task.isCancelled else { return }
            shift = translation
            b = image
        }
    }

    private func layer(_ image: CGImage, frame: CGSize, shift: CGSize) -> some View {
        Image(decorative:image,scale:1).resizable().scaledToFit()
            .frame(width:frame.width,height:frame.height)
            .offset(x:frame.width*shift.width,y:frame.height*shift.height)
            .scaleEffect(scale)
            .offset(x:offset.width+drag.width,y:offset.height+drag.height)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private nonisolated static func load(_ id: String) async -> CGImage? {
        await withCheckedContinuation { continuation in
            requests.addOperation {
                let image = photoImage(id,full:true)
                continuation.resume(returning:image?.cgImage(forProposedRect:nil,context:nil,hints:nil))
            }
        }
    }
}
