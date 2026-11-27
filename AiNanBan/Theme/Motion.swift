import SwiftUI

/// Shared motion, so every screen change in the app moves the same way: a short slide with a
/// fade for steps, and a quick staggered rise for the things on a screen that has just arrived.
/// Under Reduce Motion everything becomes a plain cross-fade with no travel.
enum Motion {
    /// Drives state changes during a step (progress fill, button labels, back chevron).
    static let step: Animation = .smooth(duration: 0.5)
    /// The old step leaves quickly...
    static let leave: Animation = .easeIn(duration: 0.18)
    /// ...and only then does the new one arrive, so the two never overlap on screen.
    static let enter: Animation = .smooth(duration: 0.45).delay(0.1)
    static let appear: Animation = .smooth(duration: 0.45)
    /// Delay between consecutive items arriving on the same screen.
    static let stagger = 0.06
    /// Head start the old step gets before the new step's items begin to appear.
    static let arrivalDelay = 0.1
    /// How far a step slides while it fades, in points. Short on purpose: the eye follows the fade.
    static let travel: CGFloat = 40
    /// How long a step change blocks further taps, so a double tap cannot skip a step.
    static let settle: Duration = .milliseconds(520)
}

enum StepDirection {
    case forward, backward

    var sign: CGFloat { self == .forward ? 1 : -1 }
}

/// A step enters from the side it is heading towards and the old one leaves the other way,
/// both fading, which reads as moving along a path rather than swapping screens.
struct StepSlide: Transition {
    let direction: StepDirection

    func body(content: Content, phase: TransitionPhase) -> some View {
        let travel = Motion.travel * direction.sign
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(x: phase == .willAppear ? travel : phase == .didDisappear ? -travel : 0)
    }
}

extension AnyTransition {
    /// The step transition for a direction, or a plain fade when the owner prefers less motion.
    ///
    /// The old step always slides out and fades first. The new one either slides in after it, or,
    /// with `entersByStagger`, simply appears because its own items rise in one by one.
    static func step(_ direction: StepDirection, reduceMotion: Bool, entersByStagger: Bool = false) -> AnyTransition {
        if reduceMotion { return .opacity }
        let slide = AnyTransition(StepSlide(direction: direction))
        return .asymmetric(
            insertion: (entersByStagger ? AnyTransition.identity : slide).animation(Motion.enter),
            removal: slide.animation(Motion.leave)
        )
    }
}

/// Changes a step with animation, one frame after the direction is set.
///
/// A leaving view keeps the transition it was last drawn with, so the direction has to reach it
/// before the step changes. Setting both in the same update would make the old step exit the
/// wrong way when going back.
@MainActor
func animatedStepChange(prepare: () -> Void, change: @escaping @MainActor () -> Void) {
    prepare()
    Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(20))
        withAnimation(Motion.step) { change() }
    }
}

/// Fades an item in and lifts it a few points when it first appears. `index` staggers siblings.
private struct StaggeredAppear: ViewModifier {
    let index: Int
    let delay: Double
    let scale: CGFloat
    let enabled: Bool

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if enabled {
            content
                .opacity(shown ? 1 : 0)
                .offset(y: shown || reduceMotion ? 0 : 14)
                .scaleEffect(shown || reduceMotion ? 1 : scale)
                .onAppear {
                    guard !shown else { return }
                    let animation: Animation = reduceMotion
                        ? .easeOut(duration: 0.2)
                        : Motion.appear.delay(delay + Double(index) * Motion.stagger)
                    withAnimation(animation) { shown = true }
                }
        } else {
            content
        }
    }
}

extension View {
    /// Brings this view in with the rest of its screen. Runs once per appearance of the screen,
    /// not on every tab switch, because the state lives as long as the view does.
    func staggeredAppear(_ index: Int, after delay: Double = 0, from scale: CGFloat = 1, enabled: Bool = true) -> some View {
        modifier(StaggeredAppear(index: index, delay: delay, scale: scale, enabled: enabled))
    }
}
