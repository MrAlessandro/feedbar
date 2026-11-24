import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// OPML subscription lists, declared in Info.plist (`UTImportedTypeDeclarations`).
    static let opml = UTType(importedAs: "org.opml.opml", conformingTo: .xml)
}

/// The subscription list handed to the save panel by `fileExporter`.
struct OPMLDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.opml]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
