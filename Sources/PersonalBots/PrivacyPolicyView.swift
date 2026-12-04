import SwiftUI

struct PrivacyPolicyView: View {
    var body: some View {
        Group {
            if let policy = AppNotices.privacyPolicy {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text(policy).font(.body).textSelection(.enabled)
                            .accessibilityIdentifier("privacy-policy-text")
                        Link("Privacy policy on the web", destination: AppContact.privacyPolicy)
                            .accessibilityIdentifier("privacy-policy-web")
                        Link("Privacy questions or requests", destination: AppContact.emailURL(for: .privacy))
                        Text(AppContact.email).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .accessibilityIdentifier("privacy-policy-scroll")
            } else {
                ContentUnavailableView("Privacy policy unavailable", systemImage: "doc.text",
                    description: Text("The bundled policy could not be loaded. Contact \(AppContact.email) for a copy."))
            }
        }
        .navigationTitle("Privacy policy")
    }
}
