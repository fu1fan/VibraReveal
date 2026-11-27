import SwiftUI
import AppKit

/// A single app-owned scroll layer. Grouped Form is intentionally not placed
/// inside it, so SwiftUI has no second scroller to restore on every layout.
struct InspectorScrollContainer<Content:View>:NSViewRepresentable {
    let content:Content
    init(@ViewBuilder content:()->Content){self.content=content()}
    func makeNSView(context:Context)->InspectorScrollView {
        let scroll=InspectorScrollView()
        scroll.borderType = .noBorder;scroll.drawsBackground=false
        scroll.hasVerticalScroller=false;scroll.hasHorizontalScroller=false
        scroll.scrollerStyle = .overlay;scroll.autohidesScrollers=true
        scroll.horizontalScrollElasticity = .none;scroll.verticalScrollElasticity = .automatic
        scroll.automaticallyAdjustsContentInsets=false
        let host=NSHostingView(rootView:root(context))
        host.isFlipped=true
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints=false
        scroll.documentView=host
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo:scroll.contentView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo:scroll.contentView.trailingAnchor),
            host.topAnchor.constraint(equalTo:scroll.contentView.topAnchor)
        ])
        return scroll
    }
    func updateNSView(_ scroll:InspectorScrollView,context:Context){
        guard let host=scroll.documentView as? NSHostingView<AnyView> else{return}
        host.rootView=root(context);host.invalidateIntrinsicContentSize()
    }
    private func root(_ context:Context)->AnyView {
        AnyView(content.environment(\.isEnabled,context.environment.isEnabled)
            .environment(\.colorScheme,context.environment.colorScheme)
            .environment(\.controlSize,context.environment.controlSize))
    }
}

final class InspectorScrollView:NSScrollView {
    override var acceptsFirstResponder:Bool {true}
    override func tile(){
        // These controls belong to this view; there is no SwiftUI Form/List that
        // can request a legacy gutter. Respect global appearance, only hide our indicators.
        if hasVerticalScroller {hasVerticalScroller=false}
        if hasHorizontalScroller {hasHorizontalScroller=false}
        if scrollerStyle != .overlay {scrollerStyle = .overlay}
        super.tile()
    }
    override func keyDown(with event:NSEvent){
        let distance:CGFloat
        switch event.keyCode {
        case 116:distance = -contentView.bounds.height * 0.9
        case 121:distance = contentView.bounds.height * 0.9
        case 126:distance = -28
        case 125:distance = 28
        case 115:distance = -(documentView?.bounds.height ?? 0)
        case 119:distance = documentView?.bounds.height ?? 0
        default:super.keyDown(with:event);return
        }
        guard let documentView else{return}
        let maximum=max(0,documentView.bounds.height-contentView.bounds.height)
        let origin=max(0,min(maximum,contentView.bounds.minY+distance))
        contentView.scroll(to:NSPoint(x:0,y:origin));reflectScrolledClipView(contentView)
    }
}

struct InspectorSection<Content:View,Header:View>:View {
    let content:Content,header:Header
    init(@ViewBuilder content:()->Content,@ViewBuilder header:()->Header){self.content=content();self.header=header()}
    var body:some View {
        VStack(alignment:.leading,spacing:6){
            header.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal,4)
            GroupBox {VStack(alignment:.leading,spacing:10){content}.frame(maxWidth:.infinity,alignment:.leading)}
        }
    }
}
extension InspectorSection where Header == Text {
    init(_ title:String,@ViewBuilder content:()->Content){self.init(content:content,header:{Text(title)})}
}
