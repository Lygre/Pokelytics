import SwiftUI

extension View {
    /// Give scrolling and geometry-based sheets a usable initial size without
    /// fixing their width. The same planner session owns wide and narrow layouts.
    @ViewBuilder func plannerSheetSize(wide: Bool = false) -> some View {
        #if os(macOS)
        formStyle(.grouped)
            .frame(minWidth: 480, idealWidth: wide ? 980 : 640, maxWidth: .infinity,
                   minHeight: 360, idealHeight: wide ? 680 : 540, maxHeight: .infinity)
        #else
        self
        #endif
    }

    func plannerSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>, wide: Bool = false, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item) { content($0).plannerSheetSize(wide: wide) }
    }

    func plannerSheet<Content: View>(
        isPresented: Binding<Bool>, wide: Bool = false, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented) { content().plannerSheetSize(wide: wide) }
    }

    func plannerCover<Item: Identifiable, Content: View>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        #if os(macOS)
        plannerSheet(item: item, wide: true, content: content)
        #else
        fullScreenCover(item: item, content: content)
        #endif
    }

    func plannerCover<Content: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(macOS)
        plannerSheet(isPresented: isPresented, wide: true, content: content)
        #else
        fullScreenCover(isPresented: isPresented, content: content)
        #endif
    }
}

#if os(macOS)
/// Preserve each card's disclosure state when switching to a vertical layout.
struct MacPlanColumns<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var wide = false

    var body: some View {
        let layout = wide && !textSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        layout { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.width >= 720 } action: { wide = $0 }
    }
}
#endif

/// Both launch points use the same session and planner routing. TwoPickView
/// needs a navigation stack, while AdaptiveView already owns one.
struct PlannerDestination: View {
    let workspace: Workspace
    let session: PlanningSession
    var source: InsightsModel? = nil
    let close: () -> Void

    var body: some View {
        let memberCount = session.original.members.count
        if (4...5).contains(memberCount) && !(memberCount == 5 && workspace.retainedAdaptive != nil) {
            NavigationStack {
                TwoPickView(workspace: workspace, session: session, source: source, close: close)
            }
        } else {
            AdaptiveView(workspace: workspace, source: source, close: close)
        }
    }
}
