import SwiftUI

/// A split button with a primary action on the left and a dropdown chevron on the right.
/// The chevron presents arbitrary popover content.
struct SplitButton<PopoverContent: View>: View {
    let title: String
    let height: CGFloat
    let action: () -> Void
    @ViewBuilder let popoverContent: () -> PopoverContent

    @State private var showPopover = false

    init(
        _ title: String,
        height: CGFloat = 38,
        action: @escaping () -> Void,
        @ViewBuilder popover: @escaping () -> PopoverContent
    ) {
        self.title = title
        self.height = height
        self.action = action
        self.popoverContent = popover
    }

    var body: some View {
        HStack(spacing: 0) {
            // Main button
            Button {
                action()
            } label: {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)

            // Separator
            Rectangle()
                .fill(Theme.onPrimary.opacity(0.35))
                .frame(width: 1, height: height * 0.5)

            // Chevron button
            Button {
                showPopover.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Theme.onPrimary)
                    .frame(width: 32, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showPopover) {
                popoverContent()
            }
        }
        .background(Theme.primary)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusLarge, style: .continuous))
    }
}
