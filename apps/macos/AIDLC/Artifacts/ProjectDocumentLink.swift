import Foundation

struct ProjectDocumentLink {
    struct Destination: Equatable {
        let path: String
        let anchor: String?
    }

    let path: String
    private let fallback: String?
    private let absolute: Bool
    private let anchor: String?

    init?(_ url: URL) {
        guard let address = URLComponents(url: url, resolvingAgainstBaseURL: false),
              address.scheme == "aidlc-file", let host = address.host, ["project", "absolute"].contains(host),
              address.path.hasPrefix("/"), address.path.count > 1, address.user == nil, address.port == nil else { return nil }
        let options = address.queryItems ?? []
        guard options.count <= 1, options.allSatisfy({ $0.name == "root" }) else { return nil }
        absolute = host == "absolute"
        path = absolute ? address.path : String(address.path.dropFirst())
        fallback = options.first?.value
        anchor = address.fragment.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isWorkspacePath(_ path: String) -> Bool {
        path == "vision.md" || path == "tech-env.md" ||
            ["aidlc-docs/", ".aidlc/", ".aidlc-interface/", "docs/", "code/", "tmp/"].contains(where: path.hasPrefix)
    }

    static func encode(_ url: URL, directory: String, document: String? = nil) -> URL? {
        guard let source = URLComponents(url: url, resolvingAgainstBaseURL: false),
              source.query == nil, source.user == nil, source.port == nil,
              source.scheme == nil || source.scheme?.lowercased() == "file" else { return nil }
        let isFileURL = source.scheme != nil
        guard source.host == nil || (isFileURL && (source.host == "" || source.host == "localhost")) else { return nil }

        var address = URLComponents()
        address.scheme = "aidlc-file"
        address.host = "project"
        address.fragment = source.fragment
        let raw = source.path
        if raw.isEmpty {
            guard !isFileURL, let document, let anchor = source.fragment, !anchor.isEmpty,
                  let normalized = normalize(document) else { return nil }
            address.path = "/" + normalized
        } else if raw.hasPrefix("/") {
            let relative = String(raw.dropFirst())
            guard let normalized = normalize(relative) else { return nil }
            if isFileURL || !isWorkspacePath(relative) {
                address.host = "absolute"
            }
            address.path = "/" + normalized
        } else {
            guard !isFileURL, let normalized = normalize(raw, in: directory) else { return nil }
            address.path = "/" + normalized
            if isWorkspacePath(raw), let rootPath = normalize(raw), rootPath != normalized {
                address.queryItems = [URLQueryItem(name: "root", value: rootPath)]
            }
        }
        return address.url
    }

    var absolutePath: String? { absolute ? path : nil }

    func candidates(under rootPath: String, canonicalAbsolutePath: String?) -> [String] {
        if absolute {
            guard let canonicalAbsolutePath, let relative = Self.relativePath(canonicalAbsolutePath, under: rootPath) else {
                return []
            }
            return [relative]
        }
        return [path, fallback].compactMap { $0 }.filter { Self.normalize($0) == $0 }
    }

    func destination(canonicalPath: String, under rootPath: String) -> Destination? {
        guard let relative = Self.relativePath(canonicalPath, under: rootPath) else { return nil }
        return Destination(path: relative, anchor: anchor)
    }

    private static func relativePath(_ path: String, under rootPath: String) -> String? {
        let prefix = rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        return normalize(relative) == relative ? relative : nil
    }

    private static func normalize(_ path: String, in directory: String = "") -> String? {
        let combined = directory.isEmpty ? path : directory + "/" + path
        guard !path.hasPrefix("/"), combined.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:\0")) == nil else { return nil }
        var components: [Substring] = []
        for part in combined.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !components.isEmpty else { return nil }
                components.removeLast()
            default:
                guard part.lowercased() != ".git" else { return nil }
                components.append(part)
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }
}
