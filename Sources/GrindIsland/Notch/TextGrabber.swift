import AppKit
import SwiftUI
import Vision

/// 擷取文字: pick an area with macOS's own crosshair, read the text in it with Vision (on this Mac, no network) and copy
/// it. The picture is a temporary file, deleted as soon as it has been read.
final class TextGrabber {
    static let shared = TextGrabber()
    private var busy = false
    private static let prefix = "grindisland-text-", suffix = ".png"

    /// At launch: pictures left behind when the app ended while one was being read. Only names this app gives.
    static func removeLeftovers(in folder: URL = FileManager.default.temporaryDirectory) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(prefix) && name.hasSuffix(suffix) && UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count))) != nil {
            unlink(folder.appendingPathComponent(name).path)   // a file or a link itself, never a folder
        }
    }

    func grab() {
        guard !busy else { return }
        busy = true
        // The island closes first, so it is not in the way of the selection.
        withAnimation(Motion.close) { NotchGeometry.all.allObjects.forEach { $0.isExpanded = false } }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(Self.prefix + UUID().uuidString + Self.suffix)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", file.path]   // drag an area (Space: a window); Esc cancels; no shutter sound
            p.terminationHandler = { [weak self] _ in
                defer { try? FileManager.default.removeItem(at: file) }
                // Cancelled: no file, nothing to say.
                guard let image = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    DispatchQueue.main.async { self?.busy = false }
                    return
                }
                let text = Self.recognize(image)
                DispatchQueue.main.async {
                    self?.busy = false
                    if !text.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    NoticeCenter.shared.post(Self.notice(for: text), seconds: 3)
                }
            }
            do { try p.run() } catch { self.busy = false }
        }
    }

    /// The text in `image`, line by line in reading order (blocking: call off the main thread).
    static func recognize(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US", "ja-JP"]
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    static func notice(for text: String) -> IslandNotice {
        guard !text.isEmpty else {
            return IslandNotice(icon: "text.viewfinder", tint: .orange, title: String(localized: "擷取文字"), detail: String(localized: "這個範圍裡沒有找到文字"), trailing: "0")
        }
        let preview = String(text.replacingOccurrences(of: "\n", with: " ").prefix(40))
        return IslandNotice(icon: "text.viewfinder", tint: .flatGreen, title: String(localized: "已複製文字"), detail: preview, trailing: String(localized: "\(text.count) 字"), isPreview: true)
    }
}
