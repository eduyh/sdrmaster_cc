import AppKit
import SwiftUI

enum UnifiedSidebarMetrics {
    static let width: CGFloat = 245
    static let headerHeight: CGFloat = 44
}

struct FixedSidebarSplitView<Sidebar: View, Detail: View>: View {
    private let sidebar: Sidebar
    private let detail: Detail

    init(
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: UnifiedSidebarMetrics.width)
                .frame(maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SidebarHeaderBar<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 6) {
            content
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: UnifiedSidebarMetrics.headerHeight)
    }
}
