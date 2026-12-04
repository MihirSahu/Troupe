import Foundation

/// A local draft with only the selected reply and text the user enters.
/// It has no access to the account, transcript, credentials, cache, or transport.
struct ContentConcernReport: Equatable {
    enum Category: String, CaseIterable, Identifiable {
        case unsafeAdvice = "Unsafe advice"
        case harassment = "Harassment or hateful content"
        case sexualContent = "Sexual content"
        case privacy = "Privacy concern"
        case other = "Other"

        var id: String { rawValue }
    }

    var selectedReply: String
    var category = Category.other
    var details = ""
    var includeReply = false

    var canReview: Bool {
        !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (includeReply && !selectedReply.isEmpty)
    }

    func text(app: AppInformation) -> String {
        """
        Troupe content concern (format 1)
        App version: \(app.version)
        App build: \(app.build)
        Platform: \(app.platform)
        OS version: \(app.operatingSystem)
        Category: \(category.rawValue)

        Description:
        \(details.trimmingCharacters(in: .whitespacesAndNewlines))

        Selected reply:
        \(includeReply ? selectedReply : "Not included.")

        Prepared locally for the user to review. Nothing is sent automatically.
        """ + "\n"
    }
}
