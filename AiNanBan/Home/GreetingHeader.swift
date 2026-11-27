import SwiftUI

struct GreetingHeader: View {
    /// How the assistant addresses its owner, from their account and preferences.
    let ownerName: String
    let assistantName: String

    private var greeting: String {
        let salutation: String
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: salutation = "Good morning"
        case 12..<17: salutation = "Good afternoon"
        default: salutation = "Good evening"
        }
        return ownerName.isEmpty ? "\(salutation)." : "\(salutation), \(ownerName)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            Text(greeting)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
            Text("\(assistantName) has your day covered.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
