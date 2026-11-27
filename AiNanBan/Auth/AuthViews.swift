import LocalAuthentication
import SwiftUI

/// Everything shown before there is an active session: welcome, create account, sign in.
struct AuthFlow: View {
    private enum Route { case welcome, create, signIn }

    @State private var route = Route.welcome
    @State private var direction = StepDirection.forward
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func go(_ next: Route, _ direction: StepDirection) {
        animatedStepChange(prepare: { self.direction = direction }) { route = next }
    }

    var body: some View {
        ZStack {
            switch route {
            case .welcome:
                WelcomeView(onCreate: { go(.create, .forward) }, onSignIn: { go(.signIn, .forward) })
                    .transition(.step(direction, reduceMotion: reduceMotion))
            case .create:
                CreateAccountView(onBack: { go(.welcome, .backward) })
                    .transition(.step(direction, reduceMotion: reduceMotion))
            case .signIn:
                SignInView(onBack: { go(.welcome, .backward) })
                    .transition(.step(direction, reduceMotion: reduceMotion))
            }
        }
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    let onCreate: () -> Void
    let onSignIn: () -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(ProfileStore.self) private var profile
    @Environment(AppServices.self) private var services

    @State private var confirmErase = false
    @State private var eraseError: String?

    private var title: String {
        guard auth.hasAccount else { return "Meet your personal secretary." }
        let first = profile.value.firstName
        return first.isEmpty ? "Welcome back." : "Welcome back, \(first)."
    }

    var body: some View {
        PinnedActionScreen {
            VStack(alignment: .leading, spacing: 22) {
                CompanionOrb(mood: .calm, size: 104)
                    .frame(maxWidth: .infinity)
                    .frame(height: 130)

                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    Text("An AI secretary that understands you, handles incoming requests, manages your communications and protects your time.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 16) {
                    FeatureLine(symbol: "person.text.rectangle", title: "Understands you", detail: "Your preferences, people and routines.")
                    FeatureLine(symbol: "bubble.left.and.text.bubble.right", title: "Handles requests", detail: "Knows what to resolve and when to involve you.")
                    FeatureLine(symbol: "tray.full", title: "Manages communications", detail: "Keeps calls, messages and follow-ups in order.")
                    FeatureLine(symbol: "hourglass", title: "Protects your time", detail: "Schedules around what matters to you.")
                }

                Label("Your information stays on this iPhone.", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if let startupError = auth.startupError {
                    InlineMessage(text: startupError)
                }
                if let eraseError {
                    InlineMessage(text: eraseError)
                }
            }
        } actions: {
            if auth.hasAccount {
                Button("Sign in", action: onSignIn)
                    .buttonStyle(PrimaryButtonStyle())
                Button("Create a new account") { confirmErase = true }
                    .buttonStyle(QuietButtonStyle())
            } else {
                Button("Create account", action: onCreate)
                    .buttonStyle(PrimaryButtonStyle())
                Button("I already have an account", action: onSignIn)
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .confirmationDialog(
            "This device already has an account.",
            isPresented: $confirmErase,
            titleVisibility: .visible
        ) {
            Button("Erase it and start over", role: .destructive) {
                do {
                    try services.eraseEverything()
                    onCreate()
                } catch {
                    eraseError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only one account fits on a device. Creating a new one permanently erases the current account and everything I've learned about you.")
        }
    }
}

private struct FeatureLine: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Create account

struct CreateAccountView: View {
    let onBack: () -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(ProfileStore.self) private var profile

    private enum Page { case about, secure }
    private enum Field { case name, email, phone, password }

    @State private var page = Page.about
    @State private var direction = StepDirection.forward
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fullName = ""
    @State private var email = ""
    @State private var phone = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var showIssues = false
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private var aboutIssue: String? {
        if fullName.trimmingCharacters(in: .whitespaces).count < 2 { return "Tell me your full name." }
        if !AuthStore.isValid(email: AuthStore.normalized(email)) { return "That email address doesn't look right." }
        if phone.filter(\.isNumber).count < 7 { return "Enter a phone number with at least 7 digits." }
        return nil
    }

    private func show(_ next: Page, _ direction: StepDirection) {
        animatedStepChange(prepare: { self.direction = direction }) { page = next }
    }

    var body: some View {
        PinnedActionScreen {
            ZStack(alignment: .top) {
                switch page {
                case .about:
                    aboutPage.transition(.step(direction, reduceMotion: reduceMotion))
                case .secure:
                    securePage.transition(.step(direction, reduceMotion: reduceMotion))
                }
            }
        } actions: {
            Group {
                switch page {
                case .about:
                    Button("Continue") {
                        if aboutIssue == nil {
                            error = nil
                            show(.secure, .forward)
                            focus = .password
                        } else {
                            showIssues = true
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    Button("Back", action: onBack).buttonStyle(QuietButtonStyle())
                case .secure:
                    Button(isWorking ? "Creating account…" : "Create account") { create() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isWorking || password.count < AuthStore.minimumPasswordLength)
                    Button("Back") { show(.about, .backward) }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(isWorking)
                }
            }
            .transition(.opacity)
        }
        .animation(Motion.step, value: page)
    }

    private var aboutPage: some View {
        VStack(alignment: .leading, spacing: 24) {
            ConversationalHeader(
                title: "First, who am I working for?",
                subtitle: "I'll use these to set up your account."
            )
            SetupCard {
                FieldBox(title: "Full name") {
                    TextField("Your full name", text: $fullName)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .focused($focus, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focus = .email }
                }
                FieldBox(title: "Email address") {
                    TextField("you@example.com", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focus = .phone }
                }
                FieldBox(title: "Phone number") {
                    TextField("+1 555 0100", text: $phone)
                        .textContentType(.telephoneNumber)
                        .keyboardType(.phonePad)
                        .focused($focus, equals: .phone)
                }
                if showIssues, let aboutIssue {
                    InlineMessage(text: aboutIssue)
                }
            }
        }
    }

    private var securePage: some View {
        VStack(alignment: .leading, spacing: 24) {
            ConversationalHeader(
                title: "Now, let's keep it safe.",
                subtitle: "Choose a password. It stays on this iPhone, stored as a salted hash."
            )
            SetupCard(footer: "At least \(AuthStore.minimumPasswordLength) characters. There is no password recovery, because nothing leaves this device.") {
                FieldBox(title: "Password") {
                    HStack {
                        Group {
                            if showPassword {
                                TextField("Password", text: $password)
                            } else {
                                SecureField("Password", text: $password)
                            }
                        }
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { create() }

                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                    }
                }
                if let error {
                    InlineMessage(text: error)
                }
            }
        }
    }

    private func create() {
        guard !isWorking, password.count >= AuthStore.minimumPasswordLength else { return }
        isWorking = true
        error = nil
        Task {
            do {
                try await auth.createAccount(email: email, password: password)
                profile.value = UserProfile(
                    fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines),
                    email: AuthStore.normalized(email),
                    phone: phone.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - Sign in

struct SignInView: View {
    let onBack: () -> Void

    @Environment(AuthStore.self) private var auth
    @Environment(AppServices.self) private var services

    @State private var email = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var confirmErase = false
    @FocusState private var focusedPassword: Bool

    var body: some View {
        PinnedActionScreen {
            VStack(alignment: .leading, spacing: 24) {
                ConversationalHeader(
                    title: auth.hasAccount ? "Welcome back." : "Sign in",
                    subtitle: auth.hasAccount
                        ? "Enter your password to pick up where we left off."
                        : "There is no account on this device yet."
                )
                SetupCard {
                    FieldBox(title: "Email address") {
                        TextField("you@example.com", text: $email)
                            .textContentType(.username)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .onSubmit { focusedPassword = true }
                    }
                    FieldBox(title: "Password") {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($focusedPassword)
                            .submitLabel(.go)
                            .onSubmit { signIn() }
                    }
                    if let error {
                        InlineMessage(text: error)
                    }
                }
                if auth.hasAccount {
                    Button("Forgot your password?") { confirmErase = true }
                        .buttonStyle(QuietButtonStyle())
                }
            }
        } actions: {
            Button(isWorking ? "Signing in…" : "Sign in") { signIn() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isWorking || email.isEmpty || password.isEmpty || !auth.hasAccount)
            Button("Back", action: onBack).buttonStyle(QuietButtonStyle())
        }
        .onAppear {
            if email.isEmpty { email = auth.accountEmail ?? "" }
        }
        .confirmationDialog(
            "Passwords can't be recovered.",
            isPresented: $confirmErase,
            titleVisibility: .visible
        ) {
            Button("Erase this account and start over", role: .destructive) {
                do {
                    try services.eraseEverything()
                    onBack()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your account lives only on this iPhone. If you've forgotten the password, the only option is to erase the account and everything I've learned about you.")
        }
    }

    private func signIn() {
        guard !isWorking, auth.hasAccount else { return }
        isWorking = true
        error = nil
        Task {
            do {
                try await auth.signIn(email: email, password: password)
            } catch {
                self.error = error.localizedDescription
            }
            isWorking = false
        }
    }
}

// MARK: - Lock

/// Shown on launch when a session exists and Face ID is turned on.
struct LockView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(ProfileStore.self) private var profile
    @Environment(AppServices.self) private var services

    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            CompanionOrb(mood: .calm, size: 120)
                .frame(height: 160)
            VStack(spacing: 8) {
                Text(profile.value.firstName.isEmpty ? "Welcome back." : "Welcome back, \(profile.value.firstName).")
                    .font(.system(.title, design: .serif, weight: .semibold))
                Text("Unlock to continue.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            if let error {
                InlineMessage(text: error).padding(.horizontal, 20)
            }
            Spacer()
            VStack(spacing: 4) {
                Button("Unlock with \(auth.gate.biometryName)") { unlock() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isWorking)
                Button("Sign out") {
                    do { try services.signOut() } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(QuietButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .task { await attemptUnlock() }
    }

    private func unlock() {
        Task { await attemptUnlock() }
    }

    private func attemptUnlock() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await auth.unlock()
            error = nil
        } catch let laError as LAError where laError.code == .userCancel || laError.code == .appCancel || laError.code == .systemCancel {
            error = nil
        } catch {
            self.error = "Unlocking failed: \(error.localizedDescription)"
        }
    }
}
