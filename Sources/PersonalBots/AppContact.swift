import Foundation

enum AppContact {
    static let publisher = "Mihir Sahu"
    static let email = "2002mihir@gmail.com"
    // These URLs have fixed, developer-controlled components. No account,
    // conversation, report, or error data is added to a mail request.
    static let website = URL(string: "https://mihirsahu.sh")!
    static let support = URL(string: "https://mihirsahu.sh/troupe/support")!
    static let privacyPolicy = URL(string: "https://mihirsahu.sh/troupe/privacy")!

    enum Topic {
        case support, privacy, contentConcern

        var subject: String {
            switch self {
            case .support: return "Troupe support"
            case .privacy: return "Troupe privacy"
            case .contentConcern: return "Troupe content concern"
            }
        }
    }

    static func emailURL(for topic: Topic) -> URL {
        var url = URLComponents()
        url.scheme = "mailto"
        url.path = email
        url.queryItems = [URLQueryItem(name: "subject", value: topic.subject)]
        return url.url!
    }
}
