import UIKit

final class ViewController: UIViewController {

    private let engine = RemoteIOEngine()

    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let latencyLabel = UILabel()
    private let resultLabel = UILabel()
    private let hintLabel = UILabel()
    private let passthroughBtn = UIButton(type: .system)
    private let measureBtn = UIButton(type: .system)
    private let stopBtn = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildUI()

        engine.onMeasurement = { [weak self] ms in
            guard let self = self else { return }
            let verdict = ms < 20 ? "达标（<20ms，无感）"
                        : ms < 30 ? "勉强（20-30ms，略有错位）"
                        : "不达标（>30ms，明显拖尾）"
            self.resultLabel.text = String(format: "客观往返延迟：%.1f ms\n%@", ms, verdict)
            self.resultLabel.textColor = ms < 20 ? .systemGreen : (ms < 30 ? .systemOrange : .systemRed)
        }
    }

    private func buildUI() {
        titleLabel.text = "阶段一 · 耳返延迟验证"
        titleLabel.font = .boldSystemFont(ofSize: 20)
        titleLabel.textAlignment = .center

        statusLabel.text = "未启动"
        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center

        latencyLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        latencyLabel.numberOfLines = 0
        latencyLabel.textColor = .secondaryLabel

        resultLabel.font = .systemFont(ofSize: 16, weight: .medium)
        resultLabel.numberOfLines = 0
        resultLabel.textAlignment = .center
        resultLabel.text = "客观测量：未进行"

        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.numberOfLines = 0
        hintLabel.textColor = .secondaryLabel
        hintLabel.text = "主观：插有线耳机点「开始耳返」，说话听是否同步。\n客观：点「客观测量」，把扬声器靠近麦克风，保持安静。"

        passthroughBtn.setTitle("① 开始耳返（插有线耳机）", for: .normal)
        passthroughBtn.addTarget(self, action: #selector(startPassthrough), for: .touchUpInside)
        measureBtn.setTitle("② 客观测量（扬声器回环）", for: .normal)
        measureBtn.addTarget(self, action: #selector(startMeasure), for: .touchUpInside)
        stopBtn.setTitle("停止", for: .normal)
        stopBtn.addTarget(self, action: #selector(stop), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            titleLabel, statusLabel, latencyLabel, resultLabel,
            passthroughBtn, measureBtn, stopBtn, hintLabel
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 32)
        ])
    }

    private func refreshLatency() {
        latencyLabel.text = String(
            format: "OS 报告延迟\n输入 %.2f ms · 输出 %.2f ms · IO 缓冲 %.2f ms\n估算往返 ≈ %.1f ms",
            engine.inputLatencyMs, engine.outputLatencyMs, engine.ioBufferMs,
            engine.estimatedRoundTripMs)
    }

    @objc private func startPassthrough() {
        do {
            engine.stop()
            try engine.start(speaker: false)
            engine.passthrough = true
            statusLabel.text = "耳返运行中 · 戴有线耳机说话试试"
            refreshLatency()
        } catch {
            statusLabel.text = "启动失败：\(error)"
        }
    }

    @objc private func startMeasure() {
        do {
            engine.stop()
            try engine.start(speaker: true)
            engine.passthrough = false
            statusLabel.text = "测量中 · 保持安静，2 秒后出结果"
            resultLabel.text = "客观测量：采集中…"
            resultLabel.textColor = .secondaryLabel
            refreshLatency()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.engine.measure()
            }
        } catch {
            statusLabel.text = "启动失败：\(error)"
        }
    }

    @objc private func stop() {
        engine.stop()
        statusLabel.text = "已停止"
    }
}
