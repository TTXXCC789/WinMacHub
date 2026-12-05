import AppKit
import CoreImage
import CryptoKit
import Darwin
import Foundation
import WebKit

let kBundleId = "com.local.winmachub"
let kHome = NSHomeDirectory()
let kLocalConfigPath = "\(kHome)/.local/share/win-mac-clipsync/config.json"

func loadLocalConfigValue(_ key: String, env: String) -> String {
    if let data = try? Data(contentsOf: URL(fileURLWithPath: kLocalConfigPath)),
       let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let val = dict[key] as? String, !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return val.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let envVal = ProcessInfo.processInfo.environment[env],
       !envVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return envVal.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return ""
}

let kWinDeviceId = loadLocalConfigValue("win_device_id", env: "WINMACHUB_WIN_DEVICE_ID")
let kMcpAuthKey = loadLocalConfigValue("mcp_auth_key", env: "WINMACHUB_MCP_AUTH_KEY")
let kClipSyncDir = "\(kHome)/.local/share/win-mac-clipsync"
let kSyncFilesDir = "\(kHome)/.local/share/win-mac-files"
let kLanTokenPath = "\(kClipSyncDir)/lan_token.txt"
let kHistoryJsonPath = "\(kClipSyncDir)/history.json"
let kHistoryImgsDir = "\(kClipSyncDir)/history_imgs"
let kLogPath = "\(kClipSyncDir)/winmachub.log"
let kSshConfigPath = "\(kHome)/.ssh/config"
let kMcpConfigPath = "\(kHome)/.gemini/config/mcp_config.json"
let kSyncthingConfigPath = "\(kHome)/Library/Application Support/Syncthing/config.xml"
let kUsbSessionPath = "\(kClipSyncDir)/usb_session.json"
let kRescueSessionPath = "\(kClipSyncDir)/rescue_session.json"
let kUsbExePath = "\(kSyncFilesDir)/WinMac_USB_Connect.exe"
let kRescueExePath = "\(kSyncFilesDir)/WinMac_USB_Rescue.exe"

func logHub(_ msg: String) {
    let df = ISO8601DateFormatter()
    let line = "[\(df.string(from: Date()))] \(msg)\n"
    guard let data = line.data(using: .utf8) else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: kLogPath) {
        fm.createFile(atPath: kLogPath, contents: data)
    } else if let fh = FileHandle(forWritingAtPath: kLogPath) {
        fh.seekToEndOfFile()
        fh.write(data)
        try? fh.close()
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000.0)
}

func makeNoProxySession(timeout: TimeInterval = 5.0) -> URLSession {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.connectionProxyDictionary = [:]
    cfg.timeoutIntervalForRequest = timeout
    cfg.timeoutIntervalForResource = timeout + 5.0
    return URLSession(configuration: cfg)
}

struct RemoteClipPayload: Codable {
    let origin: String?
    let ts: Int64?
    let kind: String?
    let sha256: String?
    let text: String?
    let file: String?
}

struct HistoryItem: Codable {
    let id: String
    let origin: String
    let ts: Int64
    let kind: String
    let sha256: String
    let text: String?
    let imageFile: String?
    let byteCount: Int
    var pinned: Bool
}

struct HubStatus: Codable {
    var macIp: String = ""
    var winIp: String = ""
    var syncthingConnected: Bool = false
    var syncthingLocal: Bool = false
    var syncthingAddr: String = ""
    var folderState: String = ""
    var clipDaemonRunning: Bool = false
    var mcpReachable: Bool = false
    var sshReachable: Bool = false
    var lanServerRunning: Bool = false
    var phoneUrl: String = ""
    var phoneQrDataUrl: String = ""
    var apkUrl: String = ""
    var apkQrDataUrl: String = ""
    var usbLinkUp: Bool = false
    var usbIfName: String = ""
    var usbMacIp: String = ""
    var usbConnected: Bool = false
    var usbTargetIp: String = ""
    var usbHost: String = ""
    var usbUser: String = ""
    var usbIsAdmin: Bool = false
    var usbVia: String = ""
    var usbDownloadUrl: String = ""
}

struct SyncFileInfo: Codable {
    let name: String
    let size: Int64
    let mtimeMs: Int64
    let isDir: Bool
}

class DropWebView: WKWebView {
    var onDropFiles: (([URL]) -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasFileUrls(sender) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasFileUrls(sender) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onDropFiles?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    private func hasFileUrls(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        return (pb.types ?? []).contains(.fileURL)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var webView: DropWebView!
    var statusItem: NSStatusItem!
    var statusMenu: NSMenu!

    var history: [HistoryItem] = []
    var thumbCache: [String: String] = [:]
    var lastChangeCount: Int = 0
    var lastWinTs: Int64 = 0
    var lastMacTs: Int64 = 0
    var lastPhoneTs: Int64 = 0
    var cachedQrUrl: String = ""
    var cachedQrDataUrl: String = ""
    var lastStatus = HubStatus()
    var lastFiles: [SyncFileInfo] = []
    var pollTick: Int = 0
    var uiReady = false
    var needsUiPush = false
    var statusBusy = false
    var wasWinConnected = false
    var lastConnectedWinIp = ""
    var consecutiveMcpFailures = 0
    var lastFeedbackTime: Date = .distantPast
    var hudPanel: NSPanel?
    var hudDismissWorkItem: DispatchWorkItem?
    var wasUsbLinkUp: Bool = false
    var usbIp: String = ""
    var usbPin: String = ""
    var usbHost: String = ""
    var usbUser: String = ""
    var usbIsAdmin: Bool = false
    var usbVia: String = ""

    let netQueue = DispatchQueue(label: "com.local.winmachub.net", qos: .userInitiated)
    let session = makeNoProxySession(timeout: 5.0)
    let snapSession = makeNoProxySession(timeout: 20.0)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: kClipSyncDir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: kHistoryImgsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: kSyncFilesDir, withIntermediateDirectories: true)

        logHub("WinMacHub launching...")
        setupMainMenu()
        setupStatusItem()
        setupWindow()
        loadAndSeedHistory()

        lastChangeCount = NSPasteboard.general.changeCount
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.onPollTick()
        }

        refreshStatusAsync()
        showMainWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window.orderOut(nil)
        return false
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "打开 WinMac Hub", action: #selector(menuShowWindow), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏窗口", action: #selector(menuHideWindow), keyEquivalent: "w")
        appMenu.addItem(withTitle: "退出 WinMacHub", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarIcon(connected: false)
        if let btn = statusItem.button {
            btn.target = self
            btn.action = #selector(statusBarClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        statusMenu = NSMenu()
        statusMenu.addItem(withTitle: "打开 WinMac Hub 面板", action: #selector(menuShowWindow), keyEquivalent: "")
        statusMenu.addItem(withTitle: "打开 WinMacSync 文件夹", action: #selector(menuOpenSyncFolder), keyEquivalent: "")
        statusMenu.addItem(withTitle: "打开 LocalSend 快传", action: #selector(menuOpenLocalSend), keyEquivalent: "")
        statusMenu.addItem(.separator())
        statusMenu.addItem(withTitle: "退出 WinMacHub", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    private func updateStatusBarIcon(connected: Bool) {
        guard let btn = statusItem?.button else { return }
        let attr = NSMutableAttributedString(string: "⇄ Win ")
        let dotColor: NSColor = connected ? NSColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1.0) : NSColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
        attr.append(NSAttributedString(string: "●", attributes: [.foregroundColor: dotColor, .font: NSFont.systemFont(ofSize: 10)]))
        btn.attributedTitle = attr
    }

    @objc private func statusBarClicked(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            statusItem.menu = statusMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            if window.isVisible && NSApp.isActive {
                window.orderOut(nil)
            } else {
                showMainWindow()
            }
        }
    }

    @objc private func menuShowWindow() { showMainWindow() }
    @objc private func menuHideWindow() { window.orderOut(nil) }
    @objc private func menuOpenSyncFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: kSyncFilesDir, isDirectory: true))
    }
    @objc private func menuOpenLocalSend() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/LocalSend.app"))
    }

