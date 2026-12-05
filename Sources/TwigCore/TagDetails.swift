import Foundation

public struct TagDetails: Sendable {
    public let annotated: Bool
    public let sha: String
    public let target: String
    public let targetType: String
    public let tagger: String
    public let email: String
    public let date: String
    public let message: String

    public static func load(_ tag: TagRef, in directory: URL) async throws -> Self {
        let format = ["refname", "objecttype", "objectname", "object", "type", "taggername",
                      "taggeremail:trim", "taggerdate:iso8601-strict", "contents"].map { "%(" + $0 + ")" }.joined(separator: "%00")
        let out = try await Git.run(["for-each-ref", "--count=1", "--format=" + format, tag.id], in: directory, readOnly: true)
        let fields = out.text.components(separatedBy: "\0")
        guard fields.count == 9, fields[0] == tag.id else {
            throw GitError(command: "for-each-ref", status: 1, output: "This tag is no longer available.")
        }
        let annotated = fields[1] == "tag"
        return Self(annotated: annotated, sha: fields[2], target: annotated ? fields[3] : fields[2],
                    targetType: annotated ? fields[4] : fields[1], tagger: fields[5], email: fields[6],
                    date: fields[7], message: annotated ? fields[8].trimmingCharacters(in: .newlines) : "")
    }
}
