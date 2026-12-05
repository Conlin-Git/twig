import Foundation

public enum HostingService: String, CaseIterable, Codable, Sendable {
    case github = "GitHub", githubEnterprise = "GitHub Enterprise", gitlab = "GitLab", gitlabServer = "GitLab Server"
    case bitbucket = "Bitbucket", bitbucketServer = "Bitbucket Server", gitea = "Gitea"
    public var defaultHost: String {
        switch self {
        case .github: "github.com"
        case .gitlab: "gitlab.com"
        case .bitbucket: "bitbucket.org"
        default: ""
        }
    }
}

public struct HostingAccount: Codable, Identifiable, Equatable, Sendable {
    public let host: String
    public let username: String
    public let service: HostingService
    public var id: String { host }
    public init?(host: String, username: String, service: HostingService) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !user.isEmpty, !user.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              host.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:").contains($0) }),
              let url = URLComponents(string: "https://" + host), let name = url.host, !name.isEmpty,
              name == host || url.port.map({ name + ":" + String($0) == host }) == true else { return nil }
        self.host = host
        self.username = user
        self.service = service
    }
    public static let defaultsKey = "Twig.hostingAccounts"
    public static var saved: [Self] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    public static func save(_ accounts: [Self]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(accounts), forKey: defaultsKey)
    }
    static func gitConfiguration(for accounts: [Self]) -> [String] {
        accounts.flatMap { account in
            let key = "credential.https://" + account.host
            return ["-c", key + ".username=" + account.username, "-c", key + ".helper=", "-c", key + ".helper=osxkeychain"]
        }
    }
    public func updateKeychain(password: String?, in directory: URL) async throws {
        var input = "protocol=https\nhost=\(host)\nusername=\(username)\n"
        if let password {
            guard !password.isEmpty, !password.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw CocoaError(.coderInvalidValue)
            }
            input += "password=" + password + "\n"
        }
        try await Git.run(["credential-osxkeychain", password == nil ? "erase" : "store"], in: directory, input: input + "\n")
    }
}
