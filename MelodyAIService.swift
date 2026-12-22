import Foundation

// ============================================================================
// MelodyAIService.swift
// 端上 → 云端 Python AI 分析服务的封装
//
// 职责边界（架构关键）：
//   ✅ 本类只在「离线 / 准实时」阶段调用：
//      - 唱完生成作品时（智能音效、自适应混响、修音）
//      - 用户点「AI调音」「NL调音」时
//   ❌ 绝不在 RemoteIO 音频回调里调用（网络/模型/分配都禁止）
//   云端返回 VocalChainConfig（JSON），端上解码后交给 VocalDSPChain.apply()
//   实时执行永远由端上 DSP 引擎负责，AI 不碰实时音频流。
// ============================================================================

final class MelodyAIService {

    static let shared = MelodyAIService()
    private init() {}

    /// 云端 AI 分析服务根地址（与曲库同域，走 /ai 前缀；部署见技术方案文档）
    /// 本地调试可改成 http://127.0.0.1:8099
    private var aiBase: String {
        let v = UserDefaults.standard.string(forKey: "ai_base") ?? ""
        return (v.isEmpty ? ServerConfig.base : v).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 通用 POST（multipart 上传音频 / JSON 请求）

    private func post(path: String, json: [String: Any], completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: aiBase + path) else { completion(nil); return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 30
        req.httpBody = try? JSONSerialization.data(withJSONObject: json)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            guard err == nil, let d = data,
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else { completion(nil); return }
            completion(d)
        }.resume()
    }

    /// 上传音频文件（WAV/CAF），返回响应 Data
    private func upload(path: String, fileURL: URL, fields: [String: String],
                        completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: aiBase + path) else { completion(nil); return }
        let boundary = "----MelodyBoundary\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120
        var body = Data()
        func append(_ s: String) { if let d = s.data(using: .utf8) { body.append(d) } }
        for (k, v) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(k)\"\r\n\r\n")
            append("\(v)\r\n")
        }
        let fname = fileURL.lastPathComponent
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"audio\"; filename=\"\(fname)\"\r\n")
        append("Content-Type: application/octet-stream\r\n\r\n")
        if let f = try? Data(contentsOf: fileURL) { body.append(f) }
        append("\r\n--\(boundary)--\r\n")
        req.httpBody = body
        URLSession.shared.uploadTask(with: req, from: body) { data, resp, err in
            guard err == nil, let d = data,
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else { completion(nil); return }
            completion(d)
        }.resume()
    }

    // MARK: - ① 智能音效：清唱片段特征 → 推荐 EQ+压缩+混响

    /// - Parameter vocalURL: 清唱片段（建议 8~15 秒）
    /// 云端分析基频/共振峰/动态范围/齿音 → 返回完整 VocalChainConfig（smartSoundID="smart"）
    func recommendSmartSound(vocalURL: URL, completion: @escaping (VocalChainConfig?, VocalFeatures?) -> Void) {
        upload(path: "/ai/recommend", fileURL: vocalURL, fields: [:]) { data in
            guard let data = data,
                  let obj = try? JSONDecoder().decode(AIRecommendResponse.self, from: data)
            else { completion(nil, nil); return }
            completion(obj.config, obj.features)
        }
    }

    // MARK: - ② 自适应混响：伴奏频谱密度 + 节奏 → 逐句混响曲线

    /// - Parameter lineCount: 歌词句数（决定曲线长度）
    /// 云端分析伴奏 BPM 与频谱密度，主歌收小、副歌加大，返回每句强度系数
    func adaptiveReverb(accURL: URL, lineCount: Int,
                        completion: @escaping (AdaptiveReverbCurve?) -> Void) {
        upload(path: "/ai/adaptive_reverb", fileURL: accURL,
               fields: ["line_count": "\(lineCount)"]) { data in
            guard let data = data,
                  let curve = try? JSONDecoder().decode(AdaptiveReverbCurve.self, from: data)
            else { completion(nil); return }
            completion(curve)
        }
    }

    // MARK: - ③ 修音与对齐：生成修音版 + 原声版两个文件

    /// 云端离线修音（音准微调 + 节奏对齐），返回两个可播放文件 URL。
    /// 端上默认用修音版，用户可切到原声版对比。
    func tuneVocal(vocalURL: URL, params: TuneParams,
                   completion: @escaping (TuneResult?) -> Void) {
        guard let pj = try? JSONEncoder().encode(params),
              let ps = String(data: pj, encoding: .utf8) else { completion(nil); return }
        upload(path: "/ai/tune", fileURL: vocalURL, fields: ["params": ps]) { data in
            guard let data = data,
                  let r = try? JSONDecoder().decode(TuneResult.self, from: data)
            else { completion(nil); return }
            completion(r)
        }
    }

    // MARK: - ④ 自然语言调音：口语 → 参数

    /// "像在浴室里唱" / "帮我调亮一点" → 云端 Agent 映射为具体混响/均衡/压缩参数
    func naturalLanguageTune(text: String, current: VocalChainConfig,
                             completion: @escaping (VocalChainConfig?, String?) -> Void) {
        guard let cj = try? JSONEncoder().encode(current),
              let cs = String(data: cj, encoding: .utf8) else { completion(nil, nil); return }
        post(path: "/ai/nl_tune", json: ["text": text, "current_json": cs]) { data in
            guard let data = data,
                  let obj = try? JSONDecoder().decode(NLTuneResponse.self, from: data)
            else { completion(nil, nil); return }
            completion(obj.config, obj.reply)
        }
    }

    // MARK: - ⑤ 音准/节奏分析（评分增强，可选）

    /// 逐句音准偏差与节奏偏移分析，用于「教练报告」与逐句分数
    func analyzePitch(vocalURL: URL, lrc: String,
                      completion: @escaping (PitchAnalysis?) -> Void) {
        upload(path: "/ai/pitch_analysis", fileURL: vocalURL, fields: ["lrc": lrc]) { data in
            guard let data = data,
                  let r = try? JSONDecoder().decode(PitchAnalysis.self, from: data)
            else { completion(nil); return }
            completion(r)
        }
    }
}

// MARK: - 响应模型

struct AIRecommendResponse: Codable {
    let config: VocalChainConfig
    let features: VocalFeatures
    let explain: String?     // 给用户的"为什么推荐这套"文案
}

struct TuneResult: Codable {
    let tunedURL: String     // 修音版（相对路径或完整 URL）
    let rawURL: String       // 原声版
    let pitchFixedNotes: Int // 修正的音符数（UI 展示）
    let rhythmFixedMs: Int   // 节奏对齐毫秒数
}

struct NLTuneResponse: Codable {
    let config: VocalChainConfig
    let reply: String        // Agent 的自然语言回复（如"已调成浴室混响+提亮高频"）
}

struct PitchAnalysis: Codable {
    struct Line: Codable {
        let index: Int
        let pitchAccuracy: Float   // 0~1
        let rhythmOffsetMs: Float
        let suggestion: String?
    }
    let lines: [Line]
    let overallScore: Int
    let keyRoot: Int
}
