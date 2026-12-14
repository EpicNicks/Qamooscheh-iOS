import SwiftUI
import QDesign
#if canImport(UIKit)
import UIKit
#endif

/// Shared chrome for the login and register screens (Android AuthLayout, Brand, Notice, FooterLink).
struct AuthLayout<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private var palette: AppPalette { colorScheme == .dark ? .dark : .light }

    var body: some View {
        ZStack {
            Color(argb: palette.bg).ignoresSafeArea()
            ScrollView {
                VStack(spacing: Spacing.standard.s3) {
                    Text("ParsLing")
                        .font(.largeTitle.weight(.bold))
                        .foregroundColor(Color(argb: palette.primary))
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    content
                }
                .padding(Spacing.standard.s3)
                .background(
                    RoundedRectangle(cornerRadius: Radii.standard.lg)
                        .fill(Color(argb: palette.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radii.standard.lg)
                        .stroke(Color(argb: palette.border), lineWidth: 1)
                )
                .frame(maxWidth: 420)
                .padding(Spacing.standard.s3)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct AuthNotice: View {
    let message: String
    let background: UInt32
    let foreground: UInt32

    var body: some View {
        Text(message)
            .font(.subheadline)
            .foregroundColor(Color(argb: foreground))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.standard.s3)
            .background(
                RoundedRectangle(cornerRadius: Radii.standard.sm).fill(Color(argb: background))
            )
            .accessibilityElement(children: .combine)
    }
}

struct AuthErrorBanner: View {
    let message: String
    let palette: AppPalette

    var body: some View {
        Text(message)
            .font(.subheadline)
            .foregroundColor(Color(argb: palette.danger))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.standard.s3)
            .background(
                RoundedRectangle(cornerRadius: Radii.standard.sm).fill(Color(argb: palette.dangerBg))
            )
            .accessibilityLabel("Error: \(message)")
    }
}

struct AuthFieldBox<Field: View>: View {
    let label: String
    let palette: AppPalette
    private let field: Field

    init(label: String, palette: AppPalette, @ViewBuilder field: () -> Field) {
        self.label = label
        self.palette = palette
        self.field = field()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.standard.s1) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundColor(Color(argb: palette.textMuted))
            field
                .foregroundColor(Color(argb: palette.text))
                .padding(Spacing.standard.s2 + Spacing.standard.s1)
                .background(
                    RoundedRectangle(cornerRadius: Radii.standard.sm).fill(Color(argb: palette.bg))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radii.standard.sm)
                        .stroke(Color(argb: palette.border), lineWidth: 1)
                )
        }
    }
}

struct AuthPrimaryButton: View {
    let title: String
    let palette: AppPalette
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundColor(Color(argb: palette.primaryContrast))
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.standard.s3 - Spacing.standard.s1)
                .background(
                    RoundedRectangle(cornerRadius: Radii.standard.md).fill(Color(argb: palette.primary))
                )
                .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct AuthFooterLink: View {
    let prompt: String
    let action: String
    let palette: AppPalette
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: Spacing.standard.s1) {
            Text(prompt)
                .font(.subheadline)
                .foregroundColor(Color(argb: palette.textMuted))
            Button(action: onTap) {
                Text(action)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(Color(argb: palette.current))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Which AutoFill role a field has. iOS-only modifiers live here so `swift test` on macOS still compiles.
enum AuthFieldRole {
    case email
    case password
    case newPassword
}

struct AuthFieldTraits: ViewModifier {
    let role: AuthFieldRole

    func body(content: Content) -> some View {
        #if os(iOS)
        switch role {
        case .email:
            content
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
        case .password:
            content.textContentType(.password)
        case .newPassword:
            content.textContentType(.newPassword)
        }
        #else
        content
        #endif
    }
}

extension View {
    func authField(_ role: AuthFieldRole) -> some View {
        modifier(AuthFieldTraits(role: role))
    }
}

/// "or" divider and Continue with Google (Android GoogleSection). Colours follow Google's sign-in branding
/// (light: white fill, #747775 stroke, #1F1F1F text; dark: #131314 fill, #8E918F stroke, #E3E3E3 text).
struct AuthGoogleSection: View {
    let palette: AppPalette
    private var dark: Bool { palette.isDark }
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: Spacing.standard.s3) {
            HStack(spacing: Spacing.standard.s2) {
                Rectangle().fill(Color(argb: palette.border)).frame(height: 1)
                Text("or")
                    .font(.footnote)
                    .foregroundColor(Color(argb: palette.textMuted))
                Rectangle().fill(Color(argb: palette.border)).frame(height: 1)
            }
            .accessibilityHidden(true)
            Button(action: action) {
                HStack(spacing: Spacing.standard.s2 + Spacing.standard.s1) {
                    GoogleMark()
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                    Text("Continue with Google")
                        .font(.headline)
                        .foregroundColor(Color(argb: dark ? 0xFFE3E3E3 : 0xFF1F1F1F))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.standard.s3 - Spacing.standard.s1)
                .background(
                    RoundedRectangle(cornerRadius: Radii.standard.md)
                        .fill(Color(argb: dark ? 0xFF131314 : 0xFFFFFFFF))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radii.standard.md)
                        .stroke(Color(argb: dark ? 0xFF8E918F : 0xFF747775), lineWidth: 1)
                )
                .opacity(enabled ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel("Continue with Google")
        }
    }
}

/// Google's G mark, as shipped in the GoogleSignIn-iOS SDK resources (google.png @1x/@2x/@3x).
struct GoogleMark: View {
    var body: some View {
        #if canImport(UIKit)
        if let image = UIImage(named: "google-g", in: .module, compatibleWith: nil) {
            Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Color.clear
        }
        #else
        Color.clear
        #endif
    }
}
