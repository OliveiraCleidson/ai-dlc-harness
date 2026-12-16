import Foundation

extension ProjectDocumentLink {
    func resolve(in projectPath: String) -> Destination? {
        let root = URL(fileURLWithPath: projectPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let canonicalAbsolutePath = absolutePath.map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path
        }
        for candidate in candidates(under: root.path, canonicalAbsolutePath: canonicalAbsolutePath) {
            let file = root.appendingPathComponent(candidate).resolvingSymlinksInPath()
            guard let destination = destination(canonicalPath: file.path, under: root.path) else { return nil }
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return destination
            }
        }
        return nil
    }
}
