import Foundation

/// 诊断落盘（对应安卓 ScoreDiag logcat 的作用）
///
/// 产物目录：Documents/Diag/   （Info.plist 已开 UIFileSharingEnabled，
/// 因此可用爱思助手 → 应用 → 劭希评琴 → 沙盒/Documents 直接拉出来）
///
/// 文件清单：
///   last_meta.txt     曲目、音符数、列数、ppq、bpm、录音时长
///   last_notes.csv    App 内 MidiParser 解析出的音符表（startTick,dur,pitch,col）
///   last_cols.txt     逐列：col / 谱面t / 预测t / 实测t / 偏差 / err / rms / ratio / expP / locP
///   last_score.json   完整 ScoreResult（notes+extras+summary）
///   last_rec.wav      本次录音（16k 单声道），可在 PC 用同一套算法复核
enum Diag {

    static var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diag", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        return d
    }

    static func file(_ name: String) -> URL { dir.appendingPathComponent(name) }

    static func write(_ name: String, _ text: String) {
        try? text.data(using: .utf8)?.write(to: file(name), options: .atomic)
    }

    /// 一次练琴结束后把全部诊断物料落盘
    /// - Parameter dirOverride: 自动测试时传 run_NNN 子目录，避免每轮互相覆盖
    static func dump(song: Song, parsed: ParsedSong?, bpm: Int,
                     pcm: [Int16], result: ScoreResult, into dirOverride: URL? = nil) {
        let dir = dirOverride ?? self.dir
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        func w(_ name: String, _ text: String) {
            try? text.data(using: .utf8)?
                .write(to: dir.appendingPathComponent(name), options: .atomic)
        }

        // meta
        var meta = "song=\(song.id) name=\(song.name)\n"
        meta += "bpm=\(bpm) (计分用)\n"
        if let ps = parsed {
            meta += "notes=\(ps.notes.count) ppq=\(ps.ppq) cols=\(ps.columnCount) "
            meta += "measures=\(ps.totalMeasures) num=\(ps.numerator)/\(ps.denominator)\n"
        } else {
            meta += "notes=<解析失败>\n"
        }
        meta += "recSec=\(String(format: "%.2f", Double(pcm.count) / 16000.0)) samples=\(pcm.count)\n"
        meta += "summary=\(result.summary)\n"
        meta += "at=\(ISO8601DateFormatter().string(from: Date()))\n"
        w("last_meta.txt", meta)

        // 音符表（可与 PC 端 DumpNotes 逐行比对，验证 Swift 解析与 Java 一致）
        if let ps = parsed {
            var s = "PPQ=\(ps.ppq)\n"
            for n in ps.notes {
                s += "\(n.startTick),\(n.durationTick),\(n.pitch),\(n.column)\n"
            }
            w("last_notes.csv", s)
        }

        // 逐列诊断（对应安卓 ScoreDiag）
        var cols = "col\tscore_t\tpred_t\tfound_t\tdt\tpitch_status\terr\trms\tratio\texpP\tlocP\n"
        for r in result.notes {
            let dt = r.foundT - r.predT
            cols += String(format: "%d\t%.3f\t%.3f\t%.3f\t%+.3f\t%d\t",
                           r.col, r.t, r.predT, r.foundT, dt, r.pitchStatus)
            cols += r.err
            cols += String(format: "\t%lld\t%.2f\t%d\t%d\n",
                           r.rms, r.rmsRatio, r.expP, r.locP)
        }
        w("last_cols.txt", cols)
        w("last_score.json", result.jsonString())

        // 录音（供 PC 复核）
        if let src = wav(pcm) {
            let dst = dir.appendingPathComponent("last_rec.wav")
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.copyItem(at: src, to: dst)
        }

        // 追加一条历史，便于连续多次测试对比
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(song.id) bpm=\(bpm) \(result.summary)\n"
        let hp = self.dir.appendingPathComponent("history.log")
        if let h = try? FileHandle(forWritingTo: hp) {
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8) ?? Data())
            h.closeFile()
        } else {
            try? line.data(using: .utf8)?.write(to: hp)
        }
    }

    /// 16k 单声道 16bit WAV
    static func wav(_ pcm: [Int16]) -> URL? {
        let sr: Int32 = 16000
        var data = Data()
        let n = pcm.count * 2
        func appendStr(_ s: String) { data.append(s.data(using: .ascii)!) }
        func append32(_ v: UInt32) { var x = v.littleEndian; data.append(withUnsafeBytes(of: &x) { Data($0) }) }
        func append16(_ v: UInt16) { var x = v.littleEndian; data.append(withUnsafeBytes(of: &x) { Data($0) }) }
        appendStr("RIFF"); append32(UInt32(36 + n)); appendStr("WAVE")
        appendStr("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(sr)); append32(UInt32(sr) * 2); append16(2); append16(16)
        appendStr("data"); append32(UInt32(n))
        // 批量追加（原来逐样本 append 一个 2 字节 Data，24 万个样本要几十毫秒起）
        pcm.withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress!)
            data.append(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: UInt8.self),
                                            count: buf.count * 2))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diag_rec.wav")
        do { try data.write(to: url); return url } catch { return nil }
    }
}
