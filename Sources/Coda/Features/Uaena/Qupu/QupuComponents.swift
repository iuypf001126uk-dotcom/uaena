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
