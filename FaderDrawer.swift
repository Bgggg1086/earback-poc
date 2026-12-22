import UIKit

/// 返听调音抽屉（半屏 sheet）：16 款免费预设 + 混响湿度 + 耳返音量 + 伴奏音量，拖动即生效
final class FaderDrawerViewController: UIViewController {

    var onPreset: ((FXPreset, Float?) -> Void)?
    var onWet: ((Float) -> Void)?
    var onEarVol: ((Float) -> Void)?
    var onAccVol: ((Float) -> Void)?
    var onVoiceVol: ((Float) -> Void)?
    /// T2-4 升降调：半音数 -6...+6；录制中回调为 nil（Player 端禁用）
    var onKeyChange: ((Int) -> Void)?
    private let keySegment = UISegmentedControl(items: ["-2", "-1", "原调", "+1", "+2"])
    private var keyValues = [-2, -1, 0, 1, 2]

    private var presetButtons: [UIButton] = []
    private let wetSlider = UISlider()
    private let wetValueLabel = UILabel()
    private let earSlider = UISlider()
    private let earValueLabel = UILabel()
    private let accSlider = UISlider()
    private let accValueLabel = UILabel()
    private let voiceSlider = UISlider()
    private let voiceValueLabel = UILabel()
    private let scroll = UIScrollView()
    private let root = UIStackView()

    private var selectedId: String = FXPresetStore.selectedId

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme2.bgCard
        buildUI()
        refreshSelection()
    }

    private func buildUI() {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        root.axis = .vertical
        root.spacing = 12
        root.isLayoutMarginsRelativeArrangement = true
        root.layoutMargins = UIEdgeInsets(top: 20, left: 16, bottom: 28, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        let title = UILabel()
        title.text = "返听调音"
        title.font = .systemFont(ofSize: 20, weight: .bold)
        root.addArrangedSubview(title)

        let sub = UILabel()
        sub.text = "16 款免费预设（无 VIP 锁）· 边录边实时混音：听到的 = 录到的 = 分享的；伴奏/人声音量拖动即生效"
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = Theme2.textSecondary
        sub.numberOfLines = 2
        root.addArrangedSubview(sub)

        // 预设网格：4 列 x 4 行
        let all = FXPresetStore.all
        var i = 0
        while i < all.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            for j in 0..<4 {
                let idx = i + j
                guard idx < all.count else {
                    let pad = UIView()
                    row.addArrangedSubview(pad)
                    continue
                }
                let p = all[idx]
                let b = UIButton(type: .system)
                b.tag = idx
                b.setTitle("\(p.name)\n\(p.tag)", for: .normal)
                b.titleLabel?.numberOfLines = 2
                b.titleLabel?.textAlignment = .center
                b.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
                b.layer.cornerRadius = 10
                b.layer.cornerCurve = .continuous
                b.layer.borderWidth = 1
                b.heightAnchor.constraint(equalToConstant: 46).isActive = true
                b.addTarget(self, action: #selector(presetTapped(_:)), for: .touchUpInside)
                presetButtons.append(b)
                row.addArrangedSubview(b)
            }
            root.addArrangedSubview(row)
            i += 4
        }

        let sep = UIView()
        sep.backgroundColor = .separator
        sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        root.addArrangedSubview(sep)

        // 滑杆行
        let wet0 = FXPresetStore.effectiveWet
        root.addArrangedSubview(makeSliderRow("混响湿度", slider: wetSlider, valueLabel: wetValueLabel,
                                              min: 0, max: 1, value: wet0, action: #selector(wetChanged)))
        root.addArrangedSubview(makeSliderRow("耳返音量", slider: earSlider, valueLabel: earValueLabel,
                                              min: 0, max: EarbackPrefs.maxVolume, value: EarbackPrefs.volume, action: #selector(earChanged)))
        root.addArrangedSubview(makeSliderRow("伴奏音量", slider: accSlider, valueLabel: accValueLabel,
                                              min: 0, max: 1, value: MixPrefs.accVol, action: #selector(accChanged)))
        root.addArrangedSubview(makeSliderRow("人声音量", slider: voiceSlider, valueLabel: voiceValueLabel,
                                              min: 0, max: 1.5, value: MixPrefs.voiceVol, action: #selector(voiceChanged)))

        // T2-4 升降调
        let keyTitle = UILabel()
        keyTitle.text = "升降调"
        keyTitle.font = .systemFont(ofSize: 14, weight: .medium)
        keyTitle.widthAnchor.constraint(equalToConstant: 64).isActive = true
        keySegment.selectedSegmentIndex = 2
        keySegment.addTarget(self, action: #selector(keyChanged(_:)), for: .valueChanged)
        let keyRow = UIStackView(arrangedSubviews: [keyTitle, keySegment])
        keyRow.axis = .horizontal
        keyRow.spacing = 8
        keyRow.alignment = .center
        root.addArrangedSubview(keyRow)
    }

    @objc private func keyChanged(_ seg: UISegmentedControl) {
        guard seg.selectedSegmentIndex >= 0, seg.selectedSegmentIndex < keyValues.count else { return }
        onKeyChange?(keyValues[seg.selectedSegmentIndex])
    }

    private func makeSliderRow(_ title: String, slider: UISlider, valueLabel: UILabel,
                               min: Float, max: Float, value: Float, action: Selector) -> UIStackView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 14, weight: .medium)
        lbl.widthAnchor.constraint(equalToConstant: 64).isActive = true
        slider.minimumValue = min
        slider.maximumValue = max
        slider.value = value
        slider.minimumTrackTintColor = Theme.accent
        slider.addTarget(self, action: action, for: .valueChanged)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = Theme2.textSecondary
        valueLabel.textAlignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        if max > 2 {
            valueLabel.text = String(format: "%.1fx", value)
        } else {
            valueLabel.text = "\(Int((value * 100).rounded()))%"
        }
        let row = UIStackView(arrangedSubviews: [lbl, slider, valueLabel])
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center
        return row
    }

    private func refreshSelection() {
        let all = FXPresetStore.all
        for (i, b) in presetButtons.enumerated() {
            guard i < all.count else { continue }
            let on = all[i].id == selectedId
            b.backgroundColor = on ? Theme.accent.withAlphaComponent(0.18) : .secondarySystemBackground
            b.layer.borderColor = (on ? Theme.accent : UIColor.clear).cgColor
            b.setTitleColor(on ? Theme.accent : Theme2.textSecondary, for: .normal)
        }
    }

    @objc private func presetTapped(_ sender: UIButton) {
        let all = FXPresetStore.all
        guard sender.tag >= 0, sender.tag < all.count else { return }
        let p = all[sender.tag]
        selectedId = p.id
        wetSlider.value = p.wet
        wetValueLabel.text = "\(Int((p.wet * 100).rounded()))%"
        refreshSelection()
        onPreset?(p, nil)
    }

    @objc private func wetChanged() {
        let w = wetSlider.value
        wetValueLabel.text = "\(Int((w * 100).rounded()))%"
        onWet?(w)
    }

    @objc private func earChanged() {
        let v = earSlider.value
        earValueLabel.text = String(format: "%.1fx", v)
        onEarVol?(v)
    }

    @objc private func accChanged() {
        let v = accSlider.value
        accValueLabel.text = "\(Int((v * 100).rounded()))%"
        onAccVol?(v)
    }

    @objc private func voiceChanged() {
        let v = voiceSlider.value
        voiceValueLabel.text = "\(Int((v * 100).rounded()))%"
        onVoiceVol?(v)
    }
}
