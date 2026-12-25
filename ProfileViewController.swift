import UIKit

/// 我的页：耳返默认值、最近开唱、服务器配置、关于
final class ProfileViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let earbackSwitch = UISwitch()
    private let volumeCell = EarbackVolumeCell()

    private var lastSong: Song?

    private enum Section: Int, CaseIterable { case library, skin, earback, recent, server, cache, about }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "我的"
        view.backgroundColor = Theme2.bgDeep

        earbackSwitch.onTintColor = Theme.accent
        earbackSwitch.addTarget(self, action: #selector(earbackSwitchChanged), for: .valueChanged)

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        lastSong = RecentStore.last
        volumeCell.refresh()
        table.reloadData()
    }

    // MARK: - 偏好

    @objc private func earbackSwitchChanged() {
        EarbackPrefs.enabled = earbackSwitch.isOn
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: - 表格

    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) ?? .about {
        case .library: return 3
        case .skin: return 1
        case .earback: return 2
        case .recent: return 1
        case .server: return 1
        case .cache: return 3
        case .about: return 2
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) ?? .about {
        case .library: return "音乐库"
        case .skin: return "外观"
        case .earback: return "耳返"
        case .recent: return "最近开唱"
        case .server: return "音乐服务"
        case .cache: return "歌曲缓存"
        case .about: return "关于"
        }
    }

    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let h = view as? UITableViewHeaderFooterView else { return }
        h.textLabel?.textColor = Theme2.textSecondary
        h.detailTextLabel?.textColor = Theme2.textSecondary
    }

    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard let f = view as? UITableViewHeaderFooterView else { return }
        f.textLabel?.textColor = Theme2.textTertiary
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) ?? .about {
        case .earback:
            return "演唱时也能随时调整耳返开关和音量，改动会自动记住，下次开唱沿用。"
        case .server:
            return "歌曲搜索、伴奏、播放地址与歌词都来自自建音乐服务；地址或口令变了再改这里。"
        case .cache:
            return "点开一首歌时会同时把伴奏和原唱下载到本机，重复点开秒开；上限 2GB，超出自动清理最久没听的。"
        default:
            return nil
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let sec = Section(rawValue: indexPath.section) ?? .about

        if sec == .earback && indexPath.row == 1 {
            volumeCell.onChange = { v in EarbackPrefs.volume = v }
            Theme2.styleCell(volumeCell)
            return volumeCell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        Theme2.styleCell(cell)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none

        var content = UIListContentConfiguration.valueCell()
        content.textProperties.color = Theme2.textPrimary
        content.secondaryTextProperties.color = Theme2.textSecondary

        switch sec {
        case .library:
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            switch indexPath.row {
            case 0:
                content.image = UIImage(systemName: "internaldrive")
                content.imageProperties.tintColor = Theme2.violetLt
                content.text = "本地音乐"
                content.secondaryText = "\(MediaStore.shared.pinnedSongs().count) 首 · 离线可听可唱"
            case 1:
                content.image = UIImage(systemName: "music.note.list")
                content.imageProperties.tintColor = Theme2.violetLt
                content.text = "我的歌单"
                content.secondaryText = "\(FavStore.shared.playlists.count) 张歌单"
            default:
                content.image = UIImage(systemName: "heart.fill")
                content.imageProperties.tintColor = .systemRed
                content.text = "我喜欢的"
                content.secondaryText = "\(FavStore.shared.favs.count) 首"
            }

        case .skin:
            content.image = UIImage(systemName: "paintpalette")
            content.imageProperties.tintColor = Theme2.accent
            content.text = "主题换肤"
            content.secondaryText = SkinManager.current.rawValue + " · " + SkinManager.current.desc
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default

        case .earback:
            content.text = "默认开启耳返"
            content.secondaryText = nil
            earbackSwitch.isOn = EarbackPrefs.enabled
            earbackSwitch.accessibilityLabel = "默认开启耳返"
            cell.accessoryView = earbackSwitch

        case .recent:
            if let s = lastSong {
                content.image = UIImage(systemName: "clock.arrow.circlepath")
                content.imageProperties.tintColor = Theme2.violetLt
                content.text = s.title
                content.secondaryText = s.artist.isEmpty ? "点击继续开唱" : s.artist
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            } else {
                content.text = "还没有开唱记录"
                content.secondaryText = "唱过一次后，这里会出现最近那首歌"
            }

        case .server:
            content.image = UIImage(systemName: "server.rack")
            content.imageProperties.tintColor = Theme2.violetLt
            content.text = "服务器配置"
            content.secondaryText = hostOnly(ServerConfig.base)
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default

        case .cache:
            let st = MediaStore.shared.stats()
            let mb = Double(st.bytes) / 1024 / 1024
            if indexPath.row == 0 {
                content.image = UIImage(systemName: "internaldrive")
                content.imageProperties.tintColor = Theme2.violetLt
                content.text = "已缓存 \(st.count) 首"
                content.secondaryText = String(format: "已用 %.1f MB / 上限 2048 MB", mb)
                cell.selectionStyle = .none
            } else if indexPath.row == 1 {
                content.image = UIImage(systemName: "trash")
                content.imageProperties.tintColor = .systemRed
                content.text = "清除歌曲缓存"
                content.secondaryText = st.count == 0 ? "暂无缓存" : "释放 \(String(format: "%.1f", mb)) MB（不影响已录歌曲）"
                cell.selectionStyle = st.count == 0 ? .none : .default
                content.textProperties.color = st.count == 0 ? Theme2.textSecondary : Theme2.Player.accentRed
            } else {
                content.image = UIImage(systemName: "arrow.triangle.2.circlepath")
                content.imageProperties.tintColor = Theme2.violetLt
                content.text = "刷新伴奏索引"
                content.secondaryText = "当前 \(AccIndex.count) 首映射 · 覆盖旧索引"
                cell.selectionStyle = .default
            }

        case .about:
            if indexPath.row == 0 {
                content.text = "版本"
                content.secondaryText = appVersion()
            } else {
                content.text = "耳返引擎"
                content.secondaryText = "RemoteIO · 48 kHz · 单声道"
            }
        }

        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let sec = Section(rawValue: indexPath.section) ?? .about
        switch sec {
        case .library:
            switch indexPath.row {
            case 0:
                navigationController?.pushViewController(LocalMusicViewController(), animated: true)
            case 1:
                navigationController?.pushViewController(PlaylistViewController(), animated: true)
            default:
                let vc = PlaylistDetailViewController(title: "我喜欢的", songs: FavStore.shared.favs)
                navigationController?.pushViewController(vc, animated: true)
            }
        case .recent:
            if let s = lastSong {
                navigationController?.pushViewController(PlayerViewController(song: s), animated: true)
            }
        case .skin:
            showSkinPicker()
        case .server:
            showSettings()
        case .cache:
            if indexPath.row == 1, MediaStore.shared.stats().count > 0 {
                let a = UIAlertController(title: "清除歌曲缓存？", message: "会删除已下载的伴奏/原唱缓存（约 \(MediaStore.shared.stats().count) 首），已录歌曲不受影响；之后点歌会重新下载。", preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "取消", style: .cancel))
                a.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
                    MediaStore.shared.clearAll()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.table.reloadData() }
                })
                present(a, animated: true)
            } else if indexPath.row == 2 {
                let a = UIAlertController(title: "刷新伴奏索引？",
                                          message: "从服务器重新拉取全量伴奏映射，覆盖手机里可能过期的旧索引。若某首歌已缓存过旧伴奏，再点一次「清除歌曲缓存」即可重新下载。",
                                          preferredStyle: .alert)
                a.addAction(UIAlertAction(title: "取消", style: .cancel))
                a.addAction(UIAlertAction(title: "刷新", style: .default) { [weak self] _ in
                    let hud = UIAlertController(title: "正在刷新伴奏索引…", message: nil, preferredStyle: .alert)
                    self?.present(hud, animated: true)
                    MusicAPI.shared.loadAccIndex {
                        hud.dismiss(animated: true) {
                            let done = UIAlertController(title: "伴奏索引已更新",
                                                         message: "当前共 \(AccIndex.count) 首伴奏映射。",
                                                         preferredStyle: .alert)
                            done.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
                                self?.table.reloadData()
                            })
                            self?.present(done, animated: true)
                        }
                    }
                })
                present(a, animated: true)
            }
        default:
            break
        }
    }

    // MARK: - 主题换肤

    private func showSkinPicker() {
        let sheet = UIAlertController(title: "主题换肤",
                                      message: "选一套配色，切换后自动重新载入界面。",
                                      preferredStyle: .actionSheet)
        for skin in Skin.allCases {
            let mark = skin == SkinManager.current ? " ✓" : ""
            sheet.addAction(UIAlertAction(title: skin.rawValue + " · " + skin.desc + mark,
                                          style: .default) { [weak self] _ in
                guard skin != SkinManager.current else { return }
                SkinManager.current = skin
                // 重建根控制器后本页会被释放，无需手动 reload
                _ = self
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = table
        sheet.popoverPresentationController?.sourceRect = view.bounds
        present(sheet, animated: true)
    }

    // MARK: - 服务器配置

    @objc private func showSettings() {
        let alert = UIAlertController(title: "服务器配置",
                                      message: "一般不用改。公网地址、分享码或口令变了再改这里。",
                                      preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = ServerConfig.base
            tf.placeholder = "服务器地址"
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.keyboardType = .URL
        }
        alert.addTextField { tf in
            tf.text = ServerConfig.shareCode
            tf.placeholder = "分享码 sharecode"
            tf.autocapitalizationType = .allCharacters
            tf.autocorrectionType = .no
        }
        alert.addTextField { tf in
            tf.text = ServerConfig.key
            tf.placeholder = "口令 k"
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert] _ in
            let b = alert?.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let s = alert?.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let k = alert?.textFields?[2].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !b.isEmpty { ServerConfig.base = b }
            if !s.isEmpty { ServerConfig.shareCode = s }
            if !k.isEmpty { ServerConfig.key = k }
            // 重新读一遍刷新显示
            self.table.reloadData()
        })
        present(alert, animated: true)
    }

    private func hostOnly(_ base: String) -> String {
        if let h = URL(string: base)?.host, !h.isEmpty { return h }
        return base
    }

    private func appVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }
}

// MARK: - 耳返音量滑杆行

private final class EarbackVolumeCell: UITableViewCell {

    var onChange: ((Float) -> Void)?

    private let titleLabel = UILabel()
    private let slider = UISlider()
    private let valueLabel = UILabel()

    init() {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none

        titleLabel.text = "默认耳返音量"
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = Theme2.textPrimary
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        slider.minimumValue = 0
        slider.maximumValue = EarbackPrefs.maxVolume
        slider.value = EarbackPrefs.volume
        slider.minimumTrackTintColor = Theme.accent
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        valueLabel.textColor = Theme2.textSecondary
        valueLabel.textAlignment = .right
        valueLabel.text = String(format: "%.1f", EarbackPrefs.volume)

        let stack = UIStackView(arrangedSubviews: [titleLabel, slider, valueLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7),
            valueLabel.widthAnchor.constraint(equalToConstant: 34)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        slider.value = EarbackPrefs.volume
        valueLabel.text = String(format: "%.1f", slider.value)
    }

    @objc private func sliderChanged() {
        valueLabel.text = String(format: "%.1f", slider.value)
        onChange?(slider.value)
    }
}
