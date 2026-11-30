import SwiftUI

struct HeaderTitleView: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(Theme.primaryText)
            .lineLimit(1)
    }
}
