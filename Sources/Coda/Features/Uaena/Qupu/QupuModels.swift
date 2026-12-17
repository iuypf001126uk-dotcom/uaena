import Foundation

// Uaena 曲谱插件（一期）：数据模型、ChordPro 解析、转调、指法数据。
// 独立模块：不依赖相声/一起听的任何状态，只读播放状态、调现有播放链路。

enum QupuInstrument: String, CaseIterable, Identifiable, Codable {
    case guitar, ukulele, piano, sing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .guitar: return "吉他"
        case .ukulele: return "尤克里里"
        case .piano: return "钢琴"
        case .sing: return "唱谱"
        }
    }
    var icon: String {
        switch self {
        case .guitar: return "guitars"
        case .ukulele: return "guitars.fill"
        case .piano: return "pianokeys"
        case .sing: return "music.mic"
        }
    }
}

/// 远程曲库索引条目（index.json）。字段全部可选容错，远程下架 = 索引里删条目。
struct QupuSongEntry: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var artist: String
    var aliases: [String] = []
    var key: String?
    var tempo: Int?
    var timeSignature: String?
    var capo: Int?
    var instruments: [String] = []
    var file: String
    var source: String?
    /// 远程曲库可下发的逐小节六线谱数据；无则按和弦生成可弹版。
    var tab: [QupuTabBar]?
    var difficulty: Double?
    var vocalRange: String?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, aliases, key, tempo, timeSignature, capo, instruments, file, source, tab, difficulty, vocalRange
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        key = try c.decodeIfPresent(String.self, forKey: .key)
        tempo = try c.decodeIfPresent(Int.self, forKey: .tempo)
        timeSignature = try c.decodeIfPresent(String.self, forKey: .timeSignature)
        capo = try c.decodeIfPresent(Int.self, forKey: .capo)
        instruments = try c.decodeIfPresent([String].self, forKey: .instruments) ?? []
        file = try c.decode(String.self, forKey: .file)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        tab = try c.decodeIfPresent([QupuTabBar].self, forKey: .tab)
        difficulty = try c.decodeIfPresent(Double.self, forKey: .difficulty)
        vocalRange = try c.decodeIfPresent(String.self, forKey: .vocalRange)
    }
    init(id: String, title: String, artist: String, aliases: [String] = [], key: String? = nil,
         tempo: Int? = nil, timeSignature: String? = nil, capo: Int? = nil,
         instruments: [String] = [], file: String, source: String? = nil) {
        self.id = id; self.title = title; self.artist = artist; self.aliases = aliases
        self.key = key; self.tempo = tempo; self.timeSignature = timeSignature
        self.capo = capo; self.instruments = instruments; self.file = file; self.source = source
    }

    func supports(_ instrument: QupuInstrument) -> Bool {
        instruments.isEmpty || instruments.contains(instrument.rawValue)
    }
    /// 播放页反向匹配：歌名/别名与歌手归一化比对（含韩文原名/译名/罗马音别名）。
    func matches(trackName: String, artistNames: String) -> Bool {
        let name = QupuText.normalize(trackName)
        let names = ([title] + aliases).map(QupuText.normalize)
        guard names.contains(where: { !$0.isEmpty && (name == $0 || name.contains($0) || $0.contains(name)) })
        else { return false }
        let artistNorm = QupuText.normalize(artistNames)
        let selfNorm = QupuText.normalize(artist)
        return artistNorm.isEmpty || selfNorm.isEmpty
            || artistNorm.contains(selfNorm) || selfNorm.contains(artistNorm)
            || aliases.map(QupuText.normalize).contains { !$0.isEmpty && artistNorm.contains($0) }
    }
}

