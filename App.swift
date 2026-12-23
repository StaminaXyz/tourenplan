import SwiftUI
import UIKit
import WebKit
import Vision
import VisionKit
import PhotosUI

@main
struct TourenplanApp: App {
    var body: some Scene {
        WindowGroup { MainView().ignoresSafeArea() }
    }
}

struct MainView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> MainController { MainController() }
    func updateUIViewController(_ controller: MainController, context: Context) {}
}

final class MainController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate,
                            VNDocumentCameraViewControllerDelegate, PHPickerViewControllerDelegate {
    private var web: WKWebView!
    private var store: [String: String] = [:]
    private var pendingID: Int?
    private var picked: [Int: UIImage] = [:]

    private var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("touren.json")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 1, green: 0.478, blue: 0.102, alpha: 1)
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            store = saved
        }
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "app")
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isOpaque = false
        web.backgroundColor = .clear
        view.addSubview(web)
        loadPage()
    }

    private func loadPage() {
        let controller = web.configuration.userContentController
        controller.removeAllUserScripts()
        var json = "{}"
        if let data = try? JSONEncoder().encode(store), let text = String(data: data, encoding: .utf8) { json = text }
        controller.addUserScript(WKUserScript(source: "window.NSTORE=\(json);",
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html") else { return }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadPage() }

    // Links (Navigation, Wetterseiten) öffnen sich außerhalb der App.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme, scheme == "https" || scheme == "http" else { return .allow }
        _ = await UIApplication.shared.open(url)
        return .cancel
    }

    // MARK: Brücke

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let id = body["id"] as? Int, let cmd = body["cmd"] as? String else { return }
        switch cmd {
        case "set":
            guard let arg = body["arg"] as? [String: Any], let key = arg["k"] as? String,
                  let value = arg["v"] as? String else { return reply(id, false, "fehler") }
            store[key] = value
            do {
                try JSONEncoder().encode(store).write(to: storeURL, options: .atomic)
                reply(id, true, "ok")
            } catch { reply(id, false, "speicher") }
        case "copy":
            UIPasteboard.general.string = body["arg"] as? String
            reply(id, true, "ok")
        case "awake":
            UIApplication.shared.isIdleTimerDisabled = (body["arg"] as? Bool) ?? false
            reply(id, true, "ok")
        case "get":
            fetch(id, body["arg"] as? String)
        case "scan":
            guard pendingID == nil else { return reply(id, false, "abgebrochen") }
            guard VNDocumentCameraViewController.isSupported else { return reply(id, false, "kamera") }
            pendingID = id
            let camera = VNDocumentCameraViewController()
            camera.delegate = self
            present(camera, animated: true)
        case "pick":
            guard pendingID == nil else { return reply(id, false, "abgebrochen") }
            pendingID = id
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = 10
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            picker.isModalInPresentation = true
            present(picker, animated: true)
        default:
            reply(id, false, "unbekannt")
        }
    }

    private func reply(_ id: Int, _ ok: Bool, _ value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: [id, ok, value] as [Any]),
              let text = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.__r(...\(text))", completionHandler: nil)
    }

    private func finish(_ ok: Bool, _ value: Any) {
        guard let id = pendingID else { return }
        pendingID = nil
        reply(id, ok, value)
    }

    private func fetch(_ id: Int, _ address: String?) {
        guard let address = address, let url = URL(string: address), url.scheme == "https",
              let host = url.host, host.hasSuffix(".open-meteo.com") else { return reply(id, false, "adresse") }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = data.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                if status == 200, let text = text { self.reply(id, true, text) } else { self.reply(id, false, "netz") }
            }
        }.resume()
    }

    // MARK: Scannen

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
        controller.dismiss(animated: true)
        recognize(images)
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true)
        finish(false, "abgebrochen")
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
        controller.dismiss(animated: true)
        finish(false, "kamera")
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return finish(false, "abgebrochen") }
        picked = [:]
        let group = DispatchGroup()
        for (index, result) in results.enumerated() where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
            group.enter()
            result.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
                let image = object as? UIImage
                DispatchQueue.main.async {
                    self.picked[index] = image
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            let images = self.picked.sorted { $0.key < $1.key }.map { $0.value }
            self.picked = [:]
            // Ein nicht lesbares Foto darf nicht still fehlen.
            if images.count == results.count { self.recognize(images) } else { self.finish(false, "bild") }
        }
    }

    private func recognize(_ images: [UIImage]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let pages = images.map { readText($0) }
            DispatchQueue.main.async {
                if pages.contains(where: { $0 == nil }) { self.finish(false, "bild") }
                else { self.finish(true, pages.map { $0 ?? [] }) }
            }
        }
    }
}

/// Texterkennung auf dem Gerät. Liefert Textstücke mit Position in Pixeln (Ursprung oben links).
func readText(_ image: UIImage) -> [[String: Any]]? {
    let longest = max(image.size.width, image.size.height)
    guard longest > 0 else { return nil }
    let factor = min(1, 4000 / longest)
    let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let cgImage = upright.cgImage else { return nil }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["de-DE"]
    request.usesLanguageCorrection = false
    do { try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request]) } catch { return nil }
    return (request.results ?? []).compactMap { item -> [String: Any]? in
        guard let best = item.topCandidates(1).first else { return nil }
        let box = item.boundingBox
        return ["t": best.string, "c": Double(best.confidence),
                "x": Double(box.minX * size.width), "y": Double((1 - box.maxY) * size.height),
                "w": Double(box.width * size.width), "h": Double(box.height * size.height)]
    }
}
