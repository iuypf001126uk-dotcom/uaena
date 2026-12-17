import AVFoundation
import SwiftUI

// 曲谱插件组件：指法图（吉他/尤克里里）、钢琴键盘图、节拍器。
// 节拍器只用内存生成的短 click 经现有音频会话播放，不改会话类别、
// 不激活/停用会话，因此不打断音乐与相声播放。

// MARK: - 指法图

struct QupuFingeringDiagram: View {
    let chord: String
    let instrument: QupuInstrument
    /// 紧凑版：谱页横滑小图（参考图尺寸），大图只在点开的弹层里。
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 2 : 6) {
            Text(chord)
                .font(compact ? .caption.weight(.bold) : .headline)
            if instrument == .piano {
                QupuPianoDiagram(chord: chord, compact: compact)
                Text(QupuChordLibrary.pianoNotes(chord: chord).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let fingering = QupuChordLibrary.fingering(chord: chord, instrument: instrument) {
                diagram(fingering)
            } else {
                Text("指法待补")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 52 : 96, height: compact ? 62 : 110)
            }
        }
    }

    @ViewBuilder
    private func diagram(_ fingering: QupuFingering) -> some View {
        let frets = fingering.frets
        let pressed = frets.filter { $0 > 0 }
        let minFret = pressed.min() ?? 1
        let startFret = minFret <= 1 ? 1 : minFret
        let rows = 4
        let stringCount = frets.count
        let width: CGFloat = compact ? (stringCount == 6 ? 56 : 46) : (stringCount == 6 ? 108 : 84)
        let height: CGFloat = compact ? 66 : 118
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let left: CGFloat = compact ? 8 : 14
                let top: CGFloat = compact ? 12 : 18
                let gridW = size.width - left - 6
                let gridH = size.height - top - 6
                let dx = gridW / CGFloat(max(stringCount - 1, 1))
                let dy = gridH / CGFloat(rows)
                var grid = Path()
                for s in 0..<stringCount {
                    let x = left + dx * CGFloat(s)
                    grid.move(to: CGPoint(x: x, y: top))
                    grid.addLine(to: CGPoint(x: x, y: top + gridH))
                }
                for r in 0...rows {
                    let y = top + dy * CGFloat(r)
                    grid.move(to: CGPoint(x: left, y: y))
                    grid.addLine(to: CGPoint(x: left + gridW, y: y))
                }
                context.stroke(grid, with: .color(.primary.opacity(0.55)), lineWidth: 1)
                if startFret == 1 {
                    var nut = Path()
                    nut.move(to: CGPoint(x: left, y: top))
                    nut.addLine(to: CGPoint(x: left + gridW, y: top))
                    context.stroke(nut, with: .color(.primary), lineWidth: 3)
                }
                if let barre = fingering.barreFret, barre >= startFret, barre < startFret + rows {
                    let y = top + dy * (CGFloat(barre - startFret) + 0.5)
                    let rect = CGRect(x: left - 5, y: y - 6, width: gridW + 10, height: 12)
                    context.fill(Path(roundedRect: rect, cornerRadius: 6),
                                 with: .color(Theme.accent.opacity(0.75)))
                }
                for (index, fret) in frets.enumerated() {
                    let x = left + dx * CGFloat(index)
                    if fret < 0 {
                        context.draw(Text("×").font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary),
                                     at: CGPoint(x: x, y: top - 9))
                    } else if fret == 0 {
                        context.stroke(Path(ellipseIn: CGRect(x: x - 4, y: top - 13, width: 8, height: 8)),
                                       with: .color(.primary.opacity(0.8)), lineWidth: 1.4)
                    } else if fret >= startFret && fret < startFret + rows {
                        let y = top + dy * (CGFloat(fret - startFret) + 0.5)
                        context.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)),
                                     with: .color(Theme.accent))
                    }
                }
            }
            .frame(width: width, height: height)
            if startFret > 1 {
                Text("\(startFret)fr")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .offset(x: 0, y: 16)
            }
        }
        .frame(width: width, height: height)
    }
}

// MARK: - 钢琴键盘图（两组八度，高亮构成音）

struct QupuPianoDiagram: View {
    let chord: String
    var compact = false