enum QupuText {
    static func normalize(_ s: String) -> String {
        s.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - ChordPro 解析

struct QupuChordSegment: Identifiable, Hashable {
    var id: Int
    var chord: String?
    var lyric: String
}

struct QupuScoreLine: Identifiable, Hashable {
    var id: Int
    var section: String?
    var segments: [QupuChordSegment]
    var plainText: String { segments.map(\.lyric).joined() }
    var chords: [String] { segments.compactMap(\.chord) }
}

struct QupuScore {
    var title: String?
    var artist: String?
    var key: String?
    var tempo: Int?
    var timeSignature: String?
    var capo: Int?
    var difficulty: Double?
    var vocalRange: String?
    var lines: [QupuScoreLine] = []
    /// 简谱区原文行（数字谱），无则为空；「简谱待补」原样保留展示。
    var jianpuLines: [String] = []
    var allChords: [String] {
        var seen = Set<String>()
        return lines.flatMap(\.chords).filter { seen.insert($0).inserted }
    }
}

enum QupuChordPro {
    static func parse(_ text: String) -> QupuScore {
        var score = QupuScore()
        var section: String?
        var inJianpu = false
        var lineID = 0
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("{"), line.hasSuffix("}") {
                let inner = String(line.dropFirst().dropLast())
                let parts = inner.split(separator: ":", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                let name = (parts.first ?? "").lowercased()
                let value = parts.count > 1 ? parts[1] : ""
                switch name {
                case "title", "t": score.title = value
                case "artist", "subtitle", "st": if score.artist == nil { score.artist = value }
                case "key": score.key = value
                case "tempo": score.tempo = Int(value)
                case "time": score.timeSignature = value
                case "capo": score.capo = Int(value)
                case "difficulty": score.difficulty = Double(value)
                case "range": score.vocalRange = value
                case "comment", "c":
                    if value.contains("简谱") { inJianpu = true }
                    else if value.contains("编配") || value.contains("歌词") {
                        // 编配说明不是段落名，不进谱面段落标签。
                    } else { section = value }
                case "start_of_chorus", "soc": section = value.isEmpty ? "副歌" : value
                case "start_of_verse", "sov": section = value.isEmpty ? "主歌" : value
                case "start_of_bridge", "sob": section = value.isEmpty ? "桥段" : value
                case "end_of_chorus", "eoc", "end_of_verse", "eov", "end_of_bridge", "eob":
                    section = nil
                default: break
                }
                continue
            }
            if inJianpu {
                score.jianpuLines.append(line)
                continue
            }
            lineID += 1
            score.lines.append(QupuScoreLine(
                id: lineID, section: section, segments: parseSegments(line, lineID: lineID)))
        }
        return score
    }

    private static func parseSegments(_ line: String, lineID: Int) -> [QupuChordSegment] {
        var segments: [QupuChordSegment] = []
        var currentChord: String?
        var buffer = ""
        var idx = line.startIndex
        var segID = 0
        func flush() {
            if currentChord != nil || !buffer.isEmpty {
                segID += 1
                segments.append(QupuChordSegment(
                    id: lineID * 1000 + segID, chord: currentChord, lyric: buffer))
            }
            buffer = ""
        }
        while idx < line.endIndex {
            if line[idx] == "[", let close = line[idx...].firstIndex(of: "]") {
                flush()
                currentChord = String(line[line.index(after: idx)..<close])
                idx = line.index(after: close)
            } else {
                buffer.append(line[idx])
                idx = line.index(after: idx)
            }
        }
        flush()
        if segments.isEmpty {
            segments = [QupuChordSegment(id: lineID * 1000 + 1, chord: nil, lyric: line)]
        }
        return segments
    }
}

// MARK: - 转调

enum QupuTranspose {
    static let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
    private static let base: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

    /// 把单个和弦名平移 semitones 半音（处理斜杠低音）。无法识别原样返回。
    static func chord(_ name: String, by semitones: Int) -> String {
        guard semitones % 12 != 0 else { return name }
        let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
        let main = shift(parts[0], by: semitones)
        guard parts.count > 1 else { return main }
        return main + "/" + shift(parts[1], by: semitones)
    }

    private static func shift(_ name: String, by semitones: Int) -> String {
        guard let first = name.first, let root = base[first] else { return name }
        var value = root
        var rest = String(name.dropFirst())
        if rest.hasPrefix("#") { value += 1; rest = String(rest.dropFirst()) }
        else if rest.hasPrefix("b") { value -= 1; rest = String(rest.dropFirst()) }
        let moved = ((value + semitones) % 12 + 12) % 12
        // 降号调优先用降号命名，避免 Eb 变 D# 这类难读写法。
        let preferFlat = [1, 3, 6, 8, 10].contains(moved) && semitones < 0
        return (preferFlat ? flatNames[moved] : sharpNames[moved]) + rest
    }

    static func key(_ key: String?, by semitones: Int) -> String? {
        guard let key, !key.isEmpty else { return key }
        return chord(key, by: semitones)
    }
}

// MARK: - 指法数据（常用和弦，标准指法；横按和弦由根音推导兜底）

struct QupuFingering: Hashable {
    /// 每根弦品位，-1 不弹，0 空弦。吉他 6 弦（低音 E→高音 e），尤克里里 4 弦（G C E A）。
    var frets: [Int]
    var barreFret: Int?
}

enum QupuChordLibrary {
    // 吉他常用指法（标准开放/横按指法，公开常识性数据）。
    static let guitar: [String: [Int]] = [
        "C": [-1, 3, 2, 0, 1, 0], "D": [-1, -1, 0, 2, 3, 2], "E": [0, 2, 2, 1, 0, 0],
        "F": [1, 3, 3, 2, 1, 1], "G": [3, 2, 0, 0, 0, 3], "A": [-1, 0, 2, 2, 2, 0],
        "B": [-1, 2, 4, 4, 4, 2], "Am": [-1, 0, 2, 2, 1, 0], "Bm": [-1, 2, 4, 4, 3, 2],
        "Cm": [-1, 3, 5, 5, 4, 3], "Dm": [-1, -1, 0, 2, 3, 1], "Em": [0, 2, 2, 0, 0, 0],
        "Fm": [1, 3, 3, 1, 1, 1], "Gm": [3, 5, 5, 3, 3, 3], "C7": [-1, 3, 2, 3, 1, 0],
        "D7": [-1, -1, 0, 2, 1, 2], "E7": [0, 2, 0, 1, 0, 0], "G7": [3, 2, 0, 0, 0, 1],
        "A7": [-1, 0, 2, 0, 2, 0], "B7": [-1, 2, 1, 2, 0, 2], "Cmaj7": [-1, 3, 2, 0, 0, 0],
        "Dm7": [-1, -1, 0, 2, 1, 1], "Em7": [0, 2, 0, 0, 0, 0], "Am7": [-1, 0, 2, 0, 1, 0],
        "Bm7": [-1, 2, 4, 2, 3, 2], "F#m": [2, 4, 4, 2, 2, 2], "C#m": [-1, 4, 6, 6, 5, 4],
        "G#m": [4, 6, 6, 4, 4, 4], "Bb": [-1, 1, 3, 3, 3, 1], "Eb": [-1, -1, 1, 3, 4, 3],
        "Ab": [4, 6, 6, 5, 4, 4], "F#": [2, 4, 4, 3, 2, 2], "C#": [-1, 4, 6, 6, 6, 4],
        "Dsus4": [-1, -1, 0, 2, 3, 3], "Asus4": [-1, 0, 2, 2, 3, 0], "Esus4": [0, 2, 2, 2, 0, 0],
        "Gsus4": [3, 3, 0, 0, 1, 3], "Cadd9": [-1, 3, 2, 0, 3, 3], "G/B": [-1, 2, 0, 0, 0, 3],
        "D/F#": [2, -1, 0, 2, 3, 2], "C/E": [0, 3, 2, 0, 1, 0], "Am/G": [3, 0, 2, 2, 1, 0],
        "G7/B": [-1, 2, 0, 0, 0, 1], "D7/F#": [2, -1, 0, 2, 1, 2],
    ]
    // 尤克里里常用指法（G C E A 标准调弦）。
    static let ukulele: [String: [Int]] = [
        "C": [0, 0, 0, 3], "D": [2, 2, 2, 0], "E": [4, 4, 4, 2], "F": [2, 0, 1, 0],
        "G": [0, 2, 3, 2], "A": [2, 1, 0, 0], "B": [4, 3, 2, 2], "Am": [2, 0, 0, 0],
        "Bm": [4, 2, 2, 2], "Cm": [0, 3, 3, 3], "Dm": [2, 2, 1, 0], "Em": [0, 4, 3, 2],
        "Fm": [1, 0, 1, 3], "Gm": [0, 2, 3, 1], "C7": [0, 0, 0, 1], "D7": [2, 0, 2, 0],
        "E7": [1, 2, 0, 2], "G7": [0, 2, 1, 2], "A7": [0, 1, 0, 0], "B7": [2, 3, 2, 2],
        "Cmaj7": [0, 0, 0, 2], "Dm7": [2, 2, 1, 3], "Em7": [0, 2, 0, 2], "Am7": [0, 0, 0, 0],
        "Bm7": [2, 2, 2, 2], "F#m": [2, 1, 2, 0], "C#m": [1, 4, 4, 4], "G#m": [1, 3, 4, 2],
        "Bb": [3, 2, 1, 1], "Eb": [0, 3, 3, 1], "Ab": [5, 3, 4, 3], "F#": [3, 1, 2, 1],
        "Dsus4": [0, 2, 3, 0], "Cadd9": [0, 2, 0, 3], "G/B": [4, 2, 3, 2],
    ]

    static func fingering(chord: String, instrument: QupuInstrument) -> QupuFingering? {
        let table: [String: [Int]]
        switch instrument {
        case .guitar: table = guitar
        case .ukulele: table = ukulele
        default: return nil
        }
        if let frets = table[chord] {
            return QupuFingering(frets: frets, barreFret: barre(frets))
        }
        // 去掉扩展音再试（如 Cmaj9 → Cmaj7 近似不做，只试根音+小调/大调）。
        let root = rootName(chord)
        let isMinor = chord.dropFirst(root.count).hasPrefix("m")
            && !chord.dropFirst(root.count).hasPrefix("maj")
        if let frets = table[root + (isMinor ? "m" : "")] {
            return QupuFingering(frets: frets, barreFret: barre(frets))
        }
        return nil
    }

    private static func barre(_ frets: [Int]) -> Int? {
        let pressed = frets.filter { $0 > 0 }
        guard let minFret = pressed.min(), minFret > 1,
              pressed.filter({ $0 == minFret }).count >= 3 else { return nil }
        return minFret
    }

    static func rootName(_ chord: String) -> String {
        guard let first = chord.first else { return chord }
        var root = String(first)
        let rest = chord.dropFirst()
        if rest.hasPrefix("#") || rest.hasPrefix("b") { root += String(rest.prefix(1)) }
        return root
    }

    /// 钢琴功能谱：和弦构成音（音名集合），键盘图高亮用。
    static func pianoNotes(chord: String) -> [String] {
        let root = rootName(chord)
        let quality = String(chord.dropFirst(root.count))
        let intervals: [Int]
        if quality.hasPrefix("maj7") { intervals = [0, 4, 7, 11] }
        else if quality.hasPrefix("m7") || quality.hasPrefix("min7") { intervals = [0, 3, 7, 10] }
        else if quality.hasPrefix("7") { intervals = [0, 4, 7, 10] }
        else if quality.hasPrefix("m") || quality.hasPrefix("min") { intervals = [0, 3, 7] }
        else if quality.hasPrefix("sus4") { intervals = [0, 5, 7] }
        else if quality.hasPrefix("sus2") { intervals = [0, 2, 7] }
        else if quality.hasPrefix("dim") { intervals = [0, 3, 6] }
        else if quality.hasPrefix("aug") { intervals = [0, 4, 8] }
        else if quality.hasPrefix("add9") { intervals = [0, 4, 7, 14] }
        else { intervals = [0, 4, 7] }
        let base: [String: Int] = ["C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4,
                                   "F": 5, "F#": 6, "Gb": 6, "G": 7, "G#": 8, "Ab": 8, "A": 9,
                                   "A#": 10, "Bb": 10, "B": 11]
        guard let rootValue = base[root] else { return [] }
        return intervals.map { QupuTranspose.sharpNames[(rootValue + $0) % 12] }
    }
}
