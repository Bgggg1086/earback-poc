import Foundation
import UIKit

/// 导出格式：MP3 128K（带 ID3 标题/歌手/封面）与 WAV 无损（48kHz 16bit）
enum ExportFormat: String {
    case mp3 = "MP3 128K"
    case wav = "WAV 无损"

    var ext: String { self == .mp3 ? "mp3" : "wav" }
    var folderName: String { self == .mp3 ? "mp3_128k" : "wav_lossless" }
    var hint: String { self == .mp3 ? "体积小，直接分享给朋友（内嵌封面与歌名）" : "48kHz / 16bit 无损，适合收藏与后期" }
}


/// 一次导出的三件套：音频 + LRC 歌词 + 封面 JPG（分享时一起发出）
struct ExportResult {
    let audio: URL
    let lrc: URL
    let cover: URL
    var shareItems: [URL] { [audio, lrc, cover] }
}

enum ExportKit {

    static func safeName(_ s: String) -> String {
        var out = ""
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        for ch in s.unicodeScalars {
            if bad.contains(ch) { out.append("_") } else { out.unicodeScalars.append(ch) }
        }
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "singing" : String(t.prefix(60))
    }

    /// 按当前调音参数离线渲染混音（与耳返同一条 FX 链：预设混响 + 音色 + 双音量 + 软限幅）
    static func renderMix(accURL: URL?, vocal: [Float], preset: FXPreset, wet: Float, voiceVol: Float, accVol: Float) -> [Float] {
        guard !vocal.isEmpty else { return [] }
        let fx = VocalFXProcessor()
        let voc = fx.render(samples: vocal, preset: preset, wetOverride: wet)
        let acc: [Float] = accURL.flatMap { AudioIO.readMono48k(url: $0) } ?? []
        let n = max(voc.count, acc.count)
        guard n > 0 else { return [] }
        var mix = [Float](repeating: 0, count: n)
        let vv = max(0, min(1.5, voiceVol))
        let av = max(0, min(1.0, accVol))
        for i in 0..<voc.count { mix[i] += voc[i] * vv }
        for i in 0..<acc.count { mix[i] += acc[i] * av }
        for i in 0..<n { mix[i] = tanh(mix[i]) }
        return mix
    }

    // MARK: - WAV 无损（48kHz / 16bit 单声道）

