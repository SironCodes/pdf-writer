import Foundation
import UniformTypeIdentifiers

/// Converts a Word document to PDF by running LibreOffice, a free office suite, as a separate
/// program. The app contains no Word reader of its own.
///
/// LibreOffice is started "headless" (with no windows) and told to write a PDF into a
/// temporary folder. Nothing leaves this Mac, and the Word file itself is only read.
enum DocxConverter {
    /// The system's identifier for .docx files.
    static let typeIdentifier = "org.openxmlformats.wordprocessingml.document"

    static func isDocx(_ typeName: String) -> Bool {
        guard let type = UTType(typeName), let docx = UTType(typeIdentifier) else {
            return typeName == typeIdentifier
        }
        return type.conforms(to: docx)
    }

    /// The usual places LibreOffice's command-line program (`soffice`) is installed.
    /// An app started from the Dock does not see the Terminal's search path, so the places are
    /// listed here rather than looked up.
    static var standardLocations: [String] {
        ["/Applications/LibreOffice.app/Contents/MacOS/soffice",
         NSHomeDirectory() + "/Applications/LibreOffice.app/Contents/MacOS/soffice",
         "/opt/homebrew/bin/soffice",
         "/usr/local/bin/soffice"]
    }

    static func findLibreOffice(in locations: [String] = standardLocations) -> URL? {
        locations.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Longest time to wait for LibreOffice, in seconds. Its very first run is slow because it
    /// sets up its settings folder.
    static let timeout: TimeInterval = 180

    /// Converts the file and returns the PDF's bytes. This waits for LibreOffice to finish, so
    /// it must not be called on the main thread while the user is waiting on the interface.
    static func convert(_ source: URL, locations: [String] = standardLocations) throws -> Data {
        guard let soffice = findLibreOffice(in: locations) else {
            throw DocumentError.libreOfficeMissing
        }
        let name = source.lastPathComponent
        let files = FileManager.default

        let workFolder = files.temporaryDirectory
            .appendingPathComponent("PDFWriter-docx-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: workFolder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: workFolder) }

        // LibreOffice refuses to run a second copy against a settings folder that is already in
        // use, for example when the user has LibreOffice open. Giving it a settings folder of
        // its own avoids that, and keeps this app from touching the user's LibreOffice settings.
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first ?? files.temporaryDirectory
        let profile = caches.appendingPathComponent("local.PDFWriter/LibreOfficeProfile", isDirectory: true)
        try? files.createDirectory(at: profile, withIntermediateDirectories: true)

        // Output goes to a file, not a pipe: a full pipe that nobody is reading would stall
        // LibreOffice for ever.
        let logURL = workFolder.appendingPathComponent("log.txt")
        files.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        let process = Process()
        process.executableURL = soffice
        process.arguments = ["-env:UserInstallation=\(profile.absoluteString)",
                             "--headless", "--norestore",
                             "--convert-to", "pdf",
                             "--outdir", workFolder.path,
                             source.path]
        process.standardOutput = log
        process.standardError = log
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            throw DocumentError.conversionFailed(name: name, details: error.localizedDescription)
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw DocumentError.conversionFailed(name: name,
                                                 details: "LibreOffice did not finish within \(Int(timeout)) seconds.")
        }

        // LibreOffice names the result after the source file.
        let expected = workFolder
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("pdf")
        let produced = files.fileExists(atPath: expected.path)
            ? expected
            : (try? files.contentsOfDirectory(at: workFolder, includingPropertiesForKeys: nil))?
                .first { $0.pathExtension.lowercased() == "pdf" }

        guard let pdfURL = produced, let data = try? Data(contentsOf: pdfURL), !data.isEmpty else {
            let output = (try? String(contentsOf: logURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let details = output.isEmpty
                ? "LibreOffice produced no PDF (exit code \(process.terminationStatus))."
                : String(output.suffix(600))
            throw DocumentError.conversionFailed(name: name, details: details)
        }
        return data
    }
}
