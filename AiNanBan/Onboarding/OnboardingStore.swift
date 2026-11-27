import Foundation
import Observation

/// The optional groups the owner can finish later from Home or Settings.
enum SetupSection: String, CaseIterable, Identifiable {
    case assistant, aboutYou, connectors, preferences, intelligence

    var id: String { rawValue }

    var title: String {
        switch self {
        case .assistant: "Personalize your assistant"
        case .aboutYou: "Tell me about you"
        case .connectors: "Connect your apps"
        case .preferences: "Secretary preferences"
        case .intelligence: "Install on-device intelligence"
        }
    }

    var symbol: String {
        switch self {
        case .assistant: "person.wave.2"
        case .aboutYou: "person.text.rectangle"
        case .connectors: "link"
        case .preferences: "slider.horizontal.3"
        case .intelligence: "cpu"
        }
    }
}

enum OnboardingStep: Int, Codable, CaseIterable {
    case assistant, aboutYou, connectors, timing, boundaries, intelligence, finish

    var section: SetupSection? {
        switch self {
        case .assistant: .assistant
        case .aboutYou: .aboutYou
        case .connectors: .connectors
        case .timing, .boundaries: .preferences
        case .intelligence: .intelligence
        case .finish: nil
        }
    }
}

struct OnboardingProgress: Codable, Equatable {
    var step: OnboardingStep = .assistant
    var isComplete = false
    /// Steps the owner chose to skip and has not completed since.
    var skipped: Set<OnboardingStep> = []
}

/// Where the owner is in first-launch setup. Persisted, so a restart resumes at the same step.
@MainActor @Observable
final class OnboardingStore {
    private let persisted = PersistedValue<OnboardingProgress>(
        fileName: "onboarding.json", defaultValue: OnboardingProgress()
    )

    var step: OnboardingStep { persisted.value.step }
    var isComplete: Bool { persisted.value.isComplete }
    var canGoBack: Bool { step.rawValue > 0 }
    var isLastStep: Bool { step == .finish }

    /// Sections with at least one skipped step, in setup order.
    var incompleteSections: [SetupSection] {
        SetupSection.allCases.filter { section in
            persisted.value.skipped.contains { $0.section == section }
        }
    }

    func advance(skipping: Bool) {
        let current = persisted.value.step
        if skipping {
            persisted.value.skipped.insert(current)
        } else {
            persisted.value.skipped.remove(current)
        }
        if let next = OnboardingStep(rawValue: current.rawValue + 1) {
            persisted.value.step = next
        }
    }

    func back() {
        guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        persisted.value.step = previous
    }

    func finish() {
        persisted.value.isComplete = true
    }

    /// Marks every step of a section done, from the "finish setting up" prompts on Home.
    func complete(_ section: SetupSection) {
        persisted.value.skipped = persisted.value.skipped.filter { $0.section != section }
    }

    func erase() throws {
        try persisted.erase()
    }
}
