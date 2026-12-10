import SwiftUI

struct ReLiveLoginView: View {
    @ObservedObject var auth: ReLiveAuthManager
    @State private var email = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                // Logo
                VStack(spacing: 8) {
                    Text("RE")
                        .font(.system(size: 52, weight: .black))
                        .foregroundColor(.white) +
                    Text("3")
                        .font(.system(size: 52, weight: .black))
                        .foregroundColor(Color(red: 1.0, green: 0.2, blue: 0.2)) +
                    Text("LIVE")
                        .font(.system(size: 52, weight: .black))
                        .foregroundColor(.white)

                    Text("Streamer App")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.gray)
                }
                .padding(.bottom, 48)

                // Form
                VStack(spacing: 16) {
                    TextField("Email / Benutzername", text: $email)
                        .textFieldStyle(ReLiveTextFieldStyle())
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()

                    SecureField("Passwort", text: $password)
                        .textFieldStyle(ReLiveTextFieldStyle())

                    if let error = errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }

                    Button(action: handleLogin) {
                        if isLoading {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                        } else {
                            Text("Einloggen")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(red: 1.0, green: 0.2, blue: 0.2))
                    )
                    .disabled(isLoading || email.isEmpty || password.isEmpty)
                    .opacity((email.isEmpty || password.isEmpty) ? 0.5 : 1.0)
                }
                .padding(.horizontal, 32)

                Spacer()

                Text("buzzershot.reelive.de")
                    .font(.caption2)
                    .foregroundColor(.gray.opacity(0.5))
                    .padding(.bottom, 16)
            }
        }
    }

    private func handleLogin() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                try await auth.login(email: email, password: password)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

struct ReLiveTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .padding(14)
            .background(Color.white.opacity(0.08))
            .cornerRadius(10)
            .foregroundColor(.white)
            .tint(.white)
    }
}
