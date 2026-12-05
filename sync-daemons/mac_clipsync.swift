import AppKit
import CryptoKit
import Foundation

struct ClipPayload: Codable {
    let origin: String
    let ts: Int64
    let kind: String
    let sha256: String
    let text: String?
    let file: String?
}

func sha256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
}

func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000.0)
}

func logMsg(_ msg: String) {
    let df = ISO8601DateFormatter()
    let line = "[\(df.string(from: Date()))] \(msg)\n"
    if let d = line.data(using: .utf8) {
        FileHandle.standardOutput.write(d)
    }
}

func atomicWrite(data: Data, to targetUrl: URL) throws {
    let tmpUrl = targetUrl.appendingPathExtension("tmp")
    try data.write(to: tmpUrl, options: .atomic)
    if Darwin.rename(tmpUrl.path, targetUrl.path) != 0 {
        let code = errno
        try? FileManager.default.removeItem(at: tmpUrl)
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: nil)
    }
}

func extractLocalClipboard(pb: NSPasteboard) -> (kind: String, data: Data, text: String?, sha: String)? {
    let types = pb.types ?? []
    if types.contains(.fileURL) {
        return nil
    }
    if let text = pb.string(forType: .string), !text.isEmpty {
        if let utf8 = text.data(using: .utf8), utf8.count <= 2 * 1024 * 1024 {
            return ("text", utf8, text, sha256Hex(utf8))
        }
        return nil
    }
    if let pngData = pb.data(forType: .png), !pngData.isEmpty, pngData.count <= 15 * 1024 * 1024 {
        return ("image", pngData, nil, sha256Hex(pngData))
    }
    if let tiffData = pb.data(forType: .tiff),
       let rep = NSBitmapImageRep(data: tiffData),
       let pngData = rep.representation(using: .png, properties: [:]),
       !pngData.isEmpty,
       pngData.count <= 15 * 1024 * 1024 {
        return ("image", pngData, nil, sha256Hex(pngData))
    }
    return nil
}

let syncDirPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : (NSHomeDirectory() + "/.local/share/win-mac-clipsync")
let syncDir = URL(fileURLWithPath: syncDirPath, isDirectory: true)
try? FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)

let remoteJsonUrl = syncDir.appendingPathComponent("from_win.json")
let remotePngUrl = syncDir.appendingPathComponent("from_win.png")
let localJsonUrl = syncDir.appendingPathComponent("from_mac.json")
let localPngUrl = syncDir.appendingPathComponent("from_mac.png")

let pb = NSPasteboard.general
var lastChangeCount = pb.changeCount
var lastLocalSha = ""
if let initial = extractLocalClipboard(pb: pb) {
    lastLocalSha = initial.sha
}

var lastAppliedRemoteTs: Int64 = 0
if let d = try? Data(contentsOf: remoteJsonUrl),
   let p = try? JSONDecoder().decode(ClipPayload.self, from: d) {
    lastAppliedRemoteTs = p.ts
}

logMsg("mac_clipsync started, syncDir=\(syncDir.path), initChangeCount=\(lastChangeCount), initRemoteTs=\(lastAppliedRemoteTs)")

let decoder = JSONDecoder()
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]

while true {
    autoreleasepool {
        // 1. Check incoming from Windows
        if let jsonData = try? Data(contentsOf: remoteJsonUrl),
           let payload = try? decoder.decode(ClipPayload.self, from: jsonData),
           payload.ts > lastAppliedRemoteTs {
            if payload.sha256 == lastLocalSha {
                lastAppliedRemoteTs = payload.ts
            } else if payload.kind == "text", let text = payload.text, !text.isEmpty {
                pb.clearContents()
                pb.setString(text, forType: .string)
                lastLocalSha = payload.sha256
                lastChangeCount = pb.changeCount
                lastAppliedRemoteTs = payload.ts
                logMsg("Applied remote text ts=\(payload.ts) len=\(text.count)")
            } else if payload.kind == "image" {
                var matchedData: Data? = nil
                for attempt in 0..<5 {
                    if let imgData = try? Data(contentsOf: remotePngUrl),
                       sha256Hex(imgData) == payload.sha256 {
                        matchedData = imgData
                        break
                    }
                    if attempt < 4 {
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                }
                if let imgData = matchedData {
                    pb.clearContents()
                    pb.setData(imgData, forType: .png)
                    lastLocalSha = payload.sha256
                    lastChangeCount = pb.changeCount
                    lastAppliedRemoteTs = payload.ts
                    logMsg("Applied remote image ts=\(payload.ts) bytes=\(imgData.count)")
                } else {
                    logMsg("Waiting for from_win.png to match sha256 for ts=\(payload.ts)")
                }
            } else {
                lastAppliedRemoteTs = payload.ts
            }
        }

        // 2. Check local Mac clipboard changes
        let curCount = pb.changeCount
        if curCount != lastChangeCount {
            lastChangeCount = curCount
            if let item = extractLocalClipboard(pb: pb), item.sha != lastLocalSha {
                lastLocalSha = item.sha
                let ts = nowMs()
                do {
                    if item.kind == "text", let text = item.text {
                        let out = ClipPayload(origin: "mac", ts: ts, kind: "text", sha256: item.sha, text: text, file: nil)
                        let data = try encoder.encode(out)
                        try atomicWrite(data: data, to: localJsonUrl)
                        logMsg("Published local text ts=\(ts) len=\(text.count)")
                    } else if item.kind == "image" {
                        try atomicWrite(data: item.data, to: localPngUrl)
                        let out = ClipPayload(origin: "mac", ts: ts, kind: "image", sha256: item.sha, text: nil, file: "from_mac.png")
                        let data = try encoder.encode(out)
                        try atomicWrite(data: data, to: localJsonUrl)
                        logMsg("Published local image ts=\(ts) bytes=\(item.data.count)")
                    }
                } catch {
                    logMsg("Failed to publish local clipboard: \(error)")
                }
            }
        }
    }
    Thread.sleep(forTimeInterval: 0.25)
}
