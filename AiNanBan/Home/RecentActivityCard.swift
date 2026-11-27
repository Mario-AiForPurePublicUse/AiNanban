import SwiftUI

struct RecentActivityCard: View {
    let items: [ActivityItem]
    let onSeeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent activity")
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !items.isEmpty {
                    Button("See all", action: onSeeAll)
                        .font(.subheadline.weight(.medium))
                        .tint(Theme.accent)
                }
            }

            if items.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "clock")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.standby)
                        .frame(width: 40, height: 40)
                        .background(Theme.standby.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing yet").font(.subheadline.weight(.semibold))
                        Text("Calls I handle, requests I resolve and appointments I schedule will appear here once those are available.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .cardSurface()
                .accessibilityElement(children: .combine)
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        ActivityRow(item: item)
                        if item.id != items.last?.id {
                            Divider().padding(.leading, 74).padding(.trailing, 16)
                        }
                    }
                }
                .padding(.vertical, 6)
                .cardSurface()
            }
        }
    }
}

private struct ActivityRow: View {
    let item: ActivityItem

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.kind.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(item.kind.tint)
                .frame(width: 40, height: 40)
                .background(item.kind.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.kind.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(item.kind.tint)
                    Spacer(minLength: 8)
                    Text(item.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                Text(item.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

private extension ActivityItem.Kind {
    var label: String {
        switch self {
        case .callHandled: "Call handled"
        case .requestResolved: "Request resolved"
        case .appointmentScheduled: "Appointment scheduled"
        }
    }

    var symbol: String {
        switch self {
        case .callHandled: "phone.fill"
        case .requestResolved: "checkmark.circle.fill"
        case .appointmentScheduled: "calendar.badge.checkmark"
        }
    }

    var tint: Color {
        switch self {
        case .callHandled: Theme.accent
        case .requestResolved: Theme.available
        case .appointmentScheduled: Theme.busy
        }
    }
}
