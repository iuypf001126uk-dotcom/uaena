import SwiftUI

// Uaena 曲谱插件（156）：真六线谱。原生 SwiftUI Canvas 自绘，不套壳、
// 不引入 JS 谱面库。数据分两类：远程曲库可下发逐小节 tab 数据（entry.tab），
// 没有时按和弦进行生成可弹版（前奏/主歌分解、副歌扫弦），界面如实标注
// 「按和弦生成的可弹版」，不冒充原曲逐音扒谱。

enum QupuScoreKind: String, CaseIterable, Identifiable {
    case tab, function, chord, lyrics
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tab: return "六线谱"
        case .function: return "功能谱"
        case .chord: return "和弦谱"
        case .lyrics: return "只看歌词"
        }
    }
    var icon: String {
        switch self {
        case .tab: return "music.note.list"
        case .function: return "textformat.123"
        case .chord: return "a.square"
        case .lyrics: return "mic"
        }
    }
}

enum QupuTabTechnique: String, Codable, Hashable {
    case none, mute, slide, hammer, strumDown, strumUp
}

/// 六线音符：string 1=高音 e 弦 … 6=低音 E 弦，0=整弦扫弦事件；
/// fret nil 表示闷音 ×；beat 为小节内拍位（0 起），duration 以拍计。
struct QupuTabNote: Codable, Hashable {
    var string: Int
    var fret: Int?
    var beat: Double
    var duration: Double = 0.5
    var technique: QupuTabTechnique = .none
    var slideTo: Int?
}

struct QupuJianpuNote: Codable, Hashable {
    var degree: Int          // 1-7，0=休止
    var octave: Int = 0      // 正=高音点，负=低音点
    var beat: Double
    var duration: Double = 0.5
    var accidental: String?  // "#" / "b"
}

/// 一小节 tab 数据（远程曲库 tab 字段同构，Codable 容错下发）。
struct QupuTabBar: Codable, Hashable, Identifiable {
    var id: Int
    var section: String?
    var chord: String
    var beats: Int = 4
    var notes: [QupuTabNote] = []
    var jianpu: [QupuJianpuNote] = []
    var lyric: String = ""
}

// MARK: - 生成器（按和弦进行生成可弹版）

enum QupuTabGenerator {
    /// 由弹唱谱生成六线谱：前奏分解、主歌分解、副歌扫弦、桥段分解、尾奏收尾。
    /// transpose 已作用于和弦名，指法随之变化。
    static func bars(score: QupuScore, transpose: Int, strumVerse: Bool = false) -> [QupuTabBar] {
        var result: [QupuTabBar] = []
        var barID = 0
        let key = QupuTranspose.key(score.key, by: transpose) ?? "C"
        let firstChords = score.lines.first?.chords ?? score.allChords
        func chordName(_ raw: String) -> String { QupuTranspose.chord(raw, by: transpose) }

        // 前奏：首行和弦进行分解一轮，末小节 2/4 带滑音收束（同参考图拍号变化）。
        if !firstChords.isEmpty {
            let intro = Array(firstChords.prefix(4))
            for (index, raw) in intro.enumerated() {
                barID += 1
                let name = chordName(raw)
                let isLast = index == intro.count - 1 && intro.count > 1
                result.append(makeBar(id: barID, section: index == 0 ? "前奏" : nil,
                                      chord: name, beats: isLast ? 2 : 4,
                                      style: .arpeggio, key: key, lyric: "",
                                      slideEnding: isLast))
            }
        }

        var lastChord = firstChords.first.map(chordName) ?? "C"
        var currentSection: String?
        for line in score.lines {
            // 前奏/尾奏由生成器统一加，谱内同名段落不重复。
            if line.section == "前奏" || line.section == "尾奏" { continue }
            let section = line.section ?? currentSection
            let isChorus = (section ?? "").contains("副歌")
            let style: Style = (isChorus || strumVerse) ? .strum : .arpeggio
            var firstInLine = true
            for segment in line.segments {
                if let raw = segment.chord { lastChord = chordName(raw) }
                // 无和弦且无歌词的空段不占小节。
                if segment.chord == nil && segment.lyric.trimmingCharacters(in: .whitespaces).isEmpty {
                    continue
                }
                barID += 1
                let showSection = (section != currentSection && firstInLine) ? section : nil
                result.append(makeBar(id: barID, section: showSection, chord: lastChord,
                                      beats: 4, style: style, key: key,
                                      lyric: segment.lyric.trimmingCharacters(in: .whitespaces)))
                firstInLine = false
            }
            currentSection = section
        }

        // 159 歌词对齐：一句歌词原先整句挤在第一个和弦小节、溢出到
        // 后面小节与下一行，看着歌词和和弦对不上。把歌词按字数均分到
        // 本句后续的空歌词小节，每小节只唱自己那截，与和弦逐小节对应。
        var index = 0
        while index < result.count {
            if result[index].lyric.isEmpty { index += 1; continue }
            var end = index + 1
            while end < result.count, result[end].lyric.isEmpty,
                  result[end].section == nil { end += 1 }
            let group = end - index
            let chars = Array(result[index].lyric.filter { $0 != " " })
            if group > 1, chars.count > group {
                let per = Int(ceil(Double(chars.count) / Double(group)))
                for offset in 0..<group {
                    let start = offset * per
                    guard start < chars.count else { result[index + offset].lyric = ""; continue }
                    result[index + offset].lyric =
                        String(chars[start..<min(start + per, chars.count)])
                }
            }
            index = end
        }

        // 尾奏：末和弦分解收尾。
        barID += 1
        result.append(makeBar(id: barID, section: "尾奏", chord: lastChord, beats: 4,
                              style: .arpeggio, key: key, lyric: ""))
        return result
    }

