import Foundation

/// 本机 MP3 编码（内置 LAME 3.100 编码器子集，48k 单声道，默认 128kbps）
/// 用于「已录」混音导出与分享，保证分享出去的音频文件就是 .mp3。
enum MP3Encoder {

    /// 把 48k 单声道 Float32 采样（-1.0 ~ 1.0）编码成 MP3 文件。
    /// - Parameters:
    ///   - samples: 单声道 PCM 采样
    ///   - sampleRate: 采样率（默认 48000）
    ///   - bitrate: 码率 kbps（默认 128）
    ///   - url: 输出 .mp3 路径
    @discardableResult
    static func encode(samples: [Float],
                       sampleRate: Int = 48000,
                       bitrate: Int = 128,
                       to url: URL) -> Bool {
        guard !samples.isEmpty, sampleRate >= 8000 else { return false }
        guard let gf = lame_init() else { return false }
        defer { lame_close(gf) }

        lame_set_in_samplerate(gf, Int32(sampleRate))
        lame_set_out_samplerate(gf, Int32(sampleRate))
        lame_set_num_channels(gf, 1)
        lame_set_mode(gf, MONO)
        lame_set_brate(gf, Int32(bitrate))
        lame_set_quality(gf, 2)
        lame_set_write_id3tag_automatic(gf, 0)
        if lame_init_params(gf) < 0 { return false }

        // LAME 官方建议缓冲：1.25 * 采样数 + 7200
        let capacity = Int(Double(samples.count) * 1.25) + 7200
        var out = [UInt8](repeating: 0, count: capacity)
        var total = 0
        var ok = true
        let chunk = 8192

        samples.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else {
                    ok = false
                    return
                }
                var idx = 0
                while idx < samples.count {
                    let n = min(chunk, samples.count - idx)
                    let p = srcBase + idx
                    let written = lame_encode_buffer_ieee_float(
                        gf, p, p, Int32(n), dstBase + total, Int32(capacity - total))
                    if written < 0 {
                        ok = false
                        break
                    }
                    total += Int(written)
                    idx += n
                }
                if ok {
                    let flushed = lame_encode_flush(
                        gf, dstBase + total, Int32(capacity - total))
                    if flushed < 0 {
                        ok = false
                    } else {
                        total += Int(flushed)
                    }
                }
            }
        }

        guard ok, total > 0 else { return false }
        let data = Data(out.prefix(total))
        try? FileManager.default.removeItem(at: url)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
