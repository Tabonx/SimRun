// DocTest: a document app, for the document browser (docs/docpicker.md). SwiftUI's DocumentGroup, or with BROWSER=uikit
// a UIDocumentBrowserViewController.
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let note = UTType(exportedAs: "com.tabonx.skyroom.doctest.note", conformingTo: .plainText)
}

struct Note: FileDocument {
    static let readableContentTypes = [UTType.note]
    var text = "new note"

    init() {}

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct GroupApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: Note()) { file in
            TextEditor(text: file.$document.text).accessibilityIdentifier("Text")
        }
    }
}

// Opens as Xcode's document app template does: presented by the browser, with its transition controller.
final class NoteController: UIViewController {
    var transition: UIDocumentBrowserTransitionController?

    init(url: URL, browser: UIDocumentBrowserViewController) {
        super.init(nibName: nil, bundle: nil)
        transition = browser.transitionController(forDocumentAt: url)
        transition?.targetView = view
        transitioningDelegate = self
        modalPresentationStyle = .fullScreen
        view.backgroundColor = .systemBackground
        let close = UIButton(configuration: .filled(), primaryAction: UIAction(title: "Close \(url.lastPathComponent)") { [unowned self] _ in dismiss(animated: true) })
        close.frame = CGRect(x: 60, y: 300, width: 280, height: 50)
        view.addSubview(close)
    }

    required init?(coder: NSCoder) {
        fatalError()
    }
}

extension NoteController: UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        transition
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        transition
    }
}

struct Browser: UIViewControllerRepresentable {
    @Binding var status: String

    final class Delegate: NSObject, UIDocumentBrowserViewControllerDelegate {
        @Binding var status: String

        init(status: Binding<String>) {
            _status = status
        }

        func documentBrowser(_ browser: UIDocumentBrowserViewController, didRequestDocumentCreationWithHandler handler: @escaping (URL?, UIDocumentBrowserViewController.ImportMode) -> Void) {
            let new = FileManager.default.temporaryDirectory.appending(path: "Untitled.note")
            if !FileManager.default.fileExists(atPath: new.path) {
                try? Data("made".utf8).write(to: new)
            }
            handler(new, .move)
        }

        func documentBrowser(_ browser: UIDocumentBrowserViewController, didImportDocumentAt source: URL, toDestinationURL url: URL) {
            status = "created \(url.lastPathComponent)"
        }

        func documentBrowser(_ browser: UIDocumentBrowserViewController, didPickDocumentsAt urls: [URL]) {
            status = "picked \(urls.map(\.lastPathComponent).joined(separator: ", "))"
            browser.renameDocument(at: urls[0], proposedName: "Renamed") { url, error in
                self.status += ", now \(url?.lastPathComponent ?? "\(error!)")"
                if let url {
                    browser.present(NoteController(url: url, browser: browser), animated: true)
                }
            }
        }
    }

    func makeCoordinator() -> Delegate {
        Delegate(status: $status)
    }

    func makeUIViewController(context: Context) -> UIDocumentBrowserViewController {
        let browser = UIDocumentBrowserViewController(forOpening: [.note])
        browser.delegate = context.coordinator
        return browser
    }

    func updateUIViewController(_ browser: UIDocumentBrowserViewController, context: Context) {}
}

struct BrowserApp: App {
    @State private var status = "nothing yet"

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(status).accessibilityIdentifier("Status")
                Browser(status: $status)
            }
        }
    }
}

@main
enum Main {
    static func main() {
        let documents = URL.documentsDirectory
        try? FileManager.default.createDirectory(at: documents.appending(path: "Folder"), withIntermediateDirectories: true)
        try? Data("an old note".utf8).write(to: documents.appending(path: "Folder/Old.note"))
        try? Data().write(to: documents.appending(path: "photo.png"))
        if ProcessInfo.processInfo.environment["BROWSER"] == "uikit" {
            BrowserApp.main()
        } else {
            GroupApp.main()
        }
    }
}
