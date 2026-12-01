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
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

            Divider()
                .padding(.horizontal, 10)

            VStack(alignment: .leading, spacing: 6) {
                if awaitingApproval && !quest.completed {
                    Text("Awaiting your approval")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.onPrimaryContainer)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.primaryContainer))
                }
                Text(quest.repositoryPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))
                    .font(.system(size: 13))
                    .foregroundColor(Theme.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress)
                    .tint(quest.completed ? Theme.success : Theme.primary)
                Text(quest.tickets.isEmpty ? "No tickets yet" : "\(quest.tickets.filter(\.done).count) of \(quest.tickets.count) tickets")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: DashboardMetrics.cardWidth, height: DashboardMetrics.cardHeight, alignment: .top)
        .background(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).fill(Theme.surfaceLowest))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusXL, style: .continuous).strokeBorder(isHovered ? Theme.borderStrong : Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(isHovered ? 0.12 : 0.06), radius: isHovered ? 14 : 8, y: isHovered ? 6 : 3)
        .scaleEffect(isHovered ? 1.01 : 1.0)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: quest.completed ? "checkmark.seal.fill" : "flag.checkered")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(quest.completed ? Theme.success : Theme.primary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Theme.primaryContainer.opacity(0.7)))
            VStack(alignment: .leading) {
                Text(quest.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.primaryText)
                    .lineLimit(1)
                Text("Quest")
                    .font(.body)
                    .foregroundColor(Theme.secondaryText)
            }
            Spacer()
            Text(quest.completed ? "Complete" : quest.stage.title)
                .font(.headline)
                .fontWeight(.medium)
                .foregroundColor(quest.completed ? Theme.success : Theme.primary)
        }
    }
}
