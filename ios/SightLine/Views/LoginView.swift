//
//  LoginView.swift
//  SightLine
//  For iOS: the sign-in / create-account screen
//
//  Sign-in / sign-up screen (Supabase email + password). Shown by AppRootView
//  whenever nobody is signed in. "Create one" switches to making a new
//  account. Works in light and dark mode; the button in the top corner switches.
//

import SwiftUI

/// Shows the sign-in screen or the app, and applies the light/dark setting.
struct AppRootView: View {
    @Environment(AuthSession.self) private var auth
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system

    var body: some View {
        Group {
            if auth.isSignedIn {
                ContentView()
            } else {
                LoginView()
            }
        }
        .animation(.default, value: auth.isSignedIn)
        .onAppear { appearance.apply() }
        .onChange(of: appearance) { appearance.apply() }
    }
}

struct LoginView: View {
    @Environment(AuthSession.self) private var auth

    @State private var mode: Mode = .signIn
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var showPassword = false
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    /// Green note, e.g. "check your email" after signing up.
    @State private var infoMessage: String?
    @State private var signedIn = false
    @FocusState private var focus: Field?

    private enum Mode { case signIn, signUp }
    private enum Field { case email, password, confirm }

    /// Supabase's default minimum.
    private static let minPasswordLength = 6

    var body: some View {
        ZStack {
            LoginBackground()

            ScrollView {
                VStack(spacing: 28) {
                    brand
                    card
                    modeSwitch
                }
                .padding(.horizontal, 24)
                .padding(.top, 72)
                .padding(.bottom, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                AppearancePicker(inline: true)
            } label: {
                AppearanceIcon()
            }
            .padding(.trailing, 20)
            .padding(.top, 8)
        }
        .sensoryFeedback(.error, trigger: errorMessage) { _, new in new != nil }
        .sensoryFeedback(.success, trigger: signedIn)
    }

    // MARK: - Pieces

    private var brand: some View {
        VStack(spacing: 14) {
            Image(systemName: "eyeglasses")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(.white.opacity(0.35), lineWidth: 1)
                }
            VStack(spacing: 6) {
                Text("SightLine")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                Text("Your day, in 60 seconds.")
                    .font(.headline)
                    .opacity(0.85)
            }
            .foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(mode == .signIn ? "Welcome back" : "Create your account")
                    .font(.title2.bold())
                Text(mode == .signIn
                     ? "Sign in to upload footage and watch your recaps."
                     : "Use your email and pick a password.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)

            InputRow(systemImage: "envelope", isFocused: focus == .email) {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .password }
            }

            InputRow(systemImage: "lock", isFocused: focus == .password) {
                Group {
                    if showPassword {
                        TextField("Password", text: $password)
                    } else {
                        SecureField("Password", text: $password)
                    }
                }
                .textContentType(mode == .signIn ? .password : .newPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(mode == .signIn ? .go : .next)
                .focused($focus, equals: .password)
                .onSubmit {
                    if mode == .signIn { Task { await submit() } } else { focus = .confirm }
                }

                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
            }

            if mode == .signUp {
                InputRow(systemImage: "lock.rotation", isFocused: focus == .confirm) {
                    Group {
                        if showPassword {
                            TextField("Confirm password", text: $confirmPassword)
                        } else {
                            SecureField("Confirm password", text: $confirmPassword)
                        }
                    }
                    .textContentType(.newPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .confirm)
                    .onSubmit { Task { await submit() } }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))

                if let hint = passwordHint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }

            if let infoMessage {
                Label(infoMessage, systemImage: "envelope.badge.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Button {
                Task { await submit() }
            } label: {
                HStack(spacing: 8) {
                    if isSigningIn { ProgressView().tint(.white) }
                    Text(buttonTitle)
                        .font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(
                    LinearGradient(colors: [.indigo, .purple, .pink],
                                   startPoint: .leading, endPoint: .trailing),
                    in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .opacity(canSubmit || isSigningIn ? 1 : 0.45)
            .disabled(!canSubmit)
            .padding(.top, 4)

            #if DEBUG
            if mode == .signIn, let testUser = DevAuth.testUser {
                Button {
                    email = testUser.email
                    password = testUser.password
                    Task { await submit() }
                } label: {
                    Label("Use test user from Secrets.xcconfig", systemImage: "ladybug")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
                .disabled(isSigningIn)
            }
            #endif
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.18), radius: 30, y: 14)
        .animation(.snappy, value: errorMessage)
        .animation(.snappy, value: infoMessage)
        .animation(.snappy, value: mode)
    }

    /// "No account yet? Create one" / "Already have an account? Sign in".
    private var modeSwitch: some View {
        HStack(spacing: 4) {
            Text(mode == .signIn ? "No account yet?" : "Already have an account?")
                .foregroundStyle(.white.opacity(0.85))
            Button(mode == .signIn ? "Create one" : "Sign in") {
                withAnimation(.snappy) {
                    mode = mode == .signIn ? .signUp : .signIn
                    errorMessage = nil
                    infoMessage = nil
                    confirmPassword = ""
                }
            }
            .fontWeight(.semibold)
            .foregroundStyle(.white)
            .disabled(isSigningIn)
        }
        .font(.footnote)
    }

    private var buttonTitle: String {
        switch (mode, isSigningIn) {
        case (.signIn, false): return "Sign in"
        case (.signIn, true): return "Signing in…"
        case (.signUp, false): return "Create account"
        case (.signUp, true): return "Creating account…"
        }
    }

    /// Shown under the sign-up fields until the password is acceptable.
    private var passwordHint: String? {
        if password.count < Self.minPasswordLength {
            return "Use at least \(Self.minPasswordLength) characters."
        }
        if !confirmPassword.isEmpty && confirmPassword != password {
            return "The passwords don't match yet."
        }
        return nil
    }

    private var canSubmit: Bool {
        guard !isSigningIn, email.contains("@"), !password.isEmpty else { return false }
        if mode == .signUp {
            return password.count >= Self.minPasswordLength && confirmPassword == password
        }
        return true
    }

    // MARK: - Sign in

    private func submit() async {
        guard canSubmit else { return }
        isSigningIn = true
        errorMessage = nil
        infoMessage = nil
        focus = nil
        do {
            switch mode {
            case .signIn:
                try await auth.signIn(email: email, password: password)
                signedIn = true  // AppRootView switches to the app on its own.
            case .signUp:
                switch try await auth.signUp(email: email, password: password) {
                case .signedIn:
                    signedIn = true
                case .confirmEmail:
                    // Back to sign-in with the email filled in, for after
                    // they've clicked the link.
                    mode = .signIn
                    password = ""
                    confirmPassword = ""
                    infoMessage = "Check \(email) for a confirmation link, then sign in here."
                }
            }
        } catch APIError.badStatus(let code, let message) where (400...429).contains(code) {
            errorMessage = Self.friendly(message)
        } catch {
            errorMessage = error.localizedDescription
        }
        isSigningIn = false
    }

    /// Supabase Auth's messages, reworded where they're unclear.
    private static func friendly(_ message: String) -> String {
        switch message {
        case "Invalid login credentials":
            return "That email and password don't match."
        case "Email not confirmed":
            return "Confirm your email first: open the link Supabase sent you, then sign in."
        case "User already registered":
            return "There's already an account with that email. Sign in instead."
        case "Signups not allowed for this instance":
            return "Sign-ups are turned off for this project. Ask your team to add you."
        default:
            if message.localizedCaseInsensitiveContains("rate limit") {
                return "Too many attempts right now. Wait a few minutes and try again."
            }
            return message
        }
    }
}

// MARK: - Building blocks

/// Icon + field on a rounded fill, with an accent ring while focused.
private struct InputRow<Content: View>: View {
    let systemImage: String
    let isFocused: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(isFocused ? Color.accentColor : .secondary)
                .frame(width: 20)
            content
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isFocused ? Color.accentColor : .clear, lineWidth: 1.5)
        }
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

/// Shrinks a little while pressed.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Sun / moon / half circle for the current appearance, on a frosted circle.
private struct AppearanceIcon: View {
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system

    var body: some View {
        Image(systemName: appearance.systemImage)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.18), in: Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.3), lineWidth: 1) }
            .accessibilityLabel("Appearance: \(appearance.title)")
    }
}