    private enum Style { case arpeggio, strum }

    private static func makeBar(id: Int, section: String?, chord: String, beats: Int,
                                style: Style, key: String, lyric: String,
                                slideEnding: Bool = false) -> QupuTabBar {
        let frets = QupuChordLibrary.fingering(chord: chord, instrument: .guitar)?.frets
            ?? [-1, 3, 2, 0, 1, 0]
        var notes: [QupuTabNote] = []
        switch style {
        case .arpeggio:
            // 分解型：根音弦起，3-2-1 弦往返（数组下标 0=6弦 … 5=1弦）。
            let rootIndex = frets.firstIndex(where: { $0 >= 0 }) ?? 1
            let pattern = [rootIndex, 3, 4, 5, 4, 3, 4, 2]
            let count = beats * 2
            for step in 0..<count {
                let index = pattern[step % pattern.count]
                let fret = frets[index]
                notes.append(QupuTabNote(
                    string: 6 - index,
                    fret: fret < 0 ? nil : fret,
                    beat: Double(step) * 0.5,
                    technique: fret < 0 ? .mute : .none))
            }
            if slideEnding, count >= 2 {
                // 末两音改 1 弦 5/7 滑音收束。
                notes[count - 2] = QupuTabNote(string: 1, fret: 5,
                                               beat: Double(count - 2) * 0.5,
                                               technique: .slide, slideTo: 7)
                notes[count - 1] = QupuTabNote(string: 1, fret: 7,
                                               beat: Double(count - 1) * 0.5)
            }
        case .strum:
            // 扫弦型：下 下上 下上（闷音切分），整弦事件。
            let hits: [(Double, QupuTabTechnique)] = [
                (0, .strumDown), (1, .strumDown), (1.5, .strumUp),
                (2, .mute), (2.5, .strumDown), (3, .strumDown), (3.5, .strumUp),
            ]
            for (beat, technique) in hits where beat < Double(beats) {
                notes.append(QupuTabNote(string: 0, fret: nil, beat: beat,
                                         duration: 0.5, technique: technique))
            }
        }
        return QupuTabBar(id: id, section: section, chord: chord, beats: beats,
                          notes: notes, jianpu: jianpu(chord: chord, key: key, beats: beats),
                          lyric: lyric)
    }

    /// 简谱行：和弦根音级数分解（1-3-5-1），与六线同拍位对齐。
    private static func jianpu(chord: String, key: String, beats: Int) -> [QupuJianpuNote] {
        let rootDegree = scaleDegree(of: QupuChordLibrary.rootName(chord), in: key)
        let steps = [0, 2, 4, 7, 4, 2, 4, 2]
        return (0..<(beats * 2)).map { step in
            let total = rootDegree + steps[step % steps.count]
            return QupuJianpuNote(degree: (total - 1) % 7 + 1,
                                  octave: (total - 1) / 7,
                                  beat: Double(step) * 0.5)
        }
    }

    private static let pitchClass: [String: Int] = [
        "C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5,
        "F#": 6, "Gb": 6, "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11,
    ]

