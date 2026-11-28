import UIKit
import WebKit
import AVFoundation

/// 回看页：得分(两位小数) + 五线谱红标 + 合并错误清单(点行跳谱) + 回听/标准
final class ReviewViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, WKScriptMessageHandler {
    var record: ScoreRecord!
    private var merged: [MergedErr] = []
    private var web: WKWebView!
    private var table: UITableView!
    private var audioPlayer: AVAudioPlayer?

    private struct MergedErr {
        var noteIdx: Int
        var title: String
        var desc: String
        var col: Int
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "回看 · \(record.songName)"
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        edgesForExtendedLayout = []

        let scoreLb = UILabel()
        scoreLb.text = String(format: "%.2f 分", record.score)
        scoreLb.font = .boldSystemFont(ofSize: 28)
        scoreLb.textColor = UIColor(red: 0.85, green: 0.40, blue: 0.15, alpha: 1)
        scoreLb.textAlignment = .center
        scoreLb.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scoreLb)
        NSLayoutConstraint.activate([
            scoreLb.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scoreLb.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scoreLb.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "iosBridge")
        web = WKWebView(frame: .zero, configuration: cfg)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.backgroundColor = .white
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: scoreLb.bottomAnchor, constant: 8),
            web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            web.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.38),
        ])

        let listenBtn = UIButton(type: .system)
        listenBtn.setTitle("回听", for: .normal)
        listenBtn.backgroundColor = UIColor(white: 0.88, alpha: 1)
        listenBtn.layer.cornerRadius = 6
        listenBtn.addTarget(self, action: #selector(playRecording), for: .touchUpInside)
        let stdBtn = UIButton(type: .system)
        stdBtn.setTitle("标准", for: .normal)
        stdBtn.backgroundColor = UIColor(white: 0.88, alpha: 1)
        stdBtn.layer.cornerRadius = 6
        stdBtn.addTarget(self, action: #selector(playStandard), for: .touchUpInside)
        let btnRow = UIStackView(arrangedSubviews: [listenBtn, stdBtn])
        btnRow.axis = .horizontal
        btnRow.spacing = 10
        btnRow.distribution = .fillEqually
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(btnRow)
        NSLayoutConstraint.activate([
            btnRow.topAnchor.constraint(equalTo: web.bottomAnchor, constant: 6),
            btnRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            btnRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])

        table = UITableView(frame: .zero)
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "err")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: btnRow.bottomAnchor, constant: 6),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        mergeErrors()
        loadScore()
    }

    private func mergeErrors() {
        guard let data = record.summaryJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let notes = obj["notes"] as? [[String: Any]] else { return }
        let descs: [String: String] = [
            "wrong": "音高不对", "miss": "漏弹", "early": "抢拍", "late": "拖拍",
            "soft": "音量偏轻", "loud": "音量偏响", "extra": "多弹",
        ]
        let titles: [String: String] = [
            "wrong": "错音", "miss": "漏弹", "early": "节奏", "late": "节奏",
            "soft": "音量", "loud": "音量", "extra": "多弹",
        ]
        let severity = ["miss": 3, "wrong": 2, "early": 1, "late": 1, "extra": 1, "soft": 0, "loud": 0]
        var byNote: [Int: [String]] = [:]
        var noteCols: [Int: Int] = [:]
        for n in notes {
            let err = n["err"] as? String ?? "ok"
            if err == "ok" { continue }
            let ni = n["noteIdx"] as? Int ?? -1
            let col = n["col"] as? Int ?? 0
            byNote[ni, default: []].append(err)
            noteCols[ni] = col
        }
        if let extras = obj["extras"] as? [[String: Any]] {
            for e in extras {
                let ni = e["noteIdx"] as? Int ?? -1
                let col = e["col"] as? Int ?? 0
                byNote[ni, default: []].append("extra")
                noteCols[ni] = col
            }
        }
        let sorted = byNote.keys.sorted()
        for ni in sorted {
            let errs = byNote[ni]!
            let best = errs.max { a, b in (severity[a] ?? 0) < (severity[b] ?? 0) } ?? errs[0]
            let title = titles[best] ?? "问题"
            let parts = errs.map { descs[$0] ?? $0 }
            merged.append(MergedErr(noteIdx: ni, title: title,
                                    desc: Array(Set(parts)).sorted().joined(separator: "、"),
                                    col: noteCols[ni] ?? 0))
        }
    }

    private func loadScore() {
        // 用记录对应的曲目重新渲染五线谱，再叠加红标
        var xml = ""
        var noteN = 0
        if let song = Catalog.shared.song(id: record.songId) {
            if let real = ScoreXml.load(for: song) {
                xml = real
            } else if let ps = Catalog.shared.parse(song: song) {
                xml = ScoreXml.fallback(from: ps)
                noteN = ps.notes.count
            }
            if xml.isEmpty { xml = ScoreXml.empty() }
        }
        let html = ScoreHtml.build(xml: xml, noteCount: noteN)
        web.loadHTMLString(html, baseURL: nil)
        // 延迟标记，等 OSMD render 完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            self.applyMarks()
        }
    }

    /// 逐级重试打红标：OSMD 渲染完成时间在 iPad 老机型上不确定
    private func applyMarks(attempt: Int = 0) {
        guard !merged.isEmpty else { return }
        let bad = merged.map { ["idx": $0.noteIdx, "err": $0.title] as [String: Any] }
        guard let d = try? JSONSerialization.data(withJSONObject: bad, options: []),
              let s = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("drawMarks(\(s))") { _, err in
            if err != nil && attempt < 3 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.applyMarks(attempt: attempt + 1)
                }
            }
        }
    }

    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { merged.count }

    func tableView(_ t: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = t.dequeueReusableCell(withIdentifier: "err", for: ip)
        let e = merged[ip.row]
        c.textLabel?.text = "第 \(e.noteIdx + 1) 个音 · \(e.title)"
        c.detailTextLabel?.text = e.desc
        return c
    }

    func tableView(_ t: UITableView, didSelectRowAt ip: IndexPath) {
        t.deselectRow(at: ip, animated: true)
        let e = merged[ip.row]
        web.evaluateJavaScript("jumpToNote(\(e.noteIdx), 2.2)", completionHandler: nil)
    }

    @objc private func playRecording() {
        // 回听：记录里没有原始 PCM，提示到练习页回听（与安卓一致需保存 wav）
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("last_take.wav")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        audioPlayer = try? AVAudioPlayer(contentsOf: url)
        audioPlayer?.play()
    }

    @objc private func playStandard() {
        guard let song = Catalog.shared.song(id: record.songId) else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PianoSongs")
        let base = (song.file as NSString).deletingPathExtension
        let candidates = [docs.appendingPathComponent(base + "_std.wav"),
                          Bundle.main.url(forResource: base + "_std", withExtension: "wav", subdirectory: "Songs")]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
        audioPlayer = try? AVAudioPlayer(contentsOf: url)
        audioPlayer?.play()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {}
}
