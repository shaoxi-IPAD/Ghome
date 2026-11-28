import Foundation

/// MIDI 文件解析（逐行移植 Android MidiParser.java 的流式容错解析）
enum MidiParser {
    static func parse(_ midi: [UInt8]) throws -> ParsedSong {
        var out = ParsedSong()
        guard midi.count >= 14, midi[0] == 0x4D, midi[1] == 0x54 else {
            throw NSError(domain: "MidiParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad midi header"])
        }
        let ntracks = (Int(midi[10]) << 8) | Int(midi[11])
        out.ppq = (Int(midi[12]) << 8) | Int(midi[13])
        if out.ppq <= 0 { out.ppq = 480 }

        var pos = 14
        var timeSigFound = false
        // 事件: (tick, onOff, note, startTick)
        var events: [(Int64, Int, Int, Int64)] = []
        var maxTick: Int64 = 0

        for _ in 0..<ntracks where pos + 8 <= midi.count {
            guard midi[pos] == 0x4D, midi[pos+1] == 0x54, midi[pos+2] == 0x72, midi[pos+3] == 0x6B else { break }
            let len = (Int(midi[pos+4]) << 24) | (Int(midi[pos+5]) << 16) | (Int(midi[pos+6]) << 8) | Int(midi[pos+7])
            var end = pos + 8 + len
            if end > midi.count { end = midi.count }
            var p = pos + 8
            var tick: Int64 = 0
            var running = 0

            while p < end {
                let dt = readVarint(midi, p)
                p += varintLen(midi, p)
                tick += dt
                if p >= end { break }
                let b = Int(midi[p])
                var status: Int
                if (b & 0x80) != 0 {
                    running = b
                    p += 1
                    if b >= 0xF0 {
                        if b == 0xFF {
                            if p >= end { break }
                            let mtype = Int(midi[p]); p += 1
                            let mlen = readVarint(midi, p); p += varintLen(midi, p)
                            if mtype == 0x58 && mlen >= 2 && !timeSigFound && p + 1 < end {
                                let nn = Int(midi[p])
                                let dd = Int(midi[p+1])
                                if nn > 0 && dd <= 6 {
                                    out.numerator = nn
                                    out.denominator = max(1, Int(pow(2.0, Double(dd)).rounded()))
                                    timeSigFound = true
                                }
                            }
                            p += Int(mlen)
                        } else if b == 0xF0 || b == 0xF7 {
                            let mlen = readVarint(midi, p); p += varintLen(midi, p)
                            p += Int(mlen)
                        }
                        continue
                    }
                    status = b
                } else {
                    if running == 0 || running >= 0xF0 { p += 1; continue }
                    status = running
                }
                let type = status & 0xF0
                if type == 0x90 || type == 0x80 {
                    if p + 1 >= end { break }
                    let note = Int(midi[p])
                    let vel = Int(midi[p+1])
                    p += 2
                    events.append((tick, (type == 0x90 && vel > 0) ? 1 : 0, note, tick))
                } else if type == 0xC0 || type == 0xD0 {
                    if p >= end { break }
                    p += 1
                } else if type == 0xA0 || type == 0xB0 || type == 0xE0 {
                    if p + 1 >= end { break }
                    p += 2
                } else {
                    p += 1
                }
                if tick > maxTick { maxTick = tick }
            }
            pos = end
        }

        let beatsPerMeasure = 4.0 * Double(out.numerator) / Double(out.denominator)
        let ticksPerMeasure = max(1, Int64((Double(out.ppq) * beatsPerMeasure).rounded()))

        var starts = [Int64](repeating: 0, count: 128)
        var active = [Bool](repeating: false, count: 128)
        for e in events {
            let onOff = e.1
            let note = e.2
            if onOff == 1 && !active[note] {
                starts[note] = e.3
                active[note] = true
            } else if onOff == 0 && active[note] {
                var dur = e.3 - starts[note]
                if dur <= 0 { dur = Int64(out.ppq / 2) }
                let measure = Int(starts[note] / ticksPerMeasure) + 1
                out.notes.append(Note(pitch: note, startTick: starts[note], durationTick: dur, measure: measure))
                active[note] = false
            }
        }
        out.totalTicks = maxTick
        if !out.notes.isEmpty { out.totalMeasures = Int(maxTick / ticksPerMeasure) + 1 }
        assignColumns(&out)
        return out
    }

    /// 按起音时刻分组的密集列号（和弦共列）
    static func assignColumns(_ song: inout ParsedSong) {
        let sorted = song.notes.map { $0.startTick }.sorted()
        var colTicks = [Int64](repeating: 0, count: sorted.count)
        var cols = 0
        var prev: Int64 = Int64.min
        for t in sorted where t != prev {
            colTicks[cols] = t
            cols += 1
            prev = t
        }
        for i in song.notes.indices {
            song.notes[i].column = columnOf(song.notes[i].startTick, colTicks, cols)
        }
        song.columnCount = cols
    }

    private static func columnOf(_ tick: Int64, _ colTicks: [Int64], _ cols: Int) -> Int {
        var lo = 0, hi = cols - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let v = colTicks[mid]
            if v == tick { return mid }
            if v < tick { lo = mid + 1 } else { hi = mid - 1 }
        }
        return max(0, min(lo, cols - 1))
    }

    private static func readVarint(_ b: [UInt8], _ p0: Int) -> Int64 {
        var p = p0
        var val: Int64 = 0
        while p < b.count {
            let x = Int(b[p])
            val = (val << 7) | Int64(x & 0x7f)
            if (x & 0x80) == 0 { break }
            p += 1
        }
        return val
    }

    private static func varintLen(_ b: [UInt8], _ p0: Int) -> Int {
        var p = p0
        var n = 0
        while p < b.count && (Int(b[p]) & 0x80) != 0 { n += 1; p += 1 }
        return n + 1
    }

    /// MIDI pitch → (step, alter, octave)，如 60→("C",0,4)
    static func midiToName(_ pitch: Int) -> (String, Int, Int) {
        let names = ["C", "C", "D", "D", "E", "F", "F", "G", "G", "A", "A", "B"]
        let alters = [0, 1, 0, 1, 0, 0, 1, 0, 1, 0, 1, 0]
        let idx = ((pitch % 12) + 12) % 12
        let octave = pitch / 12 - 1
        return (names[idx], alters[idx], octave)
    }
}
