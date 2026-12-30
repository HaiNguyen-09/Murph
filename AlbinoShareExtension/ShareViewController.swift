import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let appGroupID = "group.com.hainguyen.albino"
    private let queueKey = "pendingSharedURLs"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        handleIncomingItems()
    }

    private func handleIncomingItems() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish()
            return
        }

        let providers = items.compactMap(\.attachments).flatMap { $0 }
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) ||
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }) else {
            finish()
            return
        }

        let typeID = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            ? UTType.url.identifier
            : UTType.plainText.identifier

        provider.loadItem(forTypeIdentifier: typeID, options: nil) { [weak self] item, _ in
            guard let self else { return }
            let foundURL: URL?
            if let url = item as? URL {
                foundURL = url
            } else if let text = item as? String {
                foundURL = self.extractFirstURL(from: text)
            } else {
                foundURL = nil
            }

            DispatchQueue.main.async {
                if let url = foundURL {
                    self.enqueueAndOpen(url: url)
                } else {
                    self.finish()
                }
            }
        }
    }

    private func extractFirstURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url
    }

    private func enqueueAndOpen(url: URL) {
        if let defaults = UserDefaults(suiteName: appGroupID) {
            var list = defaults.stringArray(forKey: queueKey) ?? []
            if !list.contains(url.absoluteString) {
                list.append(url.absoluteString)
                defaults.set(list, forKey: queueKey)
            }
        }

        if let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let schemeURL = URL(string: "albino://download?url=\(encoded)") {
            var responder: UIResponder? = self
            while let current = responder {
                if let application = current as? UIApplication {
                    application.open(schemeURL, options: [:], completionHandler: nil)
                    break
                }
                responder = current.next
            }
        }

        finish()
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
