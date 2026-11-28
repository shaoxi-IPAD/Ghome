import UIKit
import WebKit
import AVFoundation

/// 回看页：得分(两位小数) + 五线谱红标 + 合并错误清单(点行跳谱) + 回听/标准
final class ReviewViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, WKScriptMessageHandler {
    var record: ScoreRecord!
    private var merged: [ScoreMarkPayload.Item] = []
    private var colCount: Int = 0
    /// markErrors 实际画出的红标数（JS 回传），用于判断是否需要重试
    private var marksDrawn = 0
    private var pendingMarkTotal = 0
    private var web: WKWebView!
    private var table: UITableView!
    private var audioPlayer: AVAudioPlayer?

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
        let extras = obj["extras"] as? [[String: Any]] ?? []
        // 位置、文案、配色统一由 ScoreMarkPayload 生成，练琴页与回看页口径一致
        let p = ScoreMarkPayload.build(notes: notes, extras: extras, total: notes.count)
        merged = p.items
        colCount = p.colCount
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

    /// 逐级重试打红标：OSMD 渲染完成时间在 iPad 老机型上不确定。
    /// 判定成功不看 JS 异常（未定义函数在 WKWebView 里未必抛错），而是看 markErrors 的
    /// 回传 drawn 数——真画出去了才算成功。
    private func applyMarks(attempt: Int = 0) {
        let marks = merged.filter { $0.type != "extra" }
        guard !marks.isEmpty else { return }
        let bad: [[String: Any]] = marks.map {
            ["col": $0.col, "type": $0.type, "seq": $0.col + 1,
             "label": $0.label, "idx": $0.noteIdx]
        }
        guard let d = try? JSONSerialization.data(withJSONObject: bad, options: []),
              let js = String(data: d, encoding: .utf8) else { return }
        pendingMarkTotal = marks.count
        web.evaluateJavaScript("markErrors(\(js),\(colCount))") { _, err in
            if let e = err {
                Diag.write("review_marks.txt", "js err: \(e.localizedDescription)\n")
            }
            // 300ms 内没收到 drawn 回传就重试，最多 5 次
            if self.marksDrawn <= 0 && attempt < 5 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.applyMarks(attempt: attempt + 1)
                }
            }
        }
    }

    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { merged.count }

    func tableView(_ t: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = t.dequeueReusableCell(withIdentifier: "err", for: ip)
        let e = merged[ip.row]
        let pos = e.measure > 0
            ? "第 \(e.measure) 小节 第 \(ScoreMarkPayload.beatText(e.beat)) 拍"
            : "第 \(e.col + 1) 个位置"
        c.textLabel?.text = "\(pos) · \(e.title)"
        c.textLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        c.detailTextLabel?.text = e.detail
        c.detailTextLabel?.numberOfLines = 2
        c.detailTextLabel?.font = .systemFont(ofSize: 12)
        return c
    }

    func tableView(_ t: UITableView, didSelectRowAt ip: IndexPath) {
        t.deselectRow(at: ip, animated: true)
        let e = merged[ip.row]
        web.evaluateJavaScript("jumpToCol(\(e.col),\(colCount),2.2)", completionHandler: nil)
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
                               didReceive message: WKScriptMessage) {
        guard let arr = message.body as? [Any], let kind = arr.first as? String else { return }
        if kind == "marks" {
            let drawn = (arr.count > 1 ? (arr[1] as? NSNumber)?.intValue : nil) ?? 0
            let total = (arr.count > 2 ? (arr[2] as? NSNumber)?.intValue : nil) ?? -1
            let boxes = (arr.count > 3 ? (arr[3] as? NSNumber)?.intValue : nil) ?? -1
            let cc = (arr.count > 4 ? (arr[4] as? NSNumber)?.intValue : nil) ?? -1
            marksDrawn = drawn
            Diag.write("review_marks.txt",
                       "drawn=\(drawn)/\(total) boxes=\(boxes) cols=\(cc) want=\(pendingMarkTotal)\n")
        }
    }
}