    var body: some View {
        let notes = Set(QupuChordLibrary.pianoNotes(chord: chord))
        let whites = ["C", "D", "E", "F", "G", "A", "B"]
        let blacks: [(String, Int)] = [("C#", 0), ("D#", 1), ("F#", 3), ("G#", 4), ("A#", 5)]
        GeometryReader { proxy in
            let totalWhites = whites.count * 2
            let keyW = proxy.size.width / CGFloat(totalWhites)
            let keyH = proxy.size.height
            ZStack(alignment: .topLeading) {
                ForEach(0..<totalWhites, id: \.self) { index in
                    let name = whites[index % whites.count]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(notes.contains(name) ? Theme.accent.opacity(0.85) : Color.white)
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .stroke(Color.black.opacity(0.35), lineWidth: 0.8))
                        .frame(width: keyW - 1, height: keyH)
                        .offset(x: keyW * CGFloat(index))
                }
                ForEach(0..<2, id: \.self) { octave in
                    ForEach(blacks, id: \.0) { black in
                        let position = CGFloat(octave * whites.count + black.1 + 1) * keyW
                        RoundedRectangle(cornerRadius: 2)
                            .fill(notes.contains(black.0) ? Theme.accent : Color.black)
                            .frame(width: keyW * 0.62, height: keyH * 0.62)
                            .offset(x: position - keyW * 0.31)
                    }
                }
            }
        }
        .frame(width: compact ? 96 : 168, height: compact ? 44 : 72)
    }
}

// MARK: - 节拍器

@MainActor
final class QupuMetronome: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var beat = 0
    @Published var bpm: Double = 80

    private var timer: DispatchSourceTimer?
    private var players: [AVAudioPlayer] = []
    private var playerIndex = 0

    func toggle(beatsPerBar: Int) {
        if isRunning { stop() } else { start(beatsPerBar: beatsPerBar) }
    }

    func start(beatsPerBar: Int) {
        stop()
        preparePlayers()
        isRunning = true
        beat = 0
        let interval = 60.0 / max(bpm, 30)
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.beat = self.beat % max(beatsPerBar, 1) + 1
                self.click(accent: self.beat == 1)
            }
        }
        timer = source
        source.resume()
        RunLog.info(.app, "曲谱节拍器启动：\(Int(bpm)) BPM")
    }

    func restartIfRunning(beatsPerBar: Int) {
        if isRunning { start(beatsPerBar: beatsPerBar) }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        isRunning = false
        beat = 0
    }

    private func preparePlayers() {
        guard players.isEmpty else { return }
        let data = Self.clickWAV()
        for _ in 0..<4 {
            if let player = try? AVAudioPlayer(data: data) {
                player.volume = 0.5
                player.prepareToPlay()
                players.append(player)
            }
        }
    }

    private func click(accent: Bool) {
        guard !players.isEmpty else { return }
        let player = players[playerIndex % players.count]
        playerIndex += 1
        player.volume = accent ? 0.7 : 0.4
        player.currentTime = 0
        player.play()
    }

    /// 内存生成 60ms 短 click（2kHz 正弦衰减），不落盘、不改音频会话。
    private static func clickWAV() -> Data {
        let sampleRate = 44100
        let frames = sampleRate * 60 / 1000
        var samples = [Int16]()
        samples.reserveCapacity(frames)
        for i in 0..<frames {
            let t = Double(i) / Double(sampleRate)
            let envelope = exp(-t * 90)
            let value = sin(2 * Double.pi * 2000 * t) * envelope * 0.8
            samples.append(Int16(max(-1, min(1, value)) * 32767))
        }
        var data = Data()
        func append32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func append16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        let byteCount = UInt32(samples.count * 2)
        data.append("RIFF".data(using: .ascii)!)
        append32(36 + byteCount)
        data.append("WAVEfmt ".data(using: .ascii)!)
        append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2))
        append16(2); append16(16)
        data.append("data".data(using: .ascii)!)
        append32(byteCount)
        for sample in samples {
            var x = sample.littleEndian
            data.append(Data(bytes: &x, count: 2))
        }
        return data
    }
}

struct QupuMetronomeView: View {
    @ObservedObject var metronome: QupuMetronome
    var beatsPerBar: Int