/// Slowly drifting mesh gradient: bright in light mode, deep in dark mode.
/// Holds still when Reduce Motion is on.
private struct LoginBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let dx = reduceMotion ? 0 : Float(sin(t * 0.35)) * 0.15
                    let dy = reduceMotion ? 0 : Float(cos(t * 0.28)) * 0.12
                    MeshGradient(
                        width: 3, height: 3,
                        points: [
                            [0, 0], [0.5, 0], [1, 0],
                            [0, 0.5], [0.5 + dx, 0.5 + dy], [1, 0.5],
                            [0, 1], [0.5, 1], [1, 1],
                        ],
                        colors: colors)
                }
            } else {
                // iOS 17 has no MeshGradient: a still gradient of the same colors.
                LinearGradient(colors: [colors[0], colors[4], colors[8]],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
    }

    private var colors: [Color] { colorScheme == .dark ? Self.dark : Self.light }

    private static let light: [Color] = [
        .indigo, .purple, Color(red: 0.93, green: 0.35, blue: 0.75),
        Color(red: 0.45, green: 0.4, blue: 0.98), Color(red: 0.72, green: 0.42, blue: 0.95), .pink,
        .purple, Color(red: 0.95, green: 0.45, blue: 0.6), Color(red: 1.0, green: 0.55, blue: 0.45),
    ]

    private static let dark: [Color] = [
        Color(red: 0.04, green: 0.03, blue: 0.12), Color(red: 0.12, green: 0.06, blue: 0.3), Color(red: 0.2, green: 0.04, blue: 0.22),
        Color(red: 0.1, green: 0.07, blue: 0.32), Color(red: 0.32, green: 0.12, blue: 0.5), Color(red: 0.35, green: 0.06, blue: 0.3),
        Color(red: 0.03, green: 0.02, blue: 0.1), Color(red: 0.16, green: 0.05, blue: 0.26), Color(red: 0.06, green: 0.03, blue: 0.14),
    ]
}

#Preview("Light") {
    LoginView()
        .environment(AuthSession.shared)
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    LoginView()
        .environment(AuthSession.shared)
        .preferredColorScheme(.dark)
}
