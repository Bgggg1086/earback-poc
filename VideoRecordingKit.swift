import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import UIKit

// ============================================================================
// VideoRecordingKit.swift
// 录像功能：演唱时录制「视频画面 + 混音后音频（伴奏 + 你的人声 + 音效链）」
//
// 需求对应：
//   · 图1「录制视频」入口
//   · 录像时演唱也可选音效（复用同一套 VocalChainConfig / 音效预设）
//
// 架构：
//   · 画面：AVCaptureSession（前置摄像头）+ AVCaptureVideoDataOutput 预览
//   · 声音：AVAssetWriterInputAudio 写入「伴奏 + 人声」混音后的 PCM
//     —— 复用 VocalDSPChain 的实时处理，音效选择立即生效
//   · 输出：MP4（H.264 视频 + AAC 音频），存到 Documents/Singing/videos/
//
// ⚠️ 真机验证项见文件末尾。
// ============================================================================

final class VideoRecordingSession: NSObject {

    private let captureSession = AVCaptureSession()
    private var videoInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private var previewLayer: AVCaptureVideoPreviewLayer?

    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var audioAdapter: AVAssetWriterInputPixelBufferAdaptor?  // 占位（音频用 CMSampleBuffer 直接写）
    private var writing = false
    private var startTime: CMTime?

    /// 录像使用的音效链（与演唱/耳返共用同一套配置）
    let dsp = VocalDSPChain()
    private(set) var outputURL: URL?

    var onStatus: ((String) -> Void)?

    // MARK: - 权限与准备

    /// 请求相机 + 麦克风权限
    static func requestPermissions(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            AudioIO.requestMic { micOK in
                completion(micOK)
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { AudioIO.requestMic { completion($0) } }
                    else { completion(false) }
                }
            }
        default:
            completion(false)
        }
    }

    /// 准备摄像头 + 预览层
    func preparePreview(in view: UIView) {
        captureSession.sessionPreset = .high
        guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: cam) else { return }
        videoInput = input
        if captureSession.canAddInput(input) { captureSession.addInput(input) }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "melody.video.capture"))
        if captureSession.canAddOutput(videoOutput) { captureSession.addOutput(videoOutput) }
        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        previewLayer = layer
        DispatchQueue.global(qos: .userInitiated).async { self.captureSession.startRunning() }
    }

    /// 应用音效配置（录像时点音效卡即时生效）
    func apply(config: VocalChainConfig) { dsp.apply(config: config) }

    // MARK: - 开始 / 停止录像

    func startRecording() throws {
        VideoRecordingSession.ensureDir()
        let url = VideoRecordingSession.videoURL(takeId: UUID().uuidString)
        outputURL = url
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        let w = UIScreen.main.bounds.width * UIScreen.main.scale
        let h = UIScreen.main.bounds.height * UIScreen.main.scale
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(w),
            AVVideoHeightKey: Int(h)
        ]
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vi.expectsMediaDataInRealTime = true
        guard writer.canAdd(vi) else { throw NSError(domain: "video", code: -1) }
        writer.add(vi)
        videoWriterInput = vi

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000
        ]
        let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        ai.expectsMediaDataInRealTime = true
        guard writer.canAdd(ai) else { throw NSError(domain: "audio", code: -2) }
        writer.add(ai)
        audioWriterInput = ai

        guard writer.startWriting() else { throw NSError(domain: "writer", code: -3) }
        writer.startSession(atSourceTime: .zero)
        assetWriter = writer
        writing = true
        startTime = nil
        onStatus?("录像中 · 音效已套用")
    }

    /// 写入一帧麦克风 PCM（已混音伴奏+人声+音效的最终立体声）
    /// - Note: 由演唱页的音频回调把混音结果喂进来；这里只做 CMSampleBuffer 封装与写盘。
    func writeAudio(_ samplesL: [Float], _ samplesR: [Float], sampleRate: Double = 48000) {
        guard writing, let input = audioWriterInput, input.isReadyForMoreMediaData else { return }
        let n = min(samplesL.count, samplesR.count)
        guard n > 0 else { return }
        var interleaved = [Float](repeating: 0, count: n * 2)
        for i in 0..<n { interleaved[i * 2] = samplesL[i]; interleaved[i * 2 + 1] = samplesR[i] }
        guard let buf = CMSampleBufferUtils.makeAudioSampleBuffer(interleaved, channels: 2, sampleRate: sampleRate) else { return }
        input.append(buf)
    }

    func stopRecording(completion: @escaping (URL?) -> Void) {
        writing = false
        videoWriterInput?.markAsFinished()
        audioWriterInput?.markAsFinished()
        guard let writer = assetWriter else { completion(nil); return }
        writer.finishWriting {
            DispatchQueue.main.async { completion(self.outputURL) }
        }
        captureSession.stopRunning()
    }

    /// 把混音后的音频（伴奏+人声+音效，由 ExportKit.renderMix 生成）合成进视频。
    /// 用 AVAssetComposition 做音画合成，输出到 最终_<name>.mp4。
    func muxAudio(audioURL: URL, completion: @escaping (URL?) -> Void) {
        guard let videoURL = outputURL else { completion(nil); return }
        let mix = AVMutableComposition()
        let videoAsset = AVAsset(url: videoURL)
        let audioAsset = AVAsset(url: audioURL)
        guard let vTrack = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let aTrack = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let srcV = videoAsset.tracks(withMediaType: .video).first,
              let srcA = audioAsset.tracks(withMediaType: .audio).first else { completion(nil); return }
        let duration = videoAsset.duration
        do {
            try vTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: srcV, at: .zero)
            try aTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: srcA, at: .zero)
        } catch { completion(nil); return }
        // 视频图层方向对齐：按源视频 preferredTransform 构造 videoComposition（AVMutableComposition 没有 layers 属性）
        let transform = srcV.preferredTransform
        let transformed = srcV.naturalSize.applying(transform)
        let renderSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        if renderSize.width > 0, renderSize.height > 0 {
            let vc = AVMutableVideoComposition()
            vc.frameDuration = CMTime(value: 1, timescale: 30)
            vc.renderSize = renderSize
            let inst = AVMutableVideoCompositionInstruction()
            inst.timeRange = CMTimeRange(start: .zero, duration: duration)
            let li = AVMutableVideoCompositionLayerInstruction(assetTrack: vTrack)
            li.setTransform(transform, at: .zero)
            inst.layerInstructions = [li]
            vc.instructions = [inst]
            exportComposition(mix, videoComposition: vc, completion: completion)
        } else {
            exportComposition(mix, videoComposition: nil, completion: completion)
        }
    }

    private func exportComposition(_ composition: AVMutableComposition,
                                   videoComposition: AVMutableVideoComposition?,
                                   completion: @escaping (URL?) -> Void) {
        guard let src = outputURL else { completion(nil); return }
        let finalURL = src.deletingLastPathComponent()
            .appendingPathComponent("最终_" + src.lastPathComponent)
        let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        exporter?.outputURL = finalURL
        exporter?.outputFileType = .mp4
        exporter?.videoComposition = videoComposition
        exporter?.shouldOptimizeForNetworkUse = true
        exporter?.exportAsynchronously {
            DispatchQueue.main.async {
                completion(exporter?.status == .completed ? finalURL : nil)
            }
        }
    }

    // MARK: - 路径
    static func ensureDir() {
        let d = documentsVideosDir()
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }
    static func documentsVideosDir() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Singing/videos", isDirectory: true)
    }
    static func videoURL(takeId: String) -> URL {
        documentsVideosDir().appendingPathComponent("video_\(takeId).mp4")
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
extension VideoRecordingSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard writing, let input = videoWriterInput, input.isReadyForMoreMediaData else { return }
        if startTime == nil { startTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer) }
        input.append(sampleBuffer)
    }
}

