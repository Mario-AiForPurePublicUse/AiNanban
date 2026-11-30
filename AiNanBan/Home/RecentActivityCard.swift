import SwiftUI

struct RecentActivityCard: View {
    let records: [ActionRecord]
    let onSeeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent activity")
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !records.isEmpty {
                    Button("See all", action: onSeeAll)
                        .font(.subheadline.weight(.medium))
                        .tint(Theme.accent)
                }
            }

            if records.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "clock")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.standby)
                        .frame(width: 40, height: 40)
                        .background(Theme.standby.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Nothing yet").font(.subheadline.weight(.semibold))
                        Text("When I look something up or add something for you, it appears here with what happened.")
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
                    ForEach(records) { record in
                        ActivityRow(record: record)
                        if record.id != records.last?.id {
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
    let record: ActionRecord
    @Environment(ActionCenter.self) private var actions

    var body: some View {
        let style = StatusStyle(record.state)
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: record.kind.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(style.tint)
                .frame(width: 40, height: 40)
                .background(style.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(style.label).font(.caption.weight(.semibold)).foregroundStyle(style.tint)
                    Spacer(minLength: 8)
                    Text(record.updatedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated)).font(.caption).foregroundStyle(.secondary)
                }
                Text(record.kind.title).font(.subheadline.weight(.semibold))
                Text(record.action.summary(in: actions.displayTimeZone)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}