    /// 和弦根音在调内级数（大调音阶最近级）。
    static func scaleDegree(of root: String, in key: String) -> Int {
        let keyRoot = QupuChordLibrary.rootName(key)
        guard let rootValue = pitchClass[root], let keyValue = pitchClass[keyRoot] else { return 1 }
        let interval = ((rootValue - keyValue) % 12 + 12) % 12
        let major = [0, 2, 4, 5, 7, 9, 11]
        if let index = major.firstIndex(of: interval) { return index + 1 }
        return (major.lastIndex(where: { $0 < interval }) ?? 0) + 1
    }

    /// 功能谱级数标记（I / V / vi …）。
    static func functionLabel(chord: String, key: String) -> String {
        let degree = scaleDegree(of: QupuChordLibrary.rootName(chord), in: key)
        let roman = ["I", "II", "III", "IV", "V", "VI", "VII"][degree - 1]
        let quality = String(chord.dropFirst(QupuChordLibrary.rootName(chord).count))
        let isMinor = quality.hasPrefix("m") && !quality.hasPrefix("maj")
        return isMinor ? roman.lowercased() : roman
    }

    /// 难度星级与可弹百分比：横按和弦占比越高越难。
    static func difficulty(chords: [String]) -> (stars: Double, playablePercent: Int) {
        guard !chords.isEmpty else { return (2.0, 80) }
        let barreCount = chords.filter {
            (QupuChordLibrary.fingering(chord: $0, instrument: .guitar)?.barreFret ?? 0) > 1
        }.count
        let ratio = Double(barreCount) / Double(chords.count)
        let stars = min(5.0, max(1.0, 1.5 + ratio * 4))
        let percent = min(98, max(30, Int(96 - ratio * 55)))
        return ((stars * 2).rounded() / 2, percent)
    }
}

// MARK: - 六线谱面（Canvas 自绘，深色谱面）

struct QupuTabScoreView: View {
    let bars: [QupuTabBar]
    /// 当前小节下标（播放/自动滚动推进），nil 不高亮。
    var currentBar: Int?
    /// 当前小节内游标拍位 0...1。
    var cursorFraction: Double = 0
    /// 每行小节数：手机 2、iPad 宽屏 3（158 两端适配，不只拉宽）。
    var perRow: Int = 2
    /// 159 自适应行高：横屏矮屏压缩，竖屏保持。
    var rowHeight: CGFloat = 240
    var onTapChord: (String) -> Void = { _ in }

    static let rowHeight: CGFloat = 240
    static let rowSpacing: CGFloat = 12

    var body: some View {
        GeometryReader { proxy in
            let rows = stride(from: 0, to: bars.count, by: perRow).map {
                Array(bars[$0..<min($0 + perRow, bars.count)])
            }
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, rowBars in
                    let rowStart = rowIndex * perRow
                    let rowHasCurrent = currentBar.map {
                        $0 >= rowStart && $0 < rowStart + rowBars.count
                    } ?? false
                    // Equatable 行：平滑时钟 30fps 推进时只有当前行重绘，
                    // 其余行不重画 Canvas，防发热。
                    QupuTabRowView(
                        rowBars: rowBars, rowStart: rowStart, perRow: perRow,
                        width: proxy.size.width,
                        currentBar: rowHasCurrent ? currentBar : nil,
                        cursorFraction: rowHasCurrent ? cursorFraction : 0,
                        rowHeight: rowHeight,
                        beatsBefore: rowStart > 0 ? bars[rowStart - 1].beats : nil,
                        onTapChord: onTapChord)
                        .equatable()
                        .id("qupu-row-\(rowStart)")
                }
            }
        }
        .frame(height: CGFloat((bars.count + perRow - 1) / perRow)
               * (rowHeight + Self.rowSpacing) + 8)
    }
}

/// 一行六线谱（Canvas 自绘）。Equatable：输入不变不重绘。
struct QupuTabRowView: View, Equatable {
    let rowBars: [QupuTabBar]
    let rowStart: Int
    let perRow: Int
    let width: CGFloat
    let currentBar: Int?
    let cursorFraction: Double
    var rowHeight: CGFloat = 240
    let beatsBefore: Int?
    var onTapChord: (String) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { colorScheme == .dark ? .white : .black }