// MARK: - CMSampleBuffer 构造工具
private enum CMSampleBufferUtils {
    static func makeAudioSampleBuffer(_ samples: [Float], channels: Int, sampleRate: Double) -> CMSampleBuffer? {
        let n = samples.count / channels
        // 交错立体声（L,R,L,R...）：不设 nonInterleaved，bytesPerFrame = 4*channels
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMFormatDescription?
        let fmtStatus = withUnsafePointer(to: &asbd) { asbdPtr in
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: asbdPtr, layoutSize: 0,
                layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                formatDescriptionOut: &format)
        }
        guard fmtStatus == noErr, let fmt = format else { return nil }

        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        // 由 CMBlockBuffer 自己分配并持有内存（不能借用临时数组指针：闭包返回后内存即失效）
        let blkStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: byteCount, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: CMBlockBufferFlags(), blockBufferOut: &block)
        guard blkStatus == kCMBlockBufferNoErr, let bb = block else { return nil }
        let copyStatus: OSStatus = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress, byteCount > 0 else { return kCMBlockBufferNoErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb,
                                                 offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(sampleRate)),
            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sbuf: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(allocator: nil, dataBuffer: bb,
            formatDescription: fmt, sampleCount: n, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sbuf)
        guard sbStatus == noErr else { return nil }
        return sbuf
    }
}

// MARK: - 麦克风权限（复用现有方法；若项目已有同名实现可删除此处）
extension AudioIO {
    static func requestMic(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { completion($0) }
        default: completion(false)
        }
    }
}

// ============================================================================
// 本地验证清单
// ----------------------------------------------------------------------------
// [ ] 相机权限：首次点「录制视频」是否正常弹相机+麦克风授权
// [ ] 预览：前置摄像头预览方向、镜像是否正确
// [ ] 音视频同步：录一段说话，检查口型与声音是否对齐
// [ ] 音效生效：录像时切换混响/EQ，回放视频是否听到差异
// [ ] 外放回声：外放录视频是否有伴奏二次采集（建议插耳机录）
// [ ] 格式兼容：导出 MP4 能否在相册/微信正常播放
// [ ] 性能：录像+实时DSP+评分同时跑，是否发热掉帧（iPhone 真机测）
// ============================================================================