    var body: some View {
        HStack(spacing: 14) {
            Button {
                metronome.toggle(beatsPerBar: beatsPerBar)
            } label: {
                Image(systemName: metronome.isRunning ? "stop.fill" : "metronome")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(metronome.isRunning ? "停止节拍器" : "启动节拍器")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("节拍器 \(Int(metronome.bpm)) BPM")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 5) {
                        ForEach(1...max(beatsPerBar, 1), id: \.self) { index in
                            Circle()
                                .fill(metronome.beat == index ? Theme.accent : Color.primary.opacity(0.18))
                                .frame(width: 8, height: 8)
                        }
                    }
                }
                Slider(value: $metronome.bpm, in: 40...200, step: 1) { editing in
                    if !editing { metronome.restartIfRunning(beatsPerBar: beatsPerBar) }
                }
                .frame(maxWidth: 260)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 当前和弦大指法图（157 录屏形态：手指编号+弦上音名+级数）

struct QupuCurrentChordDiagram: View {
    let chord: String
    var instrument: QupuInstrument = .guitar
    @Environment(\.colorScheme) private var colorScheme

    private var fingering: QupuFingering? {
        QupuChordLibrary.fingering(chord: chord, instrument: instrument == .ukulele ? .ukulele : .guitar)
    }
    private var tuning: [Int] { instrument == .ukulele ? [7, 0, 4, 9] : [4, 9, 2, 7, 11, 4] }
    private func noteName(string: Int, fret: Int) -> String {
        QupuTranspose.sharpNames[(tuning[string] + fret) % 12]
    }
    private func degree(string: Int, fret: Int) -> String {
        let names = ["1", "b2", "2", "b3", "3", "4", "b5", "5", "b6", "6", "b7", "7"]
        let root = QupuChordLibrary.rootName(chord)
        let pcs = ["C":0,"C#":1,"Db":1,"D":2,"D#":3,"Eb":3,"E":4,"F":5,"F#":6,"Gb":6,"G":7,"G#":8,"Ab":8,"A":9,"A#":10,"Bb":10,"B":11]
        let interval = ((tuning[string] + fret - (pcs[root] ?? 0)) % 12 + 12) % 12
        return names[interval]
    }
    /// 手指编号推导：横按=1，其余按品位从低到高、同品从低音弦起编号。
    private func fingers(_ frets: [Int], barre: Int?) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var next = barre != nil ? 2 : 1
        let pressed = frets.enumerated().filter { $0.element > 0 && $0.element != barre }
            .sorted { ($0.element, $0.offset) < ($1.element, $1.offset) }
        for item in pressed { result[item.offset] = min(next, 4); next += 1 }
        return result
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(chord).font(.headline.weight(.semibold))
            if let fingering {
                diagram(fingering)
                HStack(spacing: 0) {
                    ForEach(Array(fingering.frets.enumerated()), id: \.offset) { index, fret in
                        VStack(spacing: 0) {
                            Text(fret < 0 ? "×" : noteName(string: index, fret: fret))
                                .font(.caption2.weight(.semibold).monospaced())
                            Text(fret < 0 ? " " : degree(string: index, fret: fret))
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                        .frame(width: 22)
                    }
                }
            } else {
                Text("指法待补").font(.caption).foregroundStyle(.secondary)
                    .frame(height: 96)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("当前和弦 \(chord) 指法图")
    }

    private func diagram(_ fingering: QupuFingering) -> some View {
        let frets = fingering.frets
        let pressed = frets.filter { $0 > 0 }
        let startFret = (pressed.min() ?? 1) <= 1 ? 1 : (pressed.min() ?? 1)
        let fingerMap = fingers(frets, barre: fingering.barreFret)
        let ink = colorScheme == .dark ? Color.white : Color.black
        return Canvas { context, size in
            let left: CGFloat = 16, top: CGFloat = 16
            let gridW = size.width - left * 2, gridH = size.height - top - 8
            let dx = gridW / CGFloat(max(frets.count - 1, 1)), dy = gridH / 4
            var grid = Path()
            for s in 0..<frets.count {
                grid.move(to: CGPoint(x: left + dx * CGFloat(s), y: top))
                grid.addLine(to: CGPoint(x: left + dx * CGFloat(s), y: top + gridH))
            }
            for r in 0...4 {
                grid.move(to: CGPoint(x: left, y: top + dy * CGFloat(r)))
                grid.addLine(to: CGPoint(x: left + gridW, y: top + dy * CGFloat(r)))
            }
            context.stroke(grid, with: .color(ink.opacity(0.75)), lineWidth: 1.2)
            if startFret == 1 {
                var nut = Path()
                nut.move(to: CGPoint(x: left, y: top)); nut.addLine(to: CGPoint(x: left + gridW, y: top))
                context.stroke(nut, with: .color(ink), lineWidth: 3.5)
            }
            if let barre = fingering.barreFret, barre >= startFret, barre < startFret + 4 {
                let y = top + dy * (CGFloat(barre - startFret) + 0.5)
                let rect = CGRect(x: left - 7, y: y - 8, width: gridW + 14, height: 16)
                context.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(ink))
                context.draw(Text("1").font(.system(size: 12, weight: .bold))
                    .foregroundColor(colorScheme == .dark ? .black : .white),
                             at: CGPoint(x: left + gridW / 2, y: y))
            }
            for (index, fret) in frets.enumerated() {
                let x = left + dx * CGFloat(index)
                if fret < 0 {
                    context.draw(Text("×").font(.system(size: 13, weight: .bold)).foregroundColor(ink),
                                 at: CGPoint(x: x, y: top - 10))
                } else if fret == 0 {
                    context.stroke(Path(ellipseIn: CGRect(x: x - 4.5, y: top - 15, width: 9, height: 9)),
                                   with: .color(ink), lineWidth: 1.4)
                } else if fret != fingering.barreFret, fret >= startFret, fret < startFret + 4 {
                    let y = top + dy * (CGFloat(fret - startFret) + 0.5)
                    context.fill(Path(ellipseIn: CGRect(x: x - 9, y: y - 9, width: 18, height: 18)),
                                 with: .color(ink))
                    if let finger = fingerMap[index] {
                        context.draw(Text("\(finger)").font(.system(size: 12, weight: .bold))
                            .foregroundColor(colorScheme == .dark ? .black : .white),
                                     at: CGPoint(x: x, y: y))
                    }
                }
            }
        }
        .frame(width: CGFloat(frets.count) * 22 + 12, height: 104)
    }
}

// MARK: - 前奏节奏斜线谱（157 录屏形态）

struct QupuIntroStaffView: View {
    var beatsPerBar: Int = 4
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let ink = colorScheme == .dark ? Color.white : Color.black
        Canvas { context, size in
            let top: CGFloat = 18, gap: CGFloat = 10
            var lines = Path()
            for i in 0..<5 {
                lines.move(to: CGPoint(x: 2, y: top + gap * CGFloat(i)))
                lines.addLine(to: CGPoint(x: size.width - 2, y: top + gap * CGFloat(i)))
            }
            context.stroke(lines, with: .color(ink.opacity(0.8)), lineWidth: 1)
            context.draw(Text("\(beatsPerBar)").font(.system(size: 18, weight: .bold, design: .serif))
                .foregroundColor(ink.opacity(0.85)), at: CGPoint(x: 14, y: top + 10))
            context.draw(Text("4").font(.system(size: 18, weight: .bold, design: .serif))
                .foregroundColor(ink.opacity(0.85)), at: CGPoint(x: 14, y: top + 32))
            // 两小节：0 休止 2 休止（录屏前奏型）
            let pattern: [(String, Bool)] = [("0", false), ("", true), ("2", false), ("", true),
                                             ("0", false), ("", true), ("2", false), ("", true)]
            let startX: CGFloat = 34
            let step = (size.width - startX - 12) / CGFloat(pattern.count)
            for (i, item) in pattern.enumerated() {
                let x = startX + step * CGFloat(i) + step / 2
                if item.1 {
                    var rest = Path()
                    rest.move(to: CGPoint(x: x + 4, y: top + 8))
                    rest.addLine(to: CGPoint(x: x - 4, y: top + 30))
                    context.stroke(rest, with: .color(ink), lineWidth: 2.2)
                    context.fill(Path(ellipseIn: CGRect(x: x - 2, y: top + 10, width: 5, height: 5)),
                                 with: .color(ink))
                } else {
                    let y = top + gap * 3
                    context.fill(Path(CGRect(x: x - 7, y: y - 8, width: 14, height: 16)),
                                 with: .color(colorScheme == .dark ? .black.opacity(0.55) : .white.opacity(0.55)))
                    context.draw(Text(item.0).font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundColor(ink), at: CGPoint(x: x, y: y))
                    var stem = Path()
                    stem.move(to: CGPoint(x: x + 6, y: y))
                    stem.addLine(to: CGPoint(x: x + 6, y: top + gap * 4 + 22))
                    context.stroke(stem, with: .color(ink.opacity(0.85)), lineWidth: 1.2)
                }
            }
            for pair in 0..<2 {
                let x1 = startX + step * CGFloat(pair * 4) + step / 2 + 6
                let x2 = startX + step * CGFloat(pair * 4 + 2) + step / 2 + 6
                var beam = Path()
                beam.move(to: CGPoint(x: x1, y: top + gap * 4 + 22))
                beam.addLine(to: CGPoint(x: x2, y: top + gap * 4 + 22))
                context.stroke(beam, with: .color(ink), lineWidth: 2.4)
            }
        }
        .frame(height: 92)
        .accessibilityLabel("前奏节奏谱")
    }
}

// MARK: - 谱面底（157 颜色统一：半透明毛玻璃+可控衬底，透全局背景）

struct QupuScoreSurface: ViewModifier {
    var cornerRadius: CGFloat = 10
    func body(content: Content) -> some View {
        // 整页连续排版（用户 2026-12-18 01:01 定版）：曲谱不要一块
        // 一块分开——不加卡片底/边框，内容顺同一背景一页流下来，
        // 段落只用细横条/标题分隔。配色与外面一致、开全局就全局
        // 一样（页面底走现有全局背景机制），不自创配色不加衬底。
        content
    }
}

extension View {
    func qupuScoreSurface(cornerRadius: CGFloat = 10) -> some View {
        modifier(QupuScoreSurface(cornerRadius: cornerRadius))
    }
}