    static func == (lhs: QupuTabRowView, rhs: QupuTabRowView) -> Bool {
        lhs.rowBars == rhs.rowBars && lhs.rowStart == rhs.rowStart
            && lhs.perRow == rhs.perRow && lhs.width == rhs.width
            && lhs.currentBar == rhs.currentBar
            && lhs.cursorFraction == rhs.cursorFraction
            && lhs.rowHeight == rhs.rowHeight
            && lhs.beatsBefore == rhs.beatsBefore
    }

    var body: some View {
        let barWidth = width / CGFloat(perRow)
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                drawRow(context: context, size: size, rowBars: rowBars,
                        rowStart: rowStart, barWidth: barWidth)
            }
            // 和弦名点击区（看指法），与 Canvas 绘制位置对齐。
            HStack(spacing: 0) {
                ForEach(rowBars) { bar in
                    Button { onTapChord(bar.chord) } label: {
                        Color.clear.frame(width: barWidth, height: 66)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(width: width, height: rowHeight)
        .qupuScoreSurface()
    }

    private func drawRow(context: GraphicsContext, size: CGSize,
                         rowBars: [QupuTabBar], rowStart: Int, barWidth: CGFloat) {
        let scaleY = size.height / 240
        let staffTop: CGFloat = 84 * scaleY
        let stringGap: CGFloat = 11 * scaleY
        let staffBottom = staffTop + stringGap * 5
        let beamY = staffBottom + 26 * scaleY
        let jianpuY = beamY + 32 * scaleY
        let lyricY = jianpuY + 27 * scaleY
        let lineColor = ink.opacity(0.75)
        let accent = Color(red: 0.92, green: 0.36, blue: 0.36)

        for (offset, bar) in rowBars.enumerated() {
            let barIndex = rowStart + offset
            let x0 = CGFloat(offset) * barWidth
            let isCurrent = currentBar == barIndex

            if isCurrent {
                // 158 轻量指示：淡底纹+左侧强调竖条+红色游标，
                // 不要实心大色块盖指法图/谱线（用户不要一块一块）。
                // 159 收窄：只在六线到歌词这一带淡底纹，不整行一大块。
                context.fill(Path(CGRect(x: x0 + 2, y: staffTop - 10 * scaleY,
                                         width: barWidth - 4,
                                         height: lyricY - staffTop + 24 * scaleY)),
                             with: .color(Theme.accent.opacity(0.06)))
                context.fill(Path(CGRect(x: x0 + 2, y: staffTop - 10 * scaleY, width: 3,
                                         height: lyricY - staffTop + 24 * scaleY)),
                             with: .color(Theme.accent.opacity(0.85)))
            }
            // 段落标签
            if let section = bar.section {
                context.draw(Text(section).font(.system(size: 12, weight: .semibold))
                    .foregroundColor(isCurrent ? Theme.accent : ink.opacity(0.55)),
                             at: CGPoint(x: x0 + 8, y: 12), anchor: .leading)
            }
            // 和弦名（红）+ 指法小图
            context.draw(Text(bar.chord).font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundColor(accent),
                         at: CGPoint(x: x0 + barWidth / 2, y: 14))
            drawMiniFingering(context: context, chord: bar.chord,
                              centerX: x0 + barWidth / 2, top: 26)

            // 六线 + 小节线
            var staff = Path()
            for string in 0..<6 {
                let y = staffTop + stringGap * CGFloat(string)
                staff.move(to: CGPoint(x: x0 + 4, y: y))
                staff.addLine(to: CGPoint(x: x0 + barWidth - 4, y: y))
            }
            staff.move(to: CGPoint(x: x0 + 4, y: staffTop))
            staff.addLine(to: CGPoint(x: x0 + 4, y: staffBottom))
            staff.move(to: CGPoint(x: x0 + barWidth - 4, y: staffTop))
            staff.addLine(to: CGPoint(x: x0 + barWidth - 4, y: staffBottom))
            context.stroke(staff, with: .color(lineColor), lineWidth: 1)

            // 拍号（行首或拍号变化时）
            let previousBeats = offset > 0 ? rowBars[offset - 1].beats : beatsBefore
            if offset == 0 || previousBeats != bar.beats {
                context.draw(Text("\(bar.beats)").font(.system(size: 17, weight: .bold, design: .serif))
                    .foregroundColor(ink.opacity(0.8)),
                             at: CGPoint(x: x0 + 13, y: staffTop + 12))
                context.draw(Text("4").font(.system(size: 17, weight: .bold, design: .serif))
                    .foregroundColor(ink.opacity(0.8)),
                             at: CGPoint(x: x0 + 13, y: staffBottom - 12))
            }

            func noteX(_ beat: Double) -> CGFloat {
                x0 + 26 + CGFloat(beat / Double(max(bar.beats, 1))) * (barWidth - 40)
            }

            // 节奏符干 + 连梁
            let stemNotes = bar.notes.filter { $0.technique != .strumDown && $0.technique != .strumUp }
            var stems = Path()
            for note in stemNotes {
                let x = noteX(note.beat)
                stems.move(to: CGPoint(x: x + 5, y: staffBottom + 4))
                stems.addLine(to: CGPoint(x: x + 5, y: beamY))
            }
            context.stroke(stems, with: .color(lineColor.opacity(0.8)), lineWidth: 1.2)
            // 八分连梁：相邻八分音符成组
            let eighth = stemNotes.filter { $0.duration <= 0.5 }.sorted { $0.beat < $1.beat }
            var group: [QupuTabNote] = []
            func flushGroup() {
                if group.count >= 2, let first = group.first, let last = group.last {
                    var beam = Path()
                    beam.move(to: CGPoint(x: noteX(first.beat) + 5, y: beamY))
                    beam.addLine(to: CGPoint(x: noteX(last.beat) + 5, y: beamY))
                    context.stroke(beam, with: .color(lineColor), lineWidth: 3)
                }
                group = []
            }
            for note in eighth {
                if let last = group.last, note.beat - last.beat > 0.51 { flushGroup() }
                group.append(note)
                if group.count == 4 { flushGroup() }
            }
            flushGroup()

            // 音符本体
            for note in bar.notes {
                let x = noteX(note.beat)
                switch note.technique {
                case .strumDown, .strumUp:
                    drawStrum(context: context, x: x, top: staffTop - 6,
                              bottom: staffBottom + 6, down: note.technique == .strumDown)
                case .mute where note.string == 0:
                    for string in 0..<6 {
                        let y = staffTop + stringGap * CGFloat(string)
                        context.draw(Text("×").font(.system(size: 11, weight: .bold))
                            .foregroundColor(ink.opacity(0.85)), at: CGPoint(x: x, y: y))
                    }
                default:
                    let y = staffTop + stringGap * CGFloat(max(1, min(6, note.string)) - 1)
                    if let fret = note.fret {
                        let label = note.technique == .slide && note.slideTo != nil
                            ? "\(fret)/\(note.slideTo!)" : "\(fret)"
                        let w = CGFloat(label.count) * 8 + 4
                        context.fill(Path(CGRect(x: x - w / 2, y: y - 8, width: w, height: 16)),
                                     with: .color((colorScheme == .dark ? Color.black : Color.white).opacity(0.38)))
                        context.draw(Text(label).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(ink), at: CGPoint(x: x, y: y))
                        if note.technique == .slide {
                            var arc = Path()
                            arc.move(to: CGPoint(x: x + 6, y: y - 10))
                            arc.addQuadCurve(to: CGPoint(x: x + 26, y: y - 10),
                                             control: CGPoint(x: x + 16, y: y - 20))
                            context.stroke(arc, with: .color(lineColor), lineWidth: 1.2)
                        }
                    } else {
                        context.draw(Text("×").font(.system(size: 12, weight: .bold))
                            .foregroundColor(ink.opacity(0.85)), at: CGPoint(x: x, y: y))
                    }
                }
            }

            // 简谱行（数字+时值下划线+高低音点）
            for note in bar.jianpu {
                let x = noteX(note.beat)
                let label = (note.accidental ?? "") + (note.degree == 0 ? "0" : "\(note.degree)")
                context.draw(Text(label).font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundColor(ink.opacity(0.92)), at: CGPoint(x: x, y: jianpuY))
                if note.duration <= 0.5 {
                    var underline = Path()
                    underline.move(to: CGPoint(x: x - 6, y: jianpuY + 11))
                    underline.addLine(to: CGPoint(x: x + 6, y: jianpuY + 11))
                    context.stroke(underline, with: .color(lineColor), lineWidth: 1.2)
                }
                if note.octave > 0 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: jianpuY - 14, width: 3.2, height: 3.2)),
                                 with: .color(ink))
                } else if note.octave < 0 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: jianpuY + 14, width: 3.2, height: 3.2)),
                                 with: .color(ink))
                }
            }
            // 歌词对齐行
            if !bar.lyric.isEmpty {
                let maxChars = max(2, Int((barWidth - 16) / 13))
                let text = String(bar.lyric.prefix(maxChars))
                context.draw(Text(text).font(.system(size: 13,
                                                     weight: isCurrent ? .bold : .regular))
                    .foregroundColor(isCurrent ? Theme.accent : ink.opacity(0.9)),
                             at: CGPoint(x: x0 + 10, y: lyricY), anchor: .leading)
            }

            // 当前小节游标
            if isCurrent {
                let cursorX = x0 + 26 + CGFloat(min(max(cursorFraction, 0), 1)) * (barWidth - 40)
                var cursor = Path()
                cursor.move(to: CGPoint(x: cursorX, y: staffTop - 14 * scaleY))
                cursor.addLine(to: CGPoint(x: cursorX, y: lyricY + 12))
                context.stroke(cursor, with: .color(accent), lineWidth: 2)
                var tick = Path()
                tick.move(to: CGPoint(x: cursorX - 6, y: staffTop - 14 * scaleY))
                tick.addLine(to: CGPoint(x: cursorX + 6, y: staffTop - 14 * scaleY))
                context.stroke(tick, with: .color(accent), lineWidth: 3)
            }
        }
    }

    private func drawStrum(context: GraphicsContext, x: CGFloat,
                           top: CGFloat, bottom: CGFloat, down: Bool) {
        var path = Path()
        let steps = 24
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let y = top + (bottom - top) * t
            let px = x + sin(t * .pi * 6) * 3
            if step == 0 { path.move(to: CGPoint(x: px, y: y)) }
            else { path.addLine(to: CGPoint(x: px, y: y)) }
        }
        context.stroke(path, with: .color(ink.opacity(0.9)), lineWidth: 1.6)
        let tipY = down ? bottom : top
        let dir: CGFloat = down ? 1 : -1
        var arrow = Path()
        arrow.move(to: CGPoint(x: x - 5, y: tipY - dir * 8))
        arrow.addLine(to: CGPoint(x: x, y: tipY + dir * 2))
        arrow.addLine(to: CGPoint(x: x + 5, y: tipY - dir * 8))
        context.stroke(arrow, with: .color(ink.opacity(0.9)), lineWidth: 1.8)
    }

    private func drawMiniFingering(context: GraphicsContext, chord: String,
                                   centerX: CGFloat, top: CGFloat) {
        guard let fingering = QupuChordLibrary.fingering(chord: chord, instrument: .guitar)
        else { return }
        let frets = fingering.frets
        let pressed = frets.filter { $0 > 0 }
        let startFret = (pressed.min() ?? 1) <= 1 ? 1 : (pressed.min() ?? 1)
        let gridW: CGFloat = 34
        let gridH: CGFloat = 38
        let left = centerX - gridW / 2
        let dx = gridW / 5
        let dy = gridH / 4
        var grid = Path()
        for string in 0..<6 {
            let x = left + dx * CGFloat(string)
            grid.move(to: CGPoint(x: x, y: top))
            grid.addLine(to: CGPoint(x: x, y: top + gridH))
        }
        for row in 0...4 {
            let y = top + dy * CGFloat(row)
            grid.move(to: CGPoint(x: left, y: y))
            grid.addLine(to: CGPoint(x: left + gridW, y: y))
        }
        context.stroke(grid, with: .color(ink.opacity(0.55)), lineWidth: 0.8)
        if startFret == 1 {
            var nut = Path()
            nut.move(to: CGPoint(x: left, y: top))
            nut.addLine(to: CGPoint(x: left + gridW, y: top))
            context.stroke(nut, with: .color(ink), lineWidth: 2.4)
        }
        for (index, fret) in frets.enumerated() {
            let x = left + dx * CGFloat(index)
            if fret < 0 {
                context.draw(Text("×").font(.system(size: 8, weight: .bold))
                    .foregroundColor(ink.opacity(0.7)), at: CGPoint(x: x, y: top - 6))
            } else if fret == 0 {
                context.stroke(Path(ellipseIn: CGRect(x: x - 2.6, y: top - 9, width: 5.2, height: 5.2)),
                               with: .color(ink.opacity(0.85)), lineWidth: 1)
            } else if fret >= startFret && fret < startFret + 4 {
                let y = top + dy * (CGFloat(fret - startFret) + 0.5)
                context.fill(Path(ellipseIn: CGRect(x: x - 3.4, y: y - 3.4, width: 6.8, height: 6.8)),
                             with: .color(ink))
            }
        }
    }
}