    static func writeWAV(_ samples: [Float], to url: URL) -> Bool {
        guard !samples.isEmpty else { return false }
        var data = Data(capacity: 44 + samples.count * 2)
        func le32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        func le16(_ v: UInt16) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        let sr: UInt32 = 48000
        let dataSize = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        le32(36 + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        le32(16)
        le16(1)              // PCM
        le16(1)              // mono
        le32(sr)
        le32(sr * 2)         // byte rate
        le16(2)              // block align
        le16(16)             // bits
        data.append(contentsOf: Array("data".utf8))
        le32(dataSize)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let v = max(-1.0, min(0.9999, samples[i]))
            pcm[i] = Int16(v * 32767.0)
        }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        try? FileManager.default.removeItem(at: url)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - ID3v2.3（标题 / 歌手 / 专辑 / 内嵌封面 APIC）

    private static func be32(_ v: Int) -> [UInt8] {
        return [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func id3Frame(_ id: String, _ payload: Data) -> Data {
        var f = Data()
        f.append(contentsOf: Array(id.utf8))
        f.append(contentsOf: be32(payload.count))
        f.append(contentsOf: [0, 0])
        f.append(payload)
        return f
    }

    /// 文本帧：编码 1 = UTF-16 + BOM（中文兼容性最好）
    private static func textFrame(_ id: String, _ text: String) -> Data {
        var p = Data()
        p.append(1)
        p.append(contentsOf: [0xFF, 0xFE])
        for u in text.utf16 {
            p.append(UInt8(u & 0xFF))
            p.append(UInt8((u >> 8) & 0xFF))
        }
        return id3Frame(id, p)
    }

    /// 封面帧：encoding 0 + MIME image/jpeg + 类型 3（正面封面）+ 空描述 + JPEG 数据
    private static func apicFrame(_ jpeg: Data) -> Data {
        var p = Data()
        p.append(0)
        p.append(contentsOf: Array("image/jpeg".utf8))
        p.append(0)
        p.append(3)
        p.append(0)
        p.append(jpeg)
        return id3Frame("APIC", p)
    }

    /// LAME 编码 MP3 后前置 ID3v2.3 标签（封面、歌名、歌手写进文件本身）
    static func writeMP3(_ samples: [Float], to url: URL, bitrate: Int = 128, title: String, artist: String, cover: Data?) -> Bool {
        guard !samples.isEmpty else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent("id3tmp_\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard MP3Encoder.encode(samples: samples, sampleRate: 48000, bitrate: bitrate, to: tmp) else { return false }
        guard let audio = try? Data(contentsOf: tmp), !audio.isEmpty else { return false }

        var frames = Data()
        frames.append(textFrame("TIT2", title.isEmpty ? "Singing" : title))
        frames.append(textFrame("TPE1", artist.isEmpty ? "Singing" : artist))
        frames.append(textFrame("TALB", "Singing 翻唱"))
        frames.append(textFrame("TSSE", "Singing Studio (LAME 3.100)"))
        if let c = cover, !c.isEmpty {
            frames.append(apicFrame(c))
        }
        var tag = Data()
        tag.append(contentsOf: Array("ID3".utf8))
        tag.append(contentsOf: [3, 0, 0])
        tag.append(contentsOf: be32(frames.count))
        tag.append(frames)
        tag.append(audio)
        try? FileManager.default.removeItem(at: url)
        do {
            try tag.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - LRC 歌词

    static func lrcText(meta: TakeMeta) -> String {
        var out = "[ti:\(meta.title)]\n[ar:\(meta.artist)]\n[al:Singing 翻唱]\n[by:Singing]\n"
        let raw = (meta.lyricRaw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            out += raw
            if !raw.hasSuffix("\n") { out += "\n" }
            return out
        }
        let ls = LRC.parse(meta.lyricRaw ?? "")
        for l in ls {
            let m = Int(l.time) / 60
            let s = l.time - Double(m * 60)
            out += String(format: "[%02d:%05.2f]%@\n", m, s, l.text)
        }
        return out
    }

    // MARK: - 作品文案模板

    static func defaultCaption(_ meta: TakeMeta) -> String {
        return "听我为你吟唱的《\(meta.title)》，愿音乐为你的生活添彩。"
    }

    static func captionTemplates(title: String, artist: String) -> [String] {
        return [
            "听我为你吟唱的《\(title)》，愿音乐为你的生活添彩。",
            "《\(title)》- 用自己的方式，再唱一遍。",
            "翻唱 \(artist)《\(title)》，这一版只属于我。",
            "耳机里循环过一千遍，终于唱出了我的版本：《\(title)》。",
            "把《\(title)》唱给懂的人听。",
            "Singing 作品：《\(title)》翻唱自 \(artist)。"
        ]
    }

    // MARK: - 作品封面（1024x1024 JPEG：渐变底 + 装饰圆 + 歌名 / 歌手 / Singing 标识）

    static func coverJPEG(title: String, artist: String, size: CGFloat = 1024) -> Data? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let img = UIGraphicsImageRenderer(size: rect.size, format: fmt).image { rc in
            let c = rc.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()
            let cols = [
                UIColor(red: 0.10, green: 0.07, blue: 0.26, alpha: 1).cgColor,
                UIColor(red: 0.33, green: 0.16, blue: 0.52, alpha: 1).cgColor,
                UIColor(red: 0.86, green: 0.34, blue: 0.62, alpha: 1).cgColor
            ] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.55, 1]) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: size, y: size), options: [])
            }
            // 两个半透明装饰圆（模拟声波光斑）
            c.setFillColor(UIColor(white: 1, alpha: 0.07).cgColor)
            c.fillEllipse(in: CGRect(x: size * 0.58, y: -size * 0.18, width: size * 0.72, height: size * 0.72))
            c.fillEllipse(in: CGRect(x: -size * 0.22, y: size * 0.62, width: size * 0.62, height: size * 0.62))
            // 细圆环
            c.setStrokeColor(UIColor(white: 1, alpha: 0.16).cgColor)
            c.setLineWidth(size * 0.006)
            let ring = CGRect(x: size * 0.20, y: size * 0.20, width: size * 0.60, height: size * 0.60)
            c.strokeEllipse(in: ring)
            // 顶部小标
            drawText("SINGING", in: CGRect(x: 0, y: size * 0.115, width: size, height: size * 0.06),
                     font: .systemFont(ofSize: size * 0.040, weight: .heavy), color: UIColor(white: 1, alpha: 0.78), kern: size * 0.014)
            // 主标题
            let brief = title.count > 9 ? String(title.prefix(9)) : title
            drawText(brief, in: CGRect(x: size * 0.08, y: size * 0.36, width: size * 0.84, height: size * 0.16),
                     font: .systemFont(ofSize: size * 0.108, weight: .heavy), color: .white, kern: 0)
            // 歌手
            drawText(artist, in: CGRect(x: size * 0.1, y: size * 0.545, width: size * 0.8, height: size * 0.08),
                     font: .systemFont(ofSize: size * 0.050, weight: .medium), color: UIColor(white: 1, alpha: 0.88), kern: 0)
            // 分隔线
            c.setFillColor(UIColor(white: 1, alpha: 0.45).cgColor)
            c.fill(CGRect(x: size * 0.44, y: size * 0.655, width: size * 0.12, height: size * 0.004))
            // 底部文案
            drawText("翻唱作品", in: CGRect(x: 0, y: size * 0.70, width: size, height: size * 0.06),
                     font: .systemFont(ofSize: size * 0.036, weight: .semibold), color: UIColor(white: 1, alpha: 0.82), kern: size * 0.006)
        }
        return img.jpegData(compressionQuality: 0.9)
    }

