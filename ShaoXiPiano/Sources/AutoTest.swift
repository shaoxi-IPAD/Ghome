import Foundation
import UIKit
import AVFoundation

/// 无人值守自动测试（三小时反复跑，不需要人碰屏幕）
///
/// 触发方式：App 启动时若发现 `Documents/Diag/autorun.txt` 存在，就进入自动模式。
/// 配置文件格式（行内 `k=v`）：
///   songs=bai_e_lian_xi_1,xiao_mi_feng,sheng_ri_kuai_le
///   rounds=12            总轮数（按 songs 顺序循环）
///   leadSec=8            录音开头留白，用于吸收 PC 端「检测到 round.txt 再起播」的延迟
///   tailSec=5            曲末余量（尾音+混响）
///   gapSec=6             两轮之间的间隔
///
/// 每轮流程：加载曲目 → 开录音 → 写 round.txt 通知 PC → 录够时长 → 打分 →
/// 落盘 Diag/run_NNN/ → 间隔后下一轮。全程 isIdleTimerDisabled 防锁屏。
final class AutoTest {
    static let shared = AutoTest()

    private var active = false
    private var round = 0
    private var songs: [String] = []
    private var rounds = 12
    private var leadSec = 8.0
    private var tailSec = 5.0
    private var gapSec = 6.0
    private var recorder = AudioRecorder()
    private var curSong: Song?
    private var curParsed: ParsedSong?
    private var curRunDir: URL?

    var isActive: Bool { active }

    /// App 启动时调用；存在 autorun.txt 则自动开跑
    @discardableResult
    func startIfConfigured() -> Bool {
        guard !active else { return true }
        let cfgURL = Diag.file("autorun.txt")
        guard let txt = try? String(contentsOf: cfgURL, encoding: .utf8) else {
            return false
        }
        var cfg: [String: String] = [:]
        for raw in txt.split(separator: "\n") {
            let s = raw.trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s.hasPrefix("#") { continue }
            if let eq = s.firstIndex(of: "=") {
                let k = String(s[s.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
                let v = String(s[s.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                cfg[k] = v
            }
        }
        let list = (cfg["songs"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !list.isEmpty else {
            log("autorun.txt 缺少 songs=，不启用自动模式")
            return false
        }

        songs = list
        rounds = Int(cfg["rounds"] ?? "12") ?? 12
        leadSec = Double(cfg["leadSec"] ?? "8") ?? 8
        tailSec = Double(cfg["tailSec"] ?? "5") ?? 5
        gapSec = Double(cfg["gapSec"] ?? "6") ?? 6

        active = true
        round = 0
        UIApplication.shared.isIdleTimerDisabled = true
        log("=== 自动测试启动 songs=\(songs.joined(separator: ",")) rounds=\(rounds) lead=\(leadSec) tail=\(tailSec) gap=\(gapSec) bpm=\(AppSettings.shared.defaultBpm) ===")
        Diag.write("round.txt", "state=boot\n")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.runRound()
        }
        return true
    }

    /// 外部（如手动退出）可停掉自动模式
    func stop() {
        active = false
        UIApplication.shared.isIdleTimerDisabled = false
        Diag.write("round.txt", "state=stopped round=\(round)\n")
        log("=== 手动停止于第 \(round) 轮 ===")
    }

    private func runRound() {
        guard active else { return }
        round += 1
        if round > rounds {
            active = false
            UIApplication.shared.isIdleTimerDisabled = false
            Diag.write("round.txt", "state=done rounds=\(rounds)\n")
            log("=== 全部 \(rounds) 轮完成 ===")
            return
        }
        let songId = songs[(round - 1) % songs.count]
        guard let song = Catalog.shared.song(id: songId) else {
            log("第 \(round) 轮：曲库里没有 \(songId)，跳过")
            scheduleNext()
            return
        }
        guard let ps = Catalog.shared.parse(song: song) else {
            log("第 \(round) 轮：\(songId) MIDI 解析失败，跳过")
            scheduleNext()
            return
        }
        curSong = song
        curParsed = ps

        let d = Diag.dir.appendingPathComponent(String(format: "run_%03d", round), isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        curRunDir = d

        let bpm = AppSettings.shared.defaultBpm
        var lastT = 0.0
        for n in ps.notes {
            let t = Double(n.startTick) / Double(ps.ppq) * 60.0 / Double(bpm)
            if t > lastT { lastT = t }
        }
        let recSec = leadSec + lastT + tailSec

        do {
            try recorder.start()
        } catch {
            log("第 \(round) 轮：录音启动失败 \(error.localizedDescription)")
            scheduleNext()
            return
        }

        // 录音已经在跑，再通知 PC 起播，避免 PC 抢跑
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "state=rec run=\(round) song=\(songId) "
            + "lastT=\(String(format: "%.2f", lastT)) "
            + "recSec=\(String(format: "%.1f", recSec)) "
            + "cols=\(ps.columnCount) notes=\(ps.notes.count) at=\(stamp)\n"
        Diag.write("round.txt", line)
        log("第 \(round)/\(rounds) 轮 开始录音 \(songId) 曲长 \(String(format: "%.1f", lastT))s 录 \(String(format: "%.1f", recSec))s 列数 \(ps.columnCount)")

        DispatchQueue.main.asyncAfter(deadline: .now() + recSec) { [weak self] in
            self?.finishRound(bpm: bpm)
        }
    }

    private func finishRound(bpm: Int) {
        guard active else { return }
        let pcm = recorder.stop()
        guard let song = curSong, let ps = curParsed, pcm.count >= 16000 else {
            log("第 \(round) 轮：录音太短（\(pcm.count) 采样），作废")
            scheduleNext()
            return
        }
        Diag.write("round.txt", "state=scoring run=\(round) song=\(song.id) samples=\(pcm.count)\n")
        let runDir = curRunDir
        DispatchQueue.global(qos: .userInitiated).async {
            let r = ScoreAnalyzer.analyze(notes: ps.notes, ppq: ps.ppq,
                                          bpm: Float(bpm), pcm: pcm)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let r = r {
                    Diag.dump(song: song, parsed: ps, bpm: bpm,
                              pcm: pcm, result: r, into: runDir)
                    let sum = r.summary
                    let ok = sum["ok"] as? Int ?? 0
                    let tot = sum["total"] as? Int ?? 0
                    let wr = sum["wrong"] as? Int ?? 0
                    let ms = sum["miss"] as? Int ?? 0
                    let ex = sum["extra"] as? Int ?? 0
                    self.log("第 \(self.round) 轮 完成 \(song.id) 命中 \(ok)/\(tot) 错 \(wr) 漏 \(ms) 多弹 \(ex)")
                } else {
                    self.log("第 \(self.round) 轮 打分失败 \(song.id)")
                }
                self.scheduleNext()
            }
        }
    }

    private func scheduleNext() {
        guard active else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + gapSec) { [weak self] in
            self?.runRound()
        }
    }

    private func log(_ msg: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        let url = Diag.file("autorun.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8) ?? Data())
            h.closeFile()
        } else {
            try? line.data(using: .utf8)?.write(to: url)
        }
    }
}