    private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func setupWindow() {
        let rect = NSRect(x: 0, y: 0, width: 1040, height: 700)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "WinMac 办公套件"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 840, height: 560)
        window.center()
        window.delegate = self
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(red: 0.961, green: 0.965, blue: 0.973, alpha: 1.0)

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "hub")
        webView = DropWebView(frame: rect, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        webView.setValue(false, forKey: "drawsBackground")
        webView.registerForDraggedTypes([.fileURL])
        webView.onDropFiles = { [weak self] urls in
            self?.copyUrlsToSyncFolder(urls)
        }
        window.contentView = webView

        if let htmlUrl = Bundle.main.url(forResource: "ui", withExtension: "html") {
            webView.loadFileURL(htmlUrl, allowingReadAccessTo: htmlUrl.deletingLastPathComponent())
        } else {
            logHub("ERROR: ui.html not found in bundle resources")
        }
    }

    // MARK: - History & Clipboard Polling

    private func loadAndSeedHistory() {
        if let data = try? Data(contentsOf: URL(fileURLWithPath: kHistoryJsonPath)),
           let items = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            history = items
        }
        seedFromFile(jsonPath: "\(kClipSyncDir)/from_win.json", pngPath: "\(kClipSyncDir)/from_win.png", defaultOrigin: "win")
        seedFromFile(jsonPath: "\(kClipSyncDir)/from_mac.json", pngPath: "\(kClipSyncDir)/from_mac.png", defaultOrigin: "mac")
        seedFromFile(jsonPath: "\(kClipSyncDir)/from_phone.json", pngPath: "\(kClipSyncDir)/from_phone.png", defaultOrigin: "phone")
        saveHistory()
    }

    private func seedFromFile(jsonPath: String, pngPath: String, defaultOrigin: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
              let payload = try? JSONDecoder().decode(RemoteClipPayload.self, from: data),
              let sha = payload.sha256,
              let ts = payload.ts,
              let kind = payload.kind else { return }

        if defaultOrigin == "win" { lastWinTs = max(lastWinTs, ts) }
        if defaultOrigin == "mac" { lastMacTs = max(lastMacTs, ts) }
        if defaultOrigin == "phone" { lastPhoneTs = max(lastPhoneTs, ts) }

        if history.contains(where: { $0.sha256 == sha }) { return }

        if kind == "text", let txt = payload.text, !txt.isEmpty {
            let item = HistoryItem(
                id: UUID().uuidString,
                origin: payload.origin ?? defaultOrigin,
                ts: ts,
                kind: "text",
                sha256: sha,
                text: txt,
                imageFile: nil,
                byteCount: txt.utf8.count,
                pinned: false
            )
            history.insert(item, at: 0)
        } else if kind == "image",
                  let imgData = try? Data(contentsOf: URL(fileURLWithPath: pngPath)),
                  !imgData.isEmpty {
            let imgName = "\(sha).png"
            let dst = "\(kHistoryImgsDir)/\(imgName)"
            if !FileManager.default.fileExists(atPath: dst) {
                try? imgData.write(to: URL(fileURLWithPath: dst))
            }
            let item = HistoryItem(
                id: UUID().uuidString,
                origin: payload.origin ?? defaultOrigin,
                ts: ts,
                kind: "image",
                sha256: sha,
                text: nil,
                imageFile: imgName,
                byteCount: imgData.count,
                pinned: false
            )
            history.insert(item, at: 0)
        }
    }

    private func saveHistory() {
        // Keep max 120 items (preserve pinned)
        let pinned = history.filter { $0.pinned }
        var unpinned = history.filter { !$0.pinned }.sorted { $0.ts > $1.ts }
        let maxUnpinned = max(0, 120 - pinned.count)
        if unpinned.count > maxUnpinned {
            let removed = unpinned.suffix(from: maxUnpinned)
            for r in removed {
                if let img = r.imageFile, !pinned.contains(where: { $0.imageFile == img }) {
                    try? FileManager.default.removeItem(atPath: "\(kHistoryImgsDir)/\(img)")
                }
            }
            unpinned = Array(unpinned.prefix(maxUnpinned))
        }
        history = (pinned + unpinned).sorted { $0.ts > $1.ts }
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: URL(fileURLWithPath: kHistoryJsonPath), options: .atomic)
        }
    }

    private func onPollTick() {
        pollTick += 1
        var changed = false

        // 1. Check incoming from_win.json & from_mac.json (including mac_clipsync updates)
        if let d = try? Data(contentsOf: URL(fileURLWithPath: "\(kClipSyncDir)/from_win.json")),
           let p = try? JSONDecoder().decode(RemoteClipPayload.self, from: d),
           let ts = p.ts, ts > lastWinTs {
            if recordPayload(p, pngPath: "\(kClipSyncDir)/from_win.png", fallbackOrigin: "win") {
                lastWinTs = ts
                changed = true
            }
        }

        if let d = try? Data(contentsOf: URL(fileURLWithPath: "\(kClipSyncDir)/from_mac.json")),
           let p = try? JSONDecoder().decode(RemoteClipPayload.self, from: d),
           let ts = p.ts, ts > lastMacTs {
            if recordPayload(p, pngPath: "\(kClipSyncDir)/from_mac.png", fallbackOrigin: "mac") {
                lastMacTs = ts
                changed = true
            }
        }

        if let d = try? Data(contentsOf: URL(fileURLWithPath: "\(kClipSyncDir)/from_phone.json")),
           let p = try? JSONDecoder().decode(RemoteClipPayload.self, from: d),
           let ts = p.ts, ts > lastPhoneTs {
            if p.kind == "image",
               let sha = p.sha256,
               let imgData = try? Data(contentsOf: URL(fileURLWithPath: "\(kClipSyncDir)/from_phone.png")),
               !imgData.isEmpty,
               sha256Hex(imgData) == sha {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setData(imgData, forType: .png)
                lastChangeCount = pb.changeCount
            }
            if recordPayload(p, pngPath: "\(kClipSyncDir)/from_phone.png", fallbackOrigin: "phone") {
                lastPhoneTs = ts
                changed = true
            }
        }

        // 2. Also watch local NSPasteboard directly for instant UI feedback
        let pb = NSPasteboard.general
        let curCount = pb.changeCount
        if curCount != lastChangeCount {
            lastChangeCount = curCount
            if captureLocalPasteboard(pb: pb) {
                changed = true
            }
        }

        if changed {
            saveHistory()
            needsUiPush = true
        }

        // Refresh files & status every 6 ticks (3s)
        if pollTick % 6 == 0 {
            let newFiles = scanSyncFiles()
            if !filesEqual(newFiles, lastFiles) {
                lastFiles = newFiles
                needsUiPush = true
            }
            refreshStatusAsync()
        }

        if needsUiPush && uiReady {
            needsUiPush = false
            pushStateToWebView()
        }
    }

    private func recordPayload(_ p: RemoteClipPayload, pngPath: String, fallbackOrigin: String) -> Bool {
        guard let sha = p.sha256, let ts = p.ts, let kind = p.kind else { return false }
        let origin = p.origin ?? fallbackOrigin
        if let idx = history.firstIndex(where: { $0.sha256 == sha }) {
            let old = history[idx]
            let resolvedOrigin = (origin == "phone" || old.origin == "phone") ? "phone" : old.origin
            if old.ts < ts || resolvedOrigin != old.origin {
                history[idx] = HistoryItem(
                    id: old.id, origin: resolvedOrigin, ts: max(old.ts, ts), kind: old.kind,
                    sha256: old.sha256, text: old.text, imageFile: old.imageFile,
                    byteCount: old.byteCount, pinned: old.pinned
                )
                return true
            }
            return true
        }

        if kind == "text", let txt = p.text, !txt.isEmpty {
            history.insert(HistoryItem(
                id: UUID().uuidString, origin: origin, ts: ts, kind: "text",
                sha256: sha, text: txt, imageFile: nil, byteCount: txt.utf8.count, pinned: false
            ), at: 0)
            return true
        } else if kind == "image" {
            guard let imgData = try? Data(contentsOf: URL(fileURLWithPath: pngPath)),
                  !imgData.isEmpty,
                  sha256Hex(imgData) == sha else {
                return false
            }
            let imgName = "\(sha).png"
            let dst = "\(kHistoryImgsDir)/\(imgName)"
            if !FileManager.default.fileExists(atPath: dst) {
                try? imgData.write(to: URL(fileURLWithPath: dst), options: .atomic)
            }
            history.insert(HistoryItem(
                id: UUID().uuidString, origin: origin, ts: ts, kind: "image",
                sha256: sha, text: nil, imageFile: imgName, byteCount: imgData.count, pinned: false
            ), at: 0)
            return true
        }
        return true
    }

    private func captureLocalPasteboard(pb: NSPasteboard) -> Bool {
        let types = pb.types ?? []
        if types.contains(.fileURL) { return false }

        if let text = pb.string(forType: .string), !text.isEmpty,
           let utf8 = text.data(using: .utf8), utf8.count <= 2 * 1024 * 1024 {
            let sha = sha256Hex(utf8)
            if let top = history.first, top.sha256 == sha { return false }
            if let idx = history.firstIndex(where: { $0.sha256 == sha }) {
                let old = history[idx]
                history[idx] = HistoryItem(
                    id: old.id, origin: old.origin, ts: nowMs(), kind: old.kind,
                    sha256: old.sha256, text: old.text, imageFile: old.imageFile,
                    byteCount: old.byteCount, pinned: old.pinned
                )
                return true
            }
            history.insert(HistoryItem(
                id: UUID().uuidString, origin: "mac", ts: nowMs(), kind: "text",
                sha256: sha, text: text, imageFile: nil, byteCount: utf8.count, pinned: false
            ), at: 0)
            return true
        }

        var pngData: Data? = pb.data(forType: .png)
        if pngData == nil, let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff) {
            pngData = rep.representation(using: .png, properties: [:])
        }
        if let data = pngData, !data.isEmpty, data.count <= 15 * 1024 * 1024 {
            let sha = sha256Hex(data)
            if history.contains(where: { $0.sha256 == sha }) { return false }
            let imgName = "\(sha).png"
            try? data.write(to: URL(fileURLWithPath: "\(kHistoryImgsDir)/\(imgName)"), options: .atomic)
            history.insert(HistoryItem(
                id: UUID().uuidString, origin: "mac", ts: nowMs(), kind: "image",
                sha256: sha, text: nil, imageFile: imgName, byteCount: data.count, pinned: false
            ), at: 0)
            return true
        }
        return false
    }

    private func scanSyncFiles() -> [SyncFileInfo] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: kSyncFilesDir) else { return [] }
        var out: [SyncFileInfo] = []
        for name in names {
            if name.hasPrefix(".") { continue }
            let full = "\(kSyncFilesDir)/\(name)"
            guard let attrs = try? fm.attributesOfItem(atPath: full) else { continue }
            let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            out.append(SyncFileInfo(name: name, size: size, mtimeMs: Int64(mtime * 1000.0), isDir: isDir))
        }
        out.sort { $0.mtimeMs > $1.mtimeMs }
        return out
    }

    private func filesEqual(_ a: [SyncFileInfo], _ b: [SyncFileInfo]) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) {
            if x.name != y.name || x.size != y.size || x.mtimeMs != y.mtimeMs { return false }
        }
        return true
    }

    private func previewDataUrl(for item: HistoryItem) -> String? {
        guard item.kind == "image", let file = item.imageFile else { return nil }
        if let cached = thumbCache[item.sha256] { return cached }
        let fullPath = "\(kHistoryImgsDir)/\(file)"
        guard let img = NSImage(contentsOfFile: fullPath) else { return nil }
        let origSize = img.size
        guard origSize.width > 0 && origSize.height > 0 else { return nil }
        let maxW: CGFloat = 480.0
        let scale = origSize.width > maxW ? (maxW / origSize.width) : 1.0
        let targetSize = NSSize(width: floor(origSize.width * scale), height: floor(origSize.height * scale))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(targetSize.width),
            pixelsHigh: Int(targetSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let bmp = rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)
        img.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        guard let jpg = bmp.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { return nil }
        let url = "data:image/jpeg;base64," + jpg.base64EncodedString()
        thumbCache[item.sha256] = url
        return url
    }

    // MARK: - Status & Networking

    private func getLanToken() -> String {
        (try? String(contentsOfFile: kLanTokenPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func makeQrDataUrl(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if text == cachedQrUrl && !cachedQrDataUrl.isEmpty { return cachedQrDataUrl }
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return "" }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ciImg = filter.outputImage else { return "" }
        let extent = ciImg.extent.integral
        let scale: CGFloat = 8.0
        let w = Int(extent.width * scale)
        let h = Int(extent.height * scale)
        let context = CIContext()
        guard let cgImg = context.createCGImage(ciImg, from: extent),
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "" }
        ctx.interpolationQuality = .none
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaledCg = ctx.makeImage() else { return "" }
        let rep = NSBitmapImageRep(cgImage: scaledCg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return "" }
        let url = "data:image/png;base64," + png.base64EncodedString()
        cachedQrUrl = text
        cachedQrDataUrl = url
        return url
    }

    private func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for p in parts {
            guard !p.isEmpty, let n = Int(p), n >= 0 && n <= 255 else { return false }
        }
        return true
    }

    private func refreshKnownHosts(_ ip: String) {
        let p1 = Process()
        p1.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p1.arguments = ["-R", ip]
        p1.standardOutput = Pipe()
        p1.standardError = Pipe()
        try? p1.run()
        p1.waitUntilExit()

        let p2 = Process()
        p2.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keyscan")
        p2.arguments = ["-T", "3", "-H", ip]
        let outPipe = Pipe()
        p2.standardOutput = outPipe
        p2.standardError = Pipe()
        try? p2.run()
        p2.waitUntilExit()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        if !data.isEmpty {
            let khPath = "\(kHome)/.ssh/known_hosts"
            if !FileManager.default.fileExists(atPath: khPath) {
                FileManager.default.createFile(atPath: khPath, contents: data)
            } else if let fh = FileHandle(forWritingAtPath: khPath) {
                fh.seekToEndOfFile()
                fh.write(data)
                try? fh.close()
            }
        }
    }

    private func reviveWinServicesAsync() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let ps = "$ProgressPreference='SilentlyContinue'; if (!(Get-NetTCPConnection -LocalPort 8090 -State Listen -EA SilentlyContinue)) { Start-ScheduledTask WinRemoteMCP }; if (!(Get-Process syncthing -EA SilentlyContinue)) { Start-ScheduledTask SyncthingBackground }; if (!(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*win_clipsync.py*' })) { Start-ScheduledTask WinMacClipSync }"
            let b64 = (ps.data(using: .utf16LittleEndian) ?? Data()).base64EncodedString()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "win", "powershell", "-NoProfile", "-EncodedCommand", b64]
            p.standardOutput = Pipe()
            p.standardError = Pipe()
            do {
                try p.run()
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    Thread.sleep(forTimeInterval: 3.0)
                    let winIp = self.getConfiguredWinIp()
                    if !winIp.isEmpty && self.tcpCheck(host: winIp, port: 8090, timeoutMs: 1200) {
                        let macIp = self.getMacEn0Ip()
                        DispatchQueue.main.async {
                            self.wasWinConnected = true
                            self.lastConnectedWinIp = winIp
                            self.consecutiveMcpFailures = 0
                        }
                        self.notifyBothEndsConnected(winIp: winIp, macIp: macIp, reason: "revive", force: true)
                    } else {
                        self.showToast("已通过 SSH 唤醒 Windows 服务，等待 8090 端口就绪", ok: true)
                    }
                } else {
                    self.showToast("SSH 连接失败，请先确认 Windows IP 与同一热点", ok: false)
                }
            } catch {
                self.showToast("执行 SSH 唤醒出错: \(error.localizedDescription)", ok: false)
            }
            self.refreshStatusAsync()
        }
    }

    private func getMacEn0Ip() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return "" }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            if name == "en0", let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                return String(cString: buf)
            }
            ptr = cur.pointee.ifa_next
        }
        return ""
    }

    private func detectMacUsbInterface() -> (up: Bool, ifName: String, ip: String) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (false, "", "") }
        defer { freeifaddrs(ifaddr) }

        var fallback: (up: Bool, ifName: String, ip: String)? = nil
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let name = String(cString: cur.pointee.ifa_name)
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let skip = name == "lo0" || name == "en0"
                || name.hasPrefix("utun") || name.hasPrefix("awdl")
                || name.hasPrefix("llw") || name.hasPrefix("anpi")
                || name.hasPrefix("gif") || name.hasPrefix("stf")
                || name.hasPrefix("XHC") || name.hasPrefix("ap")
            if isUp && !skip,
               (name.hasPrefix("en") || name.hasPrefix("bridge")),
               let addr = cur.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
                let ip = String(cString: buf)
                if !ip.isEmpty && ip != "127.0.0.1" {
                    if ip.hasPrefix("169.254.") {
                        return (true, name, ip)
                    }
                    if fallback == nil {
                        fallback = (true, name, ip)
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return fallback ?? (false, "", "")
    }

    private func getConfiguredWinIp() -> String {
        guard let raw = try? String(contentsOfFile: kSshConfigPath, encoding: .utf8) else { return "" }
        var inWin = false
        for line in raw.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Host ") {
                let hostVal = t.dropFirst(5).trimmingCharacters(in: .whitespaces)
                inWin = (hostVal == "win")
            } else if inWin && t.lowercased().hasPrefix("hostname ") {
                return t.dropFirst(9).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }

    private func getSyncthingApiKey() -> String {
        guard let xml = try? String(contentsOfFile: kSyncthingConfigPath, encoding: .utf8) else { return "" }
        if let r1 = xml.range(of: "<apikey>"), let r2 = xml.range(of: "</apikey>", range: r1.upperBound..<xml.endIndex) {
            return String(xml[r1.upperBound..<r2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func tcpCheck(host: String, port: UInt16, timeoutMs: Int32 = 650) -> Bool {
        guard !host.isEmpty else { return false }
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        if errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let pr = poll(&pfd, 1, timeoutMs)
        if pr <= 0 { return false }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(sock, SOL_SOCKET, SO_ERROR, &soErr, &len)
        return soErr == 0
    }

    private func checkMacClipDaemon() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "mac_clipsync"]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func syncGetJson(_ urlStr: String, apiKey: String) -> [String: Any]? {
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 2.5)
        if !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any]?
        session.dataTask(with: req) { data, _, _ in
            if let d = data, let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                out = obj
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 3.0)
        return out
    }

    private func refreshStatusAsync() {
        if statusBusy { return }
        statusBusy = true
        netQueue.async { [weak self] in
            guard let self = self else { return }
            var st = HubStatus()
            st.macIp = self.getMacEn0Ip()
            st.winIp = self.getConfiguredWinIp()
            st.clipDaemonRunning = self.checkMacClipDaemon()

            let apiKey = self.getSyncthingApiKey()
            if !apiKey.isEmpty {
                if let conns = self.syncGetJson("http://127.0.0.1:8384/rest/system/connections", apiKey: apiKey),
                   let map = conns["connections"] as? [String: Any],
                   let peerKey = (!kWinDeviceId.isEmpty ? kWinDeviceId : (map.keys.first(where: { (map[$0] as? [String: Any])?["connected"] as? Bool == true }) ?? map.keys.first)),
                   let win = map[peerKey] as? [String: Any] {
                    st.syncthingConnected = (win["connected"] as? Bool) ?? false
                    st.syncthingLocal = (win["isLocal"] as? Bool) ?? false
                    st.syncthingAddr = (win["address"] as? String) ?? ""
                }
                if let folder = self.syncGetJson("http://127.0.0.1:8384/rest/db/status?folder=win-mac-files", apiKey: apiKey) {
                    st.folderState = (folder["state"] as? String) ?? ""
                }
            }

            st.mcpReachable = self.tcpCheck(host: st.winIp, port: 8090, timeoutMs: 600)
            st.sshReachable = self.tcpCheck(host: st.winIp, port: 22, timeoutMs: 600)
            st.lanServerRunning = self.tcpCheck(host: "127.0.0.1", port: 18765, timeoutMs: 400)
            let token = self.getLanToken()
            if !st.macIp.isEmpty && !token.isEmpty {
                let pUrl = "http://\(st.macIp):18765/m?t=\(token)"
                st.phoneUrl = pUrl
                st.phoneQrDataUrl = self.makeQrDataUrl(pUrl)
                let aUrl = "http://\(st.macIp):18765/download-apk?t=\(token)"
                st.apkUrl = aUrl
                st.apkQrDataUrl = self.makeQrDataUrl(aUrl)
            }

            let usb = self.detectMacUsbInterface()
            st.usbLinkUp = usb.up
            st.usbIfName = usb.ifName
            st.usbMacIp = usb.ip
            let dlHost = (usb.up && !usb.ip.isEmpty) ? usb.ip : st.macIp
            if !dlHost.isEmpty {
                st.usbDownloadUrl = "http://\(dlHost):18765/usb"
            }

            let files = self.scanSyncFiles()
            DispatchQueue.main.async {
                var merged = st
                merged.usbConnected = !self.usbIp.isEmpty && !self.usbPin.isEmpty
                merged.usbTargetIp = self.usbIp
                merged.usbHost = self.usbHost
                merged.usbUser = self.usbUser
                merged.usbIsAdmin = self.usbIsAdmin
                merged.usbVia = self.usbVia

                if usb.up && !self.wasUsbLinkUp {
                    self.wasUsbLinkUp = true
                    logHub("USB direct link detected on \(usb.ifName) (\(usb.ip))")
                    self.showMacConnectedHud(
                        title: "检测到 USB 直连网卡 (\(usb.ifName))",
                        subtitle: "本机直连 IP: \(usb.ip) · 可在「USB 连接」中直接连接 Windows",
                        ok: true
                    )
                    self.showToast("检测到 USB-A to C 直连已就绪 (\(usb.ip))", ok: true)
                } else if !usb.up {
                    self.wasUsbLinkUp = false
                }

                self.statusBusy = false
                self.lastStatus = merged
                self.lastFiles = files
                self.updateStatusBarIcon(connected: merged.syncthingConnected)

                if merged.mcpReachable && !merged.winIp.isEmpty {
                    self.consecutiveMcpFailures = 0
                    if !self.wasWinConnected || self.lastConnectedWinIp != merged.winIp {
                        self.wasWinConnected = true
                        self.lastConnectedWinIp = merged.winIp
                        logHub("Windows MCP connected (\(merged.winIp)), triggering dual-end feedback")
                        self.notifyBothEndsConnected(winIp: merged.winIp, macIp: merged.macIp, reason: "auto", force: false)
                    }
                } else {
                    self.consecutiveMcpFailures += 1
                    if self.consecutiveMcpFailures >= 2 {
                        self.wasWinConnected = false
                    }
                }

                if self.uiReady {
                    self.pushStateToWebView()
                }
            }
        }
    }

    // MARK: - WebView Bridge

    private func pushStateToWebView() {
        var histOut: [[String: Any]] = []
        for it in history {
            var d: [String: Any] = [
                "id": it.id,
                "origin": it.origin,
                "ts": it.ts,
                "kind": it.kind,
                "sha256": it.sha256,
                "byteCount": it.byteCount,
                "pinned": it.pinned,
            ]
            if let txt = it.text { d["text"] = txt }
            if let prev = previewDataUrl(for: it) { d["previewDataUrl"] = prev }
            histOut.append(d)
        }
        let statusDict: [String: Any] = [
            "macIp": lastStatus.macIp,
            "winIp": lastStatus.winIp,
            "syncthingConnected": lastStatus.syncthingConnected,
            "syncthingLocal": lastStatus.syncthingLocal,
            "syncthingAddr": lastStatus.syncthingAddr,
            "folderState": lastStatus.folderState,
            "clipDaemonRunning": lastStatus.clipDaemonRunning,
            "mcpReachable": lastStatus.mcpReachable,
            "sshReachable": lastStatus.sshReachable,
            "lanServerRunning": lastStatus.lanServerRunning,
            "phoneUrl": lastStatus.phoneUrl,
            "phoneQrDataUrl": lastStatus.phoneQrDataUrl,
            "apkUrl": lastStatus.apkUrl,
            "apkQrDataUrl": lastStatus.apkQrDataUrl,
            "usbLinkUp": lastStatus.usbLinkUp,
            "usbIfName": lastStatus.usbIfName,
            "usbMacIp": lastStatus.usbMacIp,
            "usbConnected": lastStatus.usbConnected,
            "usbTargetIp": lastStatus.usbTargetIp,
            "usbHost": lastStatus.usbHost,
            "usbUser": lastStatus.usbUser,
            "usbIsAdmin": lastStatus.usbIsAdmin,
            "usbVia": lastStatus.usbVia,
            "usbDownloadUrl": lastStatus.usbDownloadUrl,
        ]
        let filesOut: [[String: Any]] = lastFiles.map {
            ["name": $0.name, "size": $0.size, "mtimeMs": $0.mtimeMs, "isDir": $0.isDir]
        }
        let payload: [String: Any] = [
            "history": histOut,
            "status": statusDict,
            "files": filesOut,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.onHubState && window.onHubState(\(jsonStr));", completionHandler: nil)
    }

    private func showToast(_ msg: String, ok: Bool = true) {
        guard let data = try? JSONSerialization.data(withJSONObject: [msg]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else { return }
        let escapedMsg = String(arr.dropFirst().dropLast())
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript("window.onHubToast && window.onHubToast(\(escapedMsg), \(ok ? "true" : "false"));", completionHandler: nil)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "setTheme":
            if let theme = body["theme"] as? String {
                DispatchQueue.main.async { [weak self] in
                    guard let win = self?.window else { return }
                    if theme == "dark" {
                        win.appearance = NSAppearance(named: .darkAqua)
                        win.backgroundColor = NSColor(red: 0.051, green: 0.063, blue: 0.086, alpha: 1.0)
                    } else {
                        win.appearance = NSAppearance(named: .aqua)
                        win.backgroundColor = NSColor(red: 0.961, green: 0.965, blue: 0.973, alpha: 1.0)
                    }
                }
            }
        case "ready":
            uiReady = true
            lastFiles = scanSyncFiles()
            pushStateToWebView()
            refreshStatusAsync()
        case "refresh":
            lastFiles = scanSyncFiles()
            pushStateToWebView()
            refreshStatusAsync()
            showToast("状态已刷新")
        case "sendText":
            if let text = body["text"] as? String, !text.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                if captureLocalPasteboard(pb: pb) {
                    saveHistory()
                }
                lastChangeCount = pb.changeCount
                pushStateToWebView()
                showToast("已写入 Mac 剪贴板并触发同步到 Windows")
            }
        case "copyItem":
            if let id = body["id"] as? String, let it = history.first(where: { $0.id == id }) {
                copyHistoryItem(it)
            }
        case "togglePin":
            if let id = body["id"] as? String, let idx = history.firstIndex(where: { $0.id == id }) {
                history[idx].pinned.toggle()
                saveHistory()
                pushStateToWebView()
            }
        case "deleteItem":
            if let id = body["id"] as? String, let idx = history.firstIndex(where: { $0.id == id }) {
                let removed = history.remove(at: idx)
                if let img = removed.imageFile, !history.contains(where: { $0.imageFile == img }) {
                    try? FileManager.default.removeItem(atPath: "\(kHistoryImgsDir)/\(img)")
                }
                saveHistory()
                pushStateToWebView()
            }
        case "clearUnpinned":
            let kept = history.filter { $0.pinned }
            for it in history where !it.pinned {
                if let img = it.imageFile, !kept.contains(where: { $0.imageFile == img }) {
                    try? FileManager.default.removeItem(atPath: "\(kHistoryImgsDir)/\(img)")
                }
            }
            history = kept
            saveHistory()
            pushStateToWebView()
            showToast("已清空未置顶记录")
        case "importFiles":
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.prompt = "放入 WinMacSync"
            panel.beginSheetModal(for: window) { [weak self] resp in
                if resp == .OK {
                    self?.copyUrlsToSyncFolder(panel.urls)
                }
            }
        case "openSyncFolder":
            NSWorkspace.shared.open(URL(fileURLWithPath: kSyncFilesDir, isDirectory: true))
        case "revealSyncFile":
            if let name = body["name"] as? String {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "\(kSyncFilesDir)/\(name)")])
            }
        case "openLocalSend":
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/LocalSend.app"))
        case "openSyncthingUI":
            if let url = URL(string: "http://127.0.0.1:8384") {
                NSWorkspace.shared.open(url)
            }
        case "openEcoPaste":
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/EcoPaste.app"))
        case "copyPhoneUrl":
            if !lastStatus.phoneUrl.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(lastStatus.phoneUrl, forType: .string)
                lastChangeCount = pb.changeCount
                showToast("已复制手机连接网址到剪贴板")
            } else {
                showToast("未检测到 Mac Wi-Fi IP", ok: false)
            }
        case "copyApkUrl":
            if !lastStatus.apkUrl.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(lastStatus.apkUrl, forType: .string)
                lastChangeCount = pb.changeCount
                showToast("已复制 APK 下载链接到剪贴板")
            } else {
                showToast("未检测到 Mac Wi-Fi IP", ok: false)
            }
        case "restartClipSync":
            restartMacClipSync()
        case "captureWinScreen":
            captureWinScreenAsync()
        case "scanAndUpdateWinIp":
            scanAndUpdateWinIpAsync()
        case "reviveWinServices":
            reviveWinServicesAsync()
        case "scanUsbTargets":
            scanUsbTargetsAsync()
        case "connectUsb":
            let uIp = ((body["ip"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let uPin = ((body["pin"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            connectUsbAsync(ip: uIp, pin: uPin)
        case "disconnectUsb":
            disconnectUsb()
        case "usbCaptureScreen":
            usbCaptureScreenAsync()
        case "usbClickScreen":
            let ux = (body["x"] as? Int) ?? Int((body["x"] as? Double) ?? 0)
            let uy = (body["y"] as? Int) ?? Int((body["y"] as? Double) ?? 0)
            let ubtn = (body["button"] as? String) ?? "left"
            usbClickScreenAsync(x: ux, y: uy, button: ubtn)
        case "usbSendText":
            let txt = (body["text"] as? String) ?? ""
            usbSendTextAsync(text: txt)
        case "usbSysInfo":
            usbSysInfoAsync()
        case "usbExecCmd":
            let cmd = ((body["command"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            usbExecCmdAsync(command: cmd)
        case "revealUsbClient":
            if FileManager.default.fileExists(atPath: kUsbExePath) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: kUsbExePath)])
            } else if FileManager.default.fileExists(atPath: kRescueExePath) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: kRescueExePath)])
            } else {
                showToast("未找到 WinMac_USB_Connect.exe，请检查 WinMacSync", ok: false)
            }
        case "copyUsbOneLiner":
            let host = (lastStatus.usbLinkUp && !lastStatus.usbMacIp.isEmpty) ? lastStatus.usbMacIp : lastStatus.macIp
            if !host.isEmpty {
                let cmd = "irm http://\(host):18765/usb.ps1 | iex"
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(cmd, forType: .string)
                lastChangeCount = pb.changeCount
                showToast("已复制 PowerShell 启动命令")
            } else {
                showToast("未检测到可用 USB 或 Wi-Fi IP", ok: false)
            }
        case "copyUsbPageUrl":
            if !lastStatus.usbDownloadUrl.isEmpty {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(lastStatus.usbDownloadUrl, forType: .string)
                lastChangeCount = pb.changeCount
                showToast("已复制下载页网址")
            } else {
                showToast("未检测到可用 USB 或 Wi-Fi IP", ok: false)
            }
        case "testConnectionFeedback":
            netQueue.async { [weak self] in
                guard let self = self else { return }
                let winIp = self.getConfiguredWinIp()
                let macIp = self.getMacEn0Ip()
                if !winIp.isEmpty && self.tcpCheck(host: winIp, port: 8090, timeoutMs: 1000) {
                    DispatchQueue.main.async {
                        self.wasWinConnected = true
                        self.lastConnectedWinIp = winIp
                        self.consecutiveMcpFailures = 0
                    }
                    self.notifyBothEndsConnected(winIp: winIp, macIp: macIp, reason: "test", force: true)
                } else {
                    let ipDisp = winIp.isEmpty ? "--" : winIp
                    self.showMacConnectedHud(
                        title: "未连接到 Windows",
                        subtitle: "无法连通 \(ipDisp):8090，请确认同一热点或先唤醒服务",
                        ok: false
                    )
                    self.showToast("当前未连通 Windows (\(ipDisp):8090)", ok: false)
                }
            }
        case "setWinIp":
            let rawIp = ((body["ip"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidIPv4(rawIp) else {
                showToast("IPv4 格式不正确（例如 192.168.1.100）", ok: false)
                return
            }
            netQueue.async { [weak self] in
                guard let self = self else { return }
                self.updateMacConfigsWithWinIp(rawIp)
                self.refreshKnownHosts(rawIp)
                if self.tcpCheck(host: rawIp, port: 8090, timeoutMs: 1200) {
                    let macIp = self.getMacEn0Ip()
                    DispatchQueue.main.async {
                        self.wasWinConnected = true
                        self.lastConnectedWinIp = rawIp
                        self.consecutiveMcpFailures = 0
                    }
                    self.notifyBothEndsConnected(winIp: rawIp, macIp: macIp, reason: "manual_ip", force: true)
                } else {
                    self.showToast("已保存 Windows IP: \(rawIp)，但 8090 端口暂不可达", ok: false)
                }
                self.refreshStatusAsync()
            }
        default:
            break
        }
    }

    private func copyHistoryItem(_ it: HistoryItem) {
        let pb = NSPasteboard.general
        if it.kind == "text", let txt = it.text {
            pb.clearContents()
            pb.setString(txt, forType: .string)
            lastChangeCount = pb.changeCount
            showToast("已复制文字到剪贴板")
        } else if it.kind == "image", let imgFile = it.imageFile,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: "\(kHistoryImgsDir)/\(imgFile)")) {
            pb.clearContents()
            pb.setData(data, forType: .png)
            lastChangeCount = pb.changeCount
            showToast("已复制原图到剪贴板")
        } else {
            showToast("读取该记录失败", ok: false)
        }
    }

    private func copyUrlsToSyncFolder(_ urls: [URL]) {
        let fm = FileManager.default
        var copied = 0
        for src in urls {
            let base = src.lastPathComponent
            var dst = URL(fileURLWithPath: "\(kSyncFilesDir)/\(base)")
            if fm.fileExists(atPath: dst.path) {
                let stem = src.deletingPathExtension().lastPathComponent
                let ext = src.pathExtension
                let suffix = String(nowMs() % 100000)
                let newName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
                dst = URL(fileURLWithPath: "\(kSyncFilesDir)/\(newName)")
            }
            do {
                try fm.copyItem(at: src, to: dst)
                copied += 1
            } catch {
                logHub("Copy failed \(src.path): \(error)")
            }
        }
        lastFiles = scanSyncFiles()
        pushStateToWebView()
        showToast("已放入 \(copied) 个文件到 WinMacSync", ok: copied > 0)
    }

    private func restartMacClipSync() {
        netQueue.async { [weak self] in
            let uid = getuid()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "-k", "gui/\(uid)/com.local.winmac-clipsync"]
            try? p.run()
            p.waitUntilExit()
            let ok = p.terminationStatus == 0
            self?.showToast(ok ? "mac_clipsync 已重启" : "重启失败，请检查 LaunchAgent", ok: ok)
            self?.refreshStatusAsync()
        }
    }

    // MARK: - Dual-End Connection Feedback

    @objc private func onHudClicked(_ sender: Any?) {
        dismissMacHud()
    }

    private func dismissMacHud() {
        hudDismissWorkItem?.cancel()
        hudDismissWorkItem = nil
        guard let panel = hudPanel else { return }
        hudPanel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0.0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    private func showMacConnectedHud(title: String, subtitle: String, ok: Bool = true) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.hudDismissWorkItem?.cancel()
            self.hudDismissWorkItem = nil
            self.hudPanel?.orderOut(nil)
            self.hudPanel = nil

            let screenFrame = NSScreen.main?.visibleFrame
                ?? NSScreen.screens.first?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let w: CGFloat = 368
            let h: CGFloat = 82
            let x = screenFrame.maxX - w - 18
            let y = screenFrame.maxY - h - 18

            let panel = NSPanel(
                contentRect: NSRect(x: x, y: y, width: w, height: h),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.hidesOnDeactivate = false
            panel.isMovable = false
            panel.alphaValue = 0

            let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor(red: 0.976, green: 0.984, blue: 1.0, alpha: 0.97).cgColor
            container.layer?.cornerRadius = 16
            container.layer?.borderWidth = 1
            let borderColor = ok
                ? NSColor(red: 0.255, green: 0.373, blue: 1.0, alpha: 0.24)
                : NSColor(red: 0.878, green: 0.192, blue: 0.192, alpha: 0.30)
            container.layer?.borderColor = borderColor.cgColor

            let accentBar = NSView(frame: NSRect(x: 12, y: 14, width: 4, height: h - 28))
            accentBar.wantsLayer = true
            accentBar.layer?.cornerRadius = 2
            let barColor = ok
                ? NSColor(red: 0.255, green: 0.373, blue: 1.0, alpha: 1.0)
                : NSColor(red: 0.878, green: 0.192, blue: 0.192, alpha: 1.0)
            accentBar.layer?.backgroundColor = barColor.cgColor
            container.addSubview(accentBar)

            let dot = NSView(frame: NSRect(x: 26, y: h - 29, width: 8, height: 8))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            let dotColor = ok
                ? NSColor(red: 0.047, green: 0.651, blue: 0.471, alpha: 1.0)
                : NSColor(red: 0.878, green: 0.192, blue: 0.192, alpha: 1.0)
            dot.layer?.backgroundColor = dotColor.cgColor
            container.addSubview(dot)

            let titleLbl = NSTextField(labelWithString: title)
            titleLbl.frame = NSRect(x: 40, y: h - 35, width: w - 54, height: 20)
            titleLbl.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
            titleLbl.textColor = NSColor(red: 0.067, green: 0.094, blue: 0.153, alpha: 1.0)
            titleLbl.lineBreakMode = .byTruncatingTail
            container.addSubview(titleLbl)

            let subLbl = NSTextField(labelWithString: subtitle)
            subLbl.frame = NSRect(x: 26, y: 12, width: w - 40, height: 32)
            subLbl.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            subLbl.textColor = NSColor(red: 0.294, green: 0.333, blue: 0.396, alpha: 1.0)
            subLbl.maximumNumberOfLines = 2
            subLbl.lineBreakMode = .byTruncatingTail
            container.addSubview(subLbl)

            let click = NSClickGestureRecognizer(target: self, action: #selector(self.onHudClicked(_:)))
            container.addGestureRecognizer(click)

            panel.contentView = container
            self.hudPanel = panel
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().alphaValue = 1.0
            }

            NSSound(named: NSSound.Name(ok ? "Glass" : "Basso"))?.play()

            let item = DispatchWorkItem { [weak self] in
                self?.dismissMacHud()
            }
            self.hudDismissWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2, execute: item)
        }
    }

    private func sendMacSystemNotification(title: String, subtitle: String, body: String) {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let script = "display notification \"\(esc(body))\" with title \"\(esc(title))\" subtitle \"\(esc(subtitle))\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
    }

    private func triggerWindowsConnectedPopup(winIp: String, macIp: String) -> (Bool, String) {
        let allowed = CharacterSet(charactersIn: "0123456789.")
        let safeWin = String(winIp.unicodeScalars.filter { allowed.contains($0) })
        let safeMac = String(macIp.unicodeScalars.filter { allowed.contains($0) })
        guard !safeWin.isEmpty else { return (false, "Win IP 为空") }

        let (sid, _, err1) = mcpPost(winIp: safeWin, payload: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "winmachub-notify", "version": "1.0"]],
        ], sessionId: nil)
        if let err1 = err1 {
            logHub("Win popup MCP init failed: \(err1)")
            return (false, err1)
        }
        _ = mcpPost(winIp: safeWin, payload: ["jsonrpc": "2.0", "method": "notifications/initialized"], sessionId: sid)

        let macArg = safeMac.isEmpty ? "Mac" : safeMac
        let psCmd = "Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile','-STA','-ExecutionPolicy','Bypass','-File','D:\\win-remote-agent\\show_connected_toast.ps1','-MacIp','\(macArg)','-WinIp','\(safeWin)'"
        let (_, resp2, err2) = mcpPost(winIp: safeWin, payload: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "Shell", "arguments": ["command": psCmd, "timeout": 10]],
        ], sessionId: sid)
        if let err2 = err2 {
            logHub("Win popup MCP Shell failed: \(err2)")
            return (false, err2)
        }
        if let errObj = resp2?["error"] as? [String: Any] {
            let msg = (errObj["message"] as? String) ?? "MCP Error"
            logHub("Win popup JSON-RPC error: \(msg)")
            return (false, msg)
        }
        if let resObj = resp2?["result"] as? [String: Any], (resObj["isError"] as? Bool) == true {
            logHub("Win popup tool isError=true")
            return (false, "Win Shell 返回错误")
        }
        logHub("Triggered Windows connected popup on \(safeWin) (Mac=\(macArg))")
        return (true, "")
    }

    private func notifyBothEndsConnected(winIp: String, macIp: String, reason: String, force: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            if !force && now.timeIntervalSince(self.lastFeedbackTime) < 12.0 {
                return
            }
            self.lastFeedbackTime = now
            self.netQueue.async { [weak self] in
                guard let self = self else { return }
                let (winOk, winErr) = self.triggerWindowsConnectedPopup(winIp: winIp, macIp: macIp)
                let noteBody = winOk
                    ? "双端连接已就绪，Windows 端已弹出连接确认提示"
                    : "Mac 已连通 Windows，同步与远控通道就绪"
                self.sendMacSystemNotification(
                    title: "WinMac 办公套件",
                    subtitle: "Windows (\(winIp)) 已连接",
                    body: noteBody
                )
                let hudSub = winOk
                    ? "Windows 端已弹出反馈 · 剪贴板与远控就绪"
                    : "通道已连接（Win 弹窗触发失败：\(winErr)）"
                self.showMacConnectedHud(
                    title: "已连接 Windows (\(winIp))",
                    subtitle: hudSub,
                    ok: true
                )
                let toastMsg = winOk
                    ? "已连接 Windows (\(winIp))，Mac 与 Windows 双端已弹出反馈"
                    : "已连接 Windows (\(winIp))，但 Win 弹窗未响应：\(winErr)"
                self.showToast(toastMsg, ok: winOk)
                logHub("Dual-end feedback [\(reason)] done winOk=\(winOk)")
            }
        }
    }

    // MARK: - USB & LAN Direct Connect

    private func deliverJsCallback(_ fnName: String, obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript("window.\(fnName) && window.\(fnName)(\(jsonStr));", completionHandler: nil)
        }
    }

    private func usbRequest(ip: String, path: String, method: String = "GET", pin: String? = nil, bodyObj: [String: Any]? = nil, timeout: TimeInterval = 12.0) -> (Int, [String: Any]?, String?) {
        guard let url = URL(string: "http://\(ip):18890\(path)") else { return (0, nil, "无效 IP 地址") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let pin = pin, !pin.isEmpty {
            req.setValue(pin, forHTTPHeaderField: "X-Usb-Pin")
            req.setValue(pin, forHTTPHeaderField: "X-Rescue-Pin")
        }
        if let bodyObj = bodyObj {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)
        }
        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var outJson: [String: Any]?
        var outErr: String?
        let taskSession = makeNoProxySession(timeout: timeout)
        taskSession.dataTask(with: req) { data, resp, err in
            if let err = err {
                outErr = err.localizedDescription
                sem.signal()
                return
            }
            if let http = resp as? HTTPURLResponse {
                status = http.statusCode
            }
            if let d = data, !d.isEmpty {
                if let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    outJson = obj
                } else if status >= 400 {
                    outErr = String(data: d, encoding: .utf8) ?? "HTTP \(status)"
                }
            }
            if status >= 400 && outErr == nil {
                outErr = (outJson?["error"] as? String) ?? "HTTP \(status)"
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 1.0)
        taskSession.finishTasksAndInvalidate()
        return (status, outJson, outErr)
    }

    private func currentUsbCredentials() -> (ip: String, pin: String) {
        if Thread.isMainThread {
            return (usbIp, usbPin)
        }
        var pair = ("", "")
        DispatchQueue.main.sync {
            pair = (self.usbIp, self.usbPin)
        }
        return pair
    }

    private func scanUsbTargetsAsync() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let usb = self.detectMacUsbInterface()
            var candidates: [String] = []
            var seen = Set<String>()
            func addCand(_ ip: String) {
                let clean = ip.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean != "127.0.0.1", clean != usb.ip, clean != self.getMacEn0Ip(),
                      self.isValidIPv4(clean), !seen.contains(clean) else { return }
                seen.insert(clean)
                candidates.append(clean)
            }

            let curIp = self.currentUsbCredentials().ip
            addCand(curIp)

            let arp = Process()
            arp.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
            arp.arguments = ["-a", "-n"]
            let pipe = Pipe()
            arp.standardOutput = pipe
            arp.standardError = Pipe()
            try? arp.run()
            arp.waitUntilExit()
            var usbCands: [String] = []
            var lanCands: [String] = []
            if let arpText = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) {
                for line in arpText.components(separatedBy: .newlines) {
                    if let r1 = line.range(of: "("), let r2 = line.range(of: ")", range: r1.upperBound..<line.endIndex) {
                        let ip = String(line[r1.upperBound..<r2.lowerBound])
                        if ip.hasPrefix("169.254.") || (!usb.ifName.isEmpty && line.contains(" on \(usb.ifName) ")) {
                            usbCands.append(ip)
                        } else if !line.contains("incomplete") {
                            lanCands.append(ip)
                        }
                    }
                }
            }
            for ip in usbCands { addCand(ip) }
            for ip in lanCands { addCand(ip) }
            addCand(self.getConfiguredWinIp())

            let lock = NSLock()
            var found: [[String: Any]] = []
            let group = DispatchGroup()
            let sem = DispatchSemaphore(value: 24)
            for ip in candidates {
                sem.wait()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { sem.signal(); group.leave() }
                    guard self.tcpCheck(host: ip, port: 18890, timeoutMs: 450) else { return }
                    let (code, obj, _) = self.usbRequest(ip: ip, path: "/ping", timeout: 2.5)
                    let appId = (obj?["app"] as? String) ?? ""
                    if code == 200, (appId == "winmac-usb" || appId == "winmac-rescue") {
                        let target: [String: Any] = [
                            "ip": ip,
                            "host": (obj?["host"] as? String) ?? "Windows",
                            "user": (obj?["user"] as? String) ?? "",
                            "os": (obj?["os"] as? String) ?? "",
                            "isAdmin": (obj?["isAdmin"] as? Bool) ?? false,
                            "via": ip.hasPrefix("169.254.") ? "USB直连" : "局域网",
                        ]
                        lock.lock()
                        found.append(target)
                        lock.unlock()
                    }
                }
            }
            group.wait()
            found.sort { a, b in
                let aUsb = ((a["via"] as? String) ?? "") == "USB直连"
                let bUsb = ((b["via"] as? String) ?? "") == "USB直连"
                if aUsb != bUsb { return aUsb }
                return ((a["ip"] as? String) ?? "") < ((b["ip"] as? String) ?? "")
            }
            self.deliverJsCallback("onUsbScanResult", obj: ["ok": true, "targets": found, "scanned": candidates.count])
        }
    }

    private func connectUsbAsync(ip: String, pin: String) {
        guard isValidIPv4(ip) else {
            showToast("请输入有效的对方 Windows IPv4 地址", ok: false)
            return
        }
        guard !pin.isEmpty else {
            showToast("请输入对方屏幕显示的 6 位配对 PIN 码", ok: false)
            return
        }
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let (code, obj, err) = self.usbRequest(ip: ip, path: "/verify", method: "POST", pin: pin, bodyObj: [:], timeout: 5.0)
            guard code == 200, let obj = obj, (obj["ok"] as? Bool) == true else {
                self.showToast("连接失败：\(err ?? "HTTP \(code)")", ok: false)
                return
            }
            let host = (obj["host"] as? String) ?? "Windows"
            let user = (obj["user"] as? String) ?? ""
            let isAdmin = (obj["isAdmin"] as? Bool) ?? false
            let via = ip.hasPrefix("169.254.") ? "USB直连" : "局域网"

            let sessDict: [String: Any] = [
                "ip": ip,
                "port": 18890,
                "pin": pin,
                "host": host,
                "user": user,
                "isAdmin": isAdmin,
                "via": via,
                "connectedAt": nowMs(),
            ]
            if let sData = try? JSONSerialization.data(withJSONObject: sessDict, options: [.prettyPrinted]) {
                try? sData.write(to: URL(fileURLWithPath: kUsbSessionPath), options: .atomic)
                try? sData.write(to: URL(fileURLWithPath: kRescueSessionPath), options: .atomic)
            }

            DispatchQueue.main.async {
                self.usbIp = ip
                self.usbPin = pin
                self.usbHost = host
                self.usbUser = user
                self.usbIsAdmin = isAdmin
                self.usbVia = via
                self.showMacConnectedHud(
                    title: "已连接 \(host)",
                    subtitle: "\(via) · \(ip) · 用户 \(user)（关闭对端窗口即断开）",
                    ok: true
                )
            }
            self.showToast("已连接 \(host) (\(ip))", ok: true)
            self.refreshStatusAsync()
        }
    }

    private func disconnectUsb() {
        usbIp = ""
        usbPin = ""
        usbHost = ""
        usbUser = ""
        usbIsAdmin = false
        usbVia = ""
        try? FileManager.default.removeItem(atPath: kUsbSessionPath)
        try? FileManager.default.removeItem(atPath: kRescueSessionPath)
        lastStatus.usbConnected = false
        lastStatus.usbTargetIp = ""
        lastStatus.usbHost = ""
        lastStatus.usbUser = ""
        lastStatus.usbIsAdmin = false
        lastStatus.usbVia = ""
        pushStateToWebView()
        showToast("已断开 USB 连接", ok: true)
    }

    private func usbCaptureScreenAsync(quiet: Bool = false) {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let creds = self.currentUsbCredentials()
            guard !creds.ip.isEmpty && !creds.pin.isEmpty else {
                self.deliverJsCallback("onUsbScreen", obj: ["ok": false, "error": "尚未连接设备"])
                return
            }
            let (code, obj, err) = self.usbRequest(ip: creds.ip, path: "/screen?maxWidth=1440&quality=72", method: "GET", pin: creds.pin, timeout: 15.0)
            guard code == 200, let obj = obj, (obj["ok"] as? Bool) == true else {
                let msg = err ?? "HTTP \(code)"
                self.deliverJsCallback("onUsbScreen", obj: ["ok": false, "error": msg])
                if !quiet { self.showToast("获取屏幕画面失败：\(msg)", ok: false) }
                return
            }
            let b64 = (obj["imageBase64"] as? String) ?? ""
            let mime = (obj["mimeType"] as? String) ?? "image/jpeg"
            self.deliverJsCallback("onUsbScreen", obj: [
                "ok": true,
                "imageDataUrl": b64.isEmpty ? "" : "data:\(mime);base64,\(b64)",
                "screenWidth": (obj["screenWidth"] as? Int) ?? 1920,
                "screenHeight": (obj["screenHeight"] as? Int) ?? 1080,
                "windows": (obj["windows"] as? [String]) ?? [],
            ])
        }
    }

    private func usbClickScreenAsync(x: Int, y: Int, button: String) {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let creds = self.currentUsbCredentials()
            guard !creds.ip.isEmpty && !creds.pin.isEmpty else {
                self.showToast("尚未连接设备", ok: false)
                return
            }
            let act = button == "right" ? "rightclick" : (button == "double" ? "dblclick" : "click")
            let (code, _, err) = self.usbRequest(ip: creds.ip, path: "/input", method: "POST", pin: creds.pin, bodyObj: ["action": act, "x": x, "y": y], timeout: 6.0)
            if code != 200 {
                self.showToast("远程点击失败：\(err ?? "HTTP \(code)")", ok: false)
                return
            }
            Thread.sleep(forTimeInterval: 0.55)
            self.usbCaptureScreenAsync(quiet: true)
        }
    }

    private func usbSendTextAsync(text: String) {
        guard !text.isEmpty else { return }
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let creds = self.currentUsbCredentials()
            guard !creds.ip.isEmpty && !creds.pin.isEmpty else {
                self.showToast("尚未连接设备", ok: false)
                return
            }
            let (code, _, err) = self.usbRequest(ip: creds.ip, path: "/input", method: "POST", pin: creds.pin, bodyObj: ["action": "type", "text": text], timeout: 6.0)
            if code == 200 {
                self.showToast("已发送输入到对方 Windows", ok: true)
            } else {
                self.showToast("发送文本失败：\(err ?? "HTTP \(code)")", ok: false)
            }
        }
    }

    private func usbSysInfoAsync() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let creds = self.currentUsbCredentials()
            guard !creds.ip.isEmpty && !creds.pin.isEmpty else {
                self.deliverJsCallback("onUsbSysInfo", obj: ["ok": false, "error": "尚未连接设备"])
                return
            }
            let (code, obj, err) = self.usbRequest(ip: creds.ip, path: "/sysinfo", method: "GET", pin: creds.pin, timeout: 18.0)
            guard code == 200, var res = obj else {
                self.deliverJsCallback("onUsbSysInfo", obj: ["ok": false, "error": err ?? "HTTP \(code)"])
                return
            }
            res["ok"] = true
            self.deliverJsCallback("onUsbSysInfo", obj: res)
        }
    }

    private func usbExecCmdAsync(command: String) {
        guard !command.isEmpty else { return }
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let creds = self.currentUsbCredentials()
            guard !creds.ip.isEmpty && !creds.pin.isEmpty else {
                self.deliverJsCallback("onUsbExecResult", obj: ["ok": false, "command": command, "stderr": "尚未连接设备", "exitCode": -1])
                return
            }
            let (code, obj, err) = self.usbRequest(ip: creds.ip, path: "/exec", method: "POST", pin: creds.pin, bodyObj: ["command": command, "timeoutSec": 25], timeout: 30.0)
            if code != 200 || obj == nil {
                self.deliverJsCallback("onUsbExecResult", obj: [
                    "ok": false,
                    "command": command,
                    "stdout": "",
                    "stderr": err ?? "HTTP \(code)",
                    "exitCode": -1,
                ])
                return
            }
            var res = obj!
            res["command"] = command
            self.deliverJsCallback("onUsbExecResult", obj: res)
        }
    }

    // MARK: - MCP Screenshot & Auto IP Scan

    private func mcpPost(winIp: String, payload: [String: Any], sessionId: String?) -> (String?, [String: Any]?, String?) {
        guard let url = URL(string: "http://\(winIp):8090/mcp") else { return (sessionId, nil, "无效 IP") }
        var req = URLRequest(url: url, timeoutInterval: 18.0)
        req.httpMethod = "POST"
        if !kMcpAuthKey.isEmpty {
            req.setValue("Bearer \(kMcpAuthKey)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sid = sessionId { req.setValue(sid, forHTTPHeaderField: "mcp-session-id") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        let sem = DispatchSemaphore(value: 0)
        var outSid = sessionId
        var outJson: [String: Any]?
        var outErr: String?
        snapSession.dataTask(with: req) { data, resp, err in
            if let err = err {
                outErr = err.localizedDescription
                sem.signal()
                return
            }
            if let http = resp as? HTTPURLResponse {
                if let hSid = http.value(forHTTPHeaderField: "mcp-session-id"), !hSid.isEmpty {
                    outSid = hSid
                }
                if http.statusCode >= 400 {
                    outErr = "HTTP \(http.statusCode)"
                    sem.signal()
                    return
                }
            }
            if let d = data, let text = String(data: d, encoding: .utf8) {
                for line in text.components(separatedBy: .newlines) where line.hasPrefix("data: ") {
                    let sub = String(line.dropFirst(6))
                    if let sd = sub.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: sd) as? [String: Any] {
                        outJson = obj
                        break
                    }
                }
                if outJson == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    outJson = obj
                }
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 20.0)
        return (outSid, outJson, outErr)
    }

    private func captureWinScreenAsync() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let winIp = self.getConfiguredWinIp()
            guard !winIp.isEmpty else {
                self.deliverScreenshot(["ok": false, "error": "未配置 Windows IP"])
                return
            }
            let (sid, _, err1) = self.mcpPost(winIp: winIp, payload: [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "winmachub", "version": "1.0"]],
            ], sessionId: nil)
            if let err1 = err1 {
                self.deliverScreenshot(["ok": false, "error": "连接失败（\(winIp):8090）：\(err1)。若切换过网络请先点「自动探测 Win 新 IP」。"])
                return
            }
            _ = self.mcpPost(winIp: winIp, payload: ["jsonrpc": "2.0", "method": "notifications/initialized"], sessionId: sid)
            let (_, snapResp, err2) = self.mcpPost(winIp: winIp, payload: [
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "Snapshot", "arguments": ["use_vision": true, "quality": 75, "max_width": 1600, "monitor": 0]],
            ], sessionId: sid)
            if let err2 = err2 {
                self.deliverScreenshot(["ok": false, "error": err2])
                return
            }
            var imgDataUrl = ""
            var winText = ""
            if let result = snapResp?["result"] as? [String: Any],
               let content = result["content"] as? [[String: Any]] {
                for item in content {
                    let t = item["type"] as? String ?? ""
                    if t == "text", let txt = item["text"] as? String {
                        winText += txt
                    } else if t == "image", let b64 = item["data"] as? String {
                        let mime = (item["mimeType"] as? String) ?? "image/jpeg"
                        imgDataUrl = "data:\(mime);base64,\(b64)"
                    }
                }
            }
            if imgDataUrl.isEmpty && winText.isEmpty {
                self.deliverScreenshot(["ok": false, "error": "未收到画面数据"])
            } else {
                self.deliverScreenshot(["ok": true, "imageDataUrl": imgDataUrl, "windowsText": winText])
            }
        }
    }

    private func deliverScreenshot(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            self.webView.evaluateJavaScript("window.onWinScreenshot && window.onWinScreenshot(\(jsonStr));", completionHandler: nil)
        }
    }

    private func scanAndUpdateWinIpAsync() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            var candidates: [String] = []
            var seen = Set<String>()
            func addCand(_ ip: String) {
                let clean = ip.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean != "127.0.0.1", !clean.hasPrefix("169.254."), !seen.contains(clean) else { return }
                let parts = clean.split(separator: ".")
                guard parts.count == 4, parts.allSatisfy({ Int($0) != nil }) else { return }
                seen.insert(clean)
                candidates.append(clean)
            }

            let curWinIp = self.getConfiguredWinIp()
            addCand(curWinIp)

            // (a) Syncthing discovery
            let apiKey = self.getSyncthingApiKey()
            if !apiKey.isEmpty,
               let disc = self.syncGetJson("http://127.0.0.1:8384/rest/system/discovery", apiKey: apiKey) {
                let entries: [[String: Any]] = !kWinDeviceId.isEmpty
                    ? ([disc[kWinDeviceId] as? [String: Any]].compactMap { $0 })
                    : disc.values.compactMap { $0 as? [String: Any] }
                for winEntry in entries {
                    if let addrs = winEntry["addresses"] as? [String] {
                        for a in addrs {
                            if let u = URL(string: a), let host = u.host, !host.contains(":") {
                                addCand(host)
                            }
                        }
                    }
                }
            }

            // (b) ARP table on en0
            let arp = Process()
            arp.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
            arp.arguments = ["-a"]
            let pipe = Pipe()
            arp.standardOutput = pipe
            try? arp.run()
            arp.waitUntilExit()
            if let arpText = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) {
                for line in arpText.components(separatedBy: .newlines) where line.contains(" on en0") {
                    if let r1 = line.range(of: "("), let r2 = line.range(of: ")", range: r1.upperBound..<line.endIndex) {
                        addCand(String(line[r1.upperBound..<r2.lowerBound]))
                    }
                }
            }

            // (c) Subnet /24 scan around en0
            let macIp = self.getMacEn0Ip()
            let macParts = macIp.split(separator: ".")
            if macParts.count == 4 {
                let prefix = "\(macParts[0]).\(macParts[1]).\(macParts[2])"
                for i in 1...254 {
                    let ip = "\(prefix).\(i)"
                    if ip != macIp { addCand(ip) }
                }
            }

            // Concurrent probe for port 8090
            let lock = NSLock()
            var foundIp: String?
            var foundSshOnlyIp: String?
            let group = DispatchGroup()
            let sem = DispatchSemaphore(value: 48)
            for ip in candidates {
                if foundIp != nil { break }
                sem.wait()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { sem.signal(); group.leave() }
                    if self.tcpCheck(host: ip, port: 8090, timeoutMs: 450) {
                        let (_, resp, err) = self.mcpPost(winIp: ip, payload: [
                            "jsonrpc": "2.0", "id": 1, "method": "initialize",
                            "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "probe", "version": "1.0"]],
                        ], sessionId: nil)
                        if err == nil && resp != nil {
                            lock.lock()
                            if foundIp == nil { foundIp = ip }
                            lock.unlock()
                            return
                        }
                    }
                    if self.tcpCheck(host: ip, port: 22, timeoutMs: 350) {
                        lock.lock()
                        if foundSshOnlyIp == nil { foundSshOnlyIp = ip }
                        lock.unlock()
                    }
                }
            }
            group.wait()
            if foundIp == nil { foundIp = foundSshOnlyIp }

            guard let newIp = foundIp else {
                self.showToast("未在当前局域网探测到 Windows (8090)，请确认两台在同一热点/局域网", ok: false)
                self.refreshStatusAsync()
                return
            }

            self.updateMacConfigsWithWinIp(newIp)
            self.refreshKnownHosts(newIp)
            if self.tcpCheck(host: newIp, port: 8090, timeoutMs: 1000) {
                let macIpCur = self.getMacEn0Ip()
                DispatchQueue.main.async {
                    self.wasWinConnected = true
                    self.lastConnectedWinIp = newIp
                    self.consecutiveMcpFailures = 0
                }
                self.notifyBothEndsConnected(winIp: newIp, macIp: macIpCur, reason: "scan_ip", force: true)
            } else {
                self.showToast("已探测并更新 Windows IP 为 \(newIp)", ok: true)
            }
            self.refreshStatusAsync()
        }
    }

    private func updateMacConfigsWithWinIp(_ newIp: String) {
        let fm = FileManager.default
        // 1. Update ~/.ssh/config
        if let sshRaw = try? String(contentsOfFile: kSshConfigPath, encoding: .utf8) {
            try? sshRaw.write(toFile: kSshConfigPath + ".bak_hub", atomically: true, encoding: .utf8)
            var lines = sshRaw.components(separatedBy: .newlines)
            var inWin = false
            for i in 0..<lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("Host ") {
                    inWin = (t.dropFirst(5).trimmingCharacters(in: .whitespaces) == "win")
                } else if inWin && t.lowercased().hasPrefix("hostname ") {
                    lines[i] = "  HostName \(newIp)"
                }
            }
            try? lines.joined(separator: "\n").write(toFile: kSshConfigPath, atomically: true, encoding: .utf8)
            chmod(kSshConfigPath, 0o600)
        }

        // 2. Update ~/.gemini/config/mcp_config.json (preserve all other servers)
        if let d = try? Data(contentsOf: URL(fileURLWithPath: kMcpConfigPath)),
           var root = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           var servers = root["mcpServers"] as? [String: Any],
           var winRemote = servers["win-remote"] as? [String: Any],
           var args = winRemote["args"] as? [String] {
            try? fm.copyItem(atPath: kMcpConfigPath, toPath: kMcpConfigPath + ".bak_hub")
            for i in 0..<args.count {
                if args[i].hasPrefix("http://") && args[i].contains(":8090/mcp") {
                    args[i] = "http://\(newIp):8090/mcp"
                }
            }
            winRemote["args"] = args
            servers["win-remote"] = winRemote
            root["mcpServers"] = servers
            if let outData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes]) {
                try? outData.write(to: URL(fileURLWithPath: kMcpConfigPath), options: .atomic)
            }
        }
    }
}

// Single-instance check
let running = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleId)
if let other = running.first(where: { $0 != NSRunningApplication.current }) {
    other.activate(options: .activateAllWindows)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
