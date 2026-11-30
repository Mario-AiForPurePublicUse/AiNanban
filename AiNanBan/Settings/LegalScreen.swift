import SwiftUI

/// One open-source component whose licence must travel with the app.
struct LicenseNotice: Identifiable, Equatable {
    let id: String
    let name: String
    let licenseName: String
    let sourceURL: URL
    /// File name (without extension) of the bundled licence text.
    let resource: String

    static let all: [LicenseNotice] = [
        LicenseNotice(id: "mlx-swift", name: "MLX Swift", licenseName: "MIT", sourceURL: URL(string: "https://github.com/ml-explore/mlx-swift")!, resource: "mlx-swift"),
        LicenseNotice(id: "mlx-swift-lm", name: "MLX Swift LM", licenseName: "MIT", sourceURL: URL(string: "https://github.com/ml-explore/mlx-swift-lm")!, resource: "mlx-swift-lm"),
        LicenseNotice(id: "swift-transformers", name: "swift-transformers", licenseName: "Apache 2.0", sourceURL: URL(string: "https://github.com/huggingface/swift-transformers")!, resource: "swift-transformers"),
    ]

    /// The licence text shipped inside the app, or nil if the file is missing from the bundle.
    func text(in bundle: Bundle = .main) -> String? {
        let url = bundle.url(forResource: resource, withExtension: "txt")
            ?? bundle.url(forResource: resource, withExtension: "txt", subdirectory: "Licenses")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

/// The notice Google's terms require to accompany the model.
enum GemmaNotice {
    static let sentence = "Gemma is provided under and subject to the Gemma Terms of Use found at gemma.ai/resources/terms"
}

struct LegalScreen: View {
    private var model: ApprovedModel { ModelCatalog.gemma3OneBillion }

    var body: some View {
        SettingsScreen(title: "Legal and licences") {
            SetupCard(title: "This app") {
                LegalRow(label: "Version", value: AppInfo.versionText)
                LegalRow(label: "Privacy policy and terms of use", value: "Not published yet")
            }

            SetupCard(title: "Language model", footer: "The model runs on this iPhone. You may not use it for anything the Prohibited Use Policy forbids, or in breach of the law.") {
                Text(GemmaNotice.sentence).font(.subheadline)
                Link("Gemma Terms of Use", destination: model.license.termsURL)
                Link("Prohibited Use Policy", destination: model.license.usePolicyURL)
            }

            SetupCard(title: "Open-source software", footer: "These packages make on-device intelligence possible. Each licence text is included in full.") {
                ForEach(LicenseNotice.all) { notice in
                    NavigationLink {
                        LicenseTextScreen(notice: notice)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(notice.name).foregroundStyle(.primary)
                                Text(notice.licenseName).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct LegalRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

struct LicenseTextScreen: View {
    let notice: LicenseNotice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let text = notice.text() {
                    Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                } else {
                    InlineMessage(text: "The licence text for \(notice.name) is missing from this build. It is published at \(notice.sourceURL.absoluteString).")
                }
                Link("View the project", destination: notice.sourceURL)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
