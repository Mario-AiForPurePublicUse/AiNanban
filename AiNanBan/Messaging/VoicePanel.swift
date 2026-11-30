import SwiftUI

/// The voice conversation's controls, in the place of the composer while it is open: the orb shows
/// what the assistant is doing, the words heard so far appear as they come, and mute, interrupt and
/// end are always within reach. The state is always written out as well, never only a colour or motion.
struct VoicePanel: View {
    let voice: VoiceConversation

    var body: some View {
        GlassGroup(spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                switch voice.state {
                case let .failed(failure): failed(failure)
                case let .ended(reason): ended(reason)
                default: active
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .floatingSurface(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .onChange(of: voice.statusText) { _, text in
            AccessibilityNotification.Announcement(text).post()
        }
    }

    // MARK: Active

    private var mood: CompanionOrb.Mood {
        switch voice.state {
        case .listening, .hearing: voice.isMuted ? .resting : .active
        case .speaking: .active
        case .starting, .thinking: .calm
        case .idle, .ended, .failed: .resting
        }
    }

    private var active: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                CompanionOrb(mood: mood, size: 30)
                    .frame(width: 40, height: 40)
                Text(voice.statusText)
                    .font(.headline)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            if !voice.partialTranscript.isEmpty {
                Text(voice.partialTranscript)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .accessibilityLabel("You are saying: \(voice.partialTranscript)")
            }

            HStack(spacing: 10) {
                Button { voice.setMuted(!voice.isMuted) } label: {
                    Image(systemName: voice.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(voice.isMuted ? Theme.danger.opacity(0.18) : Color.primary.opacity(0.08), in: Circle())
                        .foregroundStyle(voice.isMuted ? Theme.danger : Color.primary)
                }
                .accessibilityLabel(voice.isMuted ? "Unmute microphone" : "Mute microphone")

                if voice.state == .speaking || voice.state == .thinking {
                    Button(action: voice.interrupt) {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .accessibilityLabel("Stop the assistant and listen")
                }

                Spacer(minLength: 0)

                Button { voice.end() } label: {
                    Label("End", systemImage: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Theme.danger, in: Capsule())
                }
                .accessibilityLabel("End voice conversation")
            }
        }
    }

    // MARK: Stopped

    private func failed(_ failure: VoiceFailure) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(failure.errorDescription ?? "Voice stopped.", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if failure.isFixedInSettings {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Use text", action: voice.dismiss)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }

    private func ended(_ reason: VoiceEndReason) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(voice.statusText, systemImage: "mic.slash")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Start again", action: voice.begin)
                    .buttonStyle(.borderedProminent)
                Button("Use text", action: voice.dismiss)
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
    }
}
