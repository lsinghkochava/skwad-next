import SwiftUI

/// A quest at a glance on the dashboard: stage, ticket progress and whether it needs the user.
struct QuestCardView: View {
    let quest: Quest
    @State private var isHovered = false

    private var awaitingApproval: Bool {
        quest.runs.last { $0.stage == quest.stage }?.status == .awaitingApproval
    }

    private var progress: Double {
        quest.tickets.isEmpty ? 0 : Double(quest.tickets.filter(\.done).count) / Double(quest.tickets.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: quest.completed ? "checkmark.seal.fill" : "flag.checkered")
                    .foregroundColor(quest.completed ? Theme.success : Theme.primary)
                Text(quest.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.primaryText)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(quest.completed ? "Complete" : quest.stage.title)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.secondaryText)
                if awaitingApproval && !quest.completed {
                    Text("Awaiting approval")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.onPrimaryContainer)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primaryContainer))
                }
            }
            if !quest.tickets.isEmpty {
                ProgressView(value: progress)
                    .tint(quest.completed ? Theme.success : Theme.primary)
                Text("\(quest.tickets.filter(\.done).count) of \(quest.tickets.count) tickets")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.secondaryText)
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).fill(Theme.surfaceLowest))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).strokeBorder(isHovered ? Theme.borderStrong : Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(isHovered ? 0.12 : 0.06), radius: isHovered ? 14 : 8, y: isHovered ? 6 : 3)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