    private static func drawText(_ s: String, in r: CGRect, font: UIFont, color: UIColor, kern: CGFloat) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p, .kern: kern]
        let ns = s as NSString
        let sz = ns.size(withAttributes: attrs)
        let y = r.midY - sz.height / 2
        ns.draw(in: CGRect(x: r.minX, y: y, width: r.width, height: sz.height + 4), withAttributes: attrs)
    }

    // MARK: - 导出主入口

    /// 本地导出目录：Documents/Singing/exports/<mp3_128k|wav_lossless>/
    static func exportDir() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Singing/exports", isDirectory: true)
    }

    /// 按所选格式导出三件套（音频 + LRC + 封面）。音频按当前调音参数离线混音，与耳返同一条 FX 链。
    static func export(meta: TakeMeta, vocal: [Float], accURL: URL?, format: ExportFormat,
                       preset: FXPreset, wet: Float, voiceVol: Float, accVol: Float,
                       to dir: URL? = nil) -> ExportResult? {
        guard !vocal.isEmpty else { return nil }
        let mix = renderMix(accURL: accURL, vocal: vocal, preset: preset, wet: wet, voiceVol: voiceVol, accVol: accVol)
        guard !mix.isEmpty else { return nil }
        let outDir = (dir ?? exportDir()).appendingPathComponent(format.folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let base = safeName("\(meta.title)-\(meta.artist)")
        let audio = outDir.appendingPathComponent("\(base).\(format.ext)")
        let lrc = outDir.appendingPathComponent("\(base).lrc")
        let cover = outDir.appendingPathComponent("\(base).jpg")
        let cov = coverJPEG(title: meta.title, artist: meta.artist)
        if let c = cov { try? c.write(to: cover, options: .atomic) }
        let okAudio: Bool
        switch format {
        case .mp3:
            okAudio = writeMP3(mix, to: audio, bitrate: 128, title: meta.title, artist: meta.artist, cover: cov)
        case .wav:
            okAudio = writeWAV(mix, to: audio)
        }
        guard okAudio else { return nil }
        try? lrcText(meta: meta).write(to: lrc, atomically: true, encoding: .utf8)
        return ExportResult(audio: audio, lrc: lrc, cover: cover)
    }
}
