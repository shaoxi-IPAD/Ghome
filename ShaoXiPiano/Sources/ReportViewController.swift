import UIKit
import AVFoundation

/// 报告页：两位小数得分 + 分项（音准/节奏/完整度）+ 各类错误计数 + 回听/标准/回看
/// 对应 Android 的 ReportActivity。
final class ReportViewController: UIViewController {

    var record: ScoreRecord!
    /// 本次演奏录音（临时 wav），用于「回听」
    var recordingURL: URL?

    private var player: AVAudioPlayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本次结果"
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        edgesForExtendedLayout = []
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "完成", style: .done, target: self, action: #selector(close))

        buildUI()
    }

    // MARK: - UI

    private func buildUI() {
        let songLb = UILabel()
        songLb.text = record.songName
        songLb.font = .systemFont(ofSize: 17, weight: .medium)
        songLb.textAlignment = .center

        let dateLb = UILabel()
        dateLb.text = record.date
        dateLb.font = .systemFont(ofSize: 12)
        dateLb.textColor = .gray
        dateLb.textAlignment = .center

        let scoreLb = UILabel()
        scoreLb.text = String(format: "%.2f", record.score)
        scoreLb.font = .systemFont(ofSize: 56, weight: .bold)
        scoreLb.textColor = scoreColor(record.score)
        scoreLb.textAlignment = .center

        let unitLb = UILabel()
        unitLb.text = "分"
        unitLb.font = .systemFont(ofSize: 15)
        unitLb.textColor = .gray
        unitLb.textAlignment = .center

        // 分项
        let s = summary()
        let total = max(1, record.total)
        let pitchPct = Double(max(0, record.ok - record.wrong)) / Double(total) * 100
        let beatPct = Double(max(0, total - s.early - s.late)) / Double(total) * 100
        let completePct = Double(max(0, total - record.miss)) / Double(total) * 100

        let statBox = UIStackView(arrangedSubviews: [
            statRow("音准", pitchPct, "\(record.ok - record.wrong)/\(record.total)"),
            statRow("节奏", beatPct, "抢拍 \(s.early) · 拖拍 \(s.late)"),
            statRow("完整", completePct, "漏弹 \(record.miss)"),
        ])
        statBox.axis = .vertical
        statBox.spacing = 10

        // 错误汇总
        let errLb = UILabel()
        errLb.numberOfLines = 0
        errLb.font = .systemFont(ofSize: 13)
        errLb.textColor = .darkGray
        errLb.textAlignment = .center
        errLb.text = "错音 \(record.wrong) · 漏弹 \(record.miss) · 多弹 \(record.extra) · 音量 \(s.soft + s.loud)"

        // 最需要练的地方：直接把「第几小节第几拍、什么错」列出来，不用点进回看页也知道问题在哪
        let focusLb = UILabel()
        focusLb.numberOfLines = 0
        focusLb.font = .systemFont(ofSize: 13)
        focusLb.textColor = UIColor(white: 0.25, alpha: 1)
        let focus = self.focusLines()
        focusLb.text = focus

        // 按钮
        let listenBtn = actionButton("回听", #selector(playRecording), UIColor(white: 0.88, alpha: 1))
        let stdBtn = actionButton("标准", #selector(playStandard), UIColor(white: 0.88, alpha: 1))
        let reviewBtn = actionButton("回看红标", #selector(openReview), UIColor(red: 0.85, green: 0.30, blue: 0.25, alpha: 1))
        reviewBtn.setTitleColor(.white, for: .normal)
        let row = UIStackView(arrangedSubviews: [listenBtn, stdBtn, reviewBtn])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [
            songLb, dateLb, scoreLb, unitLb, statBox, errLb, focusLb, row,
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(4, after: songLb)
        stack.setCustomSpacing(2, after: dateLb)
        stack.setCustomSpacing(0, after: scoreLb)
        stack.setCustomSpacing(18, after: unitLb)
        stack.setCustomSpacing(20, after: statBox)
        stack.setCustomSpacing(14, after: errLb)
        stack.setCustomSpacing(16, after: focusLb)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
    }

    private func statRow(_ name: String, _ pct: Double, _ detail: String) -> UIView {
        let nameLb = UILabel()
        nameLb.text = name
        nameLb.font = .systemFont(ofSize: 14)
        nameLb.textColor = .gray
        nameLb.setContentHuggingPriority(.required, for: .horizontal)

        let valLb = UILabel()
        valLb.text = String(format: "%.1f%%", pct)
        valLb.font = .systemFont(ofSize: 15, weight: .semibold)
        valLb.textAlignment = .right
        valLb.setContentHuggingPriority(.required, for: .horizontal)

        let detailLb = UILabel()
        detailLb.text = detail
        detailLb.font = .systemFont(ofSize: 12)
        detailLb.textColor = UIColor(white: 0.55, alpha: 1)
        detailLb.textAlignment = .right

        let bar = UIProgressView(progressViewStyle: .default)
        bar.progress = Float(min(1, max(0, pct / 100)))
        bar.progressTintColor = scoreColor(pct)

        let top = UIStackView(arrangedSubviews: [nameLb, valLb])
        top.axis = .horizontal
        let box = UIStackView(arrangedSubviews: [top, bar, detailLb])
        box.axis = .vertical
        box.spacing = 3
        return box
    }

    private func actionButton(_ title: String, _ sel: Selector, _ bg: UIColor) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        b.backgroundColor = bg
        b.layer.cornerRadius = 8
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addTarget(self, action: sel, for: .touchUpInside)
        return b
    }

    private func scoreColor(_ v: Double) -> UIColor {
        if v >= 90 { return UIColor(red: 0.15, green: 0.60, blue: 0.30, alpha: 1) }
        if v >= 75 { return UIColor(red: 0.90, green: 0.55, blue: 0.10, alpha: 1) }
        return UIColor(red: 0.82, green: 0.25, blue: 0.20, alpha: 1)
    }

    // MARK: - 数据

    private struct Sum {
        var early = 0, late = 0, soft = 0, loud = 0
    }

    private func summary() -> Sum {
        var r = Sum()
        guard let d = record.summaryJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = obj["summary"] as? [String: Any] else { return r }
        r.early = s["early"] as? Int ?? 0
        r.late = s["late"] as? Int ?? 0
        r.soft = s["soft"] as? Int ?? 0
        r.loud = s["loud"] as? Int ?? 0
        return r
    }

    /// 「最需要练的 3 处」：按严重度挑前 3 条，带上小节/拍位
    private func focusLines() -> String {
        guard let d = record.summaryJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let notes = obj["notes"] as? [[String: Any]] else { return "" }
        let extras = obj["extras"] as? [[String: Any]] ?? []
        let p = ScoreMarkPayload.build(notes: notes, extras: extras, total: notes.count)
        guard !p.items.isEmpty else {
            return "这首弹得很干净，没有需要特别返工的地方。"
        }
        var lines: [String] = ["最需要练的 \(min(3, p.items.count)) 处："]
        for it in p.items.prefix(3) {
            let pos = it.measure > 0
                ? "第 \(it.measure) 小节第 \(ScoreMarkPayload.beatText(it.beat)) 拍"
                : "第 \(it.col + 1) 个位置"
            lines.append("· \(pos) · \(it.title)：\(it.shortDetail)")
        }
        if p.items.count > 3 {
            lines.append("（共 \(p.items.count) 处，点「回看红标」看全部）")
        } else {
            lines.append("（点「回看红标」在五线谱上查看）")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 动作

    @objc private func close() {
        player?.stop()
        navigationController?.popToRootViewController(animated: true)
    }

    @objc private func playRecording() {
        guard let u = recordingURL, FileManager.default.fileExists(atPath: u.path) else {
            toast("没有本次录音")
            return
        }
        play(u)
    }

    @objc private func playStandard() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PianoSongs")
        var base = record.songId
        if base.hasPrefix("local_") { base = String(base.dropFirst("local_".count)) }
        if let song = Catalog.shared.song(id: record.songId) {
            base = (song.file as NSString).deletingPathExtension
        }
        let candidates: [URL?] = [
            docs.appendingPathComponent(base + "_std.wav"),
            Bundle.main.url(forResource: base + "_std", withExtension: "wav", subdirectory: "Songs"),
        ]
        guard let u = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            toast("这首曲子没有标准音频")
            return
        }
        play(u)
    }

    @objc private func openReview() {
        player?.stop()
        let rv = ReviewViewController()
        rv.record = record
        navigationController?.pushViewController(rv, animated: true)
    }

    private func play(_ url: URL) {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            player?.stop()
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
            toast("播放中…")
        } catch {
            toast("播放失败：\(error.localizedDescription)")
        }
    }

    private func toast(_ msg: String) {
        let a = UIAlertController(title: nil, message: msg, preferredStyle: .alert)
        present(a, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { a.dismiss(animated: true) }
    }
}
