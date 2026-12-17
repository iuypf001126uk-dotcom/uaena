import Foundation

// Uaena 曲谱 160 真锚定：159 的跟随是「播放位置 / 整首时长 × 小节数」
// 全曲线性映射。种子谱每首只有约 49 小节、歌词只是片段（主歌片段在
// 谱面约 8%、副歌片段约 33%），线性摊到整首时长后片段必然比真实
// 演唱提前出现——用户真机反馈「谱比歌快，谱先跑到前面去了」正是
// 这个分布问题，不是滚动动画问题；预览时间轴更按默认 80 拍把 49
// 小节压到约 147 秒，同样抢拍。
//
// 160 改锚定推进，优先级：
// 1. 同步歌词锚定：播放原曲时播放器已有逐句时间戳歌词
//    （PlayerService.lyrics.synchronizedLines）。谱面歌词片段与同步
//    歌词行做文本匹配，匹配到的行时间 = 该片段起始小节/行的锚点；
//    锚点之间按真实时间插值，前奏/间奏的长间隔自动让谱面放慢，
//    推进速度跟真实演唱走，不再全曲匀速。
// 2. 首句人声锚定：片段一条都匹配不上但有同步歌词时，用第一句
//    歌词时间锚定谱面第一个带歌词的小节，前奏单独计时不摊进歌词段。
// 3. 加权兜底（无同步歌词/预览）：按段落加权分配时长——前奏/间奏/
//    尾奏权重更高、带歌词小节正常、无歌词段落居中，归一化到整首
//    时长；预览时长按拍速算小节时长（无拍速按 72，不再默认 80 抢拍）。
// 另加每首偏移/速度微调（用户真机自校准，本地记住）：谱快了就延后、
// 谱慢了就提前，速度倍率整体放慢/加快。

/// 每首歌的对齐校准（本地保存）。
struct QupuCalibration: Codable, Hashable {
    /// 偏移秒：正数 = 谱面延后（治谱比歌快），负数 = 谱面提前。
    var offset: Double = 0
    /// 速度倍率：<1 谱面整体放慢，>1 加快。
    var speed: Double = 1
    var isDefault: Bool { offset == 0 && speed == 1 }
}

/// 锚点数据格式（160 定版，调研先例 ChordPro time tags 的结构化版）：
/// 将来扒谱版下发可直接带 anchors，source 区分来源。
struct QupuAnchorPoint: Codable, Hashable {
    var barIndex: Int
    var time: Double
    var source: String  // lyric / manual / generated
}

enum QupuAnchorMode: Equatable {
    /// 同步歌词片段锚定，附锚点数。
    case lyricAnchored(Int)
    /// 首句人声时间锚定。
    case vocalStart
    /// 无同步歌词，加权兜底。
    case weighted
    var label: String {
        switch self {
        case .lyricAnchored(let count): return "歌词锚定中 · \(count) 处"
        case .vocalStart: return "按首句歌词锚定"
        case .weighted: return "按段落加权跟随"
        }
    }
}

/// 锚定映射：真实时间（秒）→ 谱面连续位置（小节或行，0...unitCount）。
struct QupuAnchorMap {
    /// (时间, 位置) 锚点，时间与位置都单调不减。
    let points: [(time: Double, position: Double)]
    let mode: QupuAnchorMode
    let unitCount: Int

    func position(at time: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if time <= first.time { return first.position }
        if time >= last.time { return last.position }
        for index in 1..<points.count where time <= points[index].time {
            let a = points[index - 1]
            let b = points[index]
            let span = b.time - a.time
            guard span > 0 else { return b.position }
            let fraction = (time - a.time) / span
            return a.position + (b.position - a.position) * fraction
        }
        return last.position
    }

    /// 反查：谱面位置 → 时间（段落跳转/从这里播用）。
    func time(atPosition position: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if position <= first.position { return first.time }
        if position >= last.position { return last.time }
        for index in 1..<points.count where position <= points[index].position {
            let a = points[index - 1]
            let b = points[index]
            let span = b.position - a.position
            guard span > 0 else { return b.time }
            let fraction = (position - a.position) / span
            return a.time + (b.time - a.time) * fraction
        }
        return last.time
    }
}

enum QupuAnchorEngine {
    /// 一个谱面单元（小节或歌词行）：歌词文本、段落名、拍数权重基数。
    struct Unit {
        var lyric: String
        var section: String?
        var beats: Int = 4
    }

    /// 构建锚定映射。
    /// - syncedLines: 同步歌词（时间, 文本），无则传空。
    /// - duration: 整首时长（真播放）或预览时长。
    static func build(units: [Unit],
                      syncedLines: [(time: Double, text: String)],
                      duration: Double,
                      manualAnchors: [QupuAnchorPoint] = []) -> QupuAnchorMap {
        let total = Double(max(units.count, 1))
        let safeDuration = max(duration, 1)
        let fragments = lyricFragments(units: units)
        let usableSynced = syncedLines
            .filter { $0.time >= 0 && $0.time < safeDuration && !$0.text.isEmpty }
            .sorted { $0.time < $1.time }

        // 1) 片段文本匹配锚定：DP 单调序列对齐（调研定版，借
        // practicekit 和弦时间轴+LRC 吸附思路自研，不抄代码）。
        // 保序对齐使重复副歌靠顺序区分，匹配不上跳过不瞎猜。
        var anchors: [(time: Double, position: Double)] = []
        if !fragments.isEmpty, !usableSynced.isEmpty {
            let scores: [[Double]] = fragments.map { fragment in
                usableSynced.map { matchScore(fragment: fragment.text, line: $0.text) }
            }
            // dp[i][j] = 前 i 个片段与前 j 行同步歌词的最优总分。
            var dp = [[Double]](repeating: [Double](repeating: 0,
                                count: usableSynced.count + 1),
                                count: fragments.count + 1)
            for i in 1...fragments.count {
                for j in 1...usableSynced.count {
                    var best = max(dp[i - 1][j], dp[i][j - 1])
                    if scores[i - 1][j - 1] >= 0.5 {
                        best = max(best, dp[i - 1][j - 1] + scores[i - 1][j - 1])
                    }
                    dp[i][j] = best
                }
            }
            var i = fragments.count
            var j = usableSynced.count
            var matched: [(time: Double, position: Double)] = []
            while i > 0, j > 0 {
                if scores[i - 1][j - 1] >= 0.5,
                   abs(dp[i][j] - (dp[i - 1][j - 1] + scores[i - 1][j - 1])) < 0.0001 {
                    matched.append((usableSynced[j - 1].time,
                                    Double(fragments[i - 1].unit)))
                    i -= 1; j -= 1
                } else if dp[i - 1][j] >= dp[i][j - 1] {
                    i -= 1
                } else {
                    j -= 1
                }
            }
            anchors = matched.reversed()
        }
        // 手动锚点优先级最高：同位置覆盖歌词锚点。
        for manual in manualAnchors where manual.time >= 0 && manual.time < safeDuration {
            anchors.removeAll { abs($0.position - Double(manual.barIndex)) < 0.5 }
            anchors.append((manual.time, Double(manual.barIndex)))
        }
        anchors.sort { $0.time < $1.time }
        if !anchors.isEmpty {
            var points: [(time: Double, position: Double)] = [(0, 0)]
            for anchor in anchors where anchor.time > points.last!.time
                && anchor.position > points.last!.position {
                points.append(anchor)
            }
            // 尾段：最后一个锚点到结尾按剩余小节插值到整首时长，
            // 尾奏留白不让谱面提前跑完。
            if points.last!.position < total {
                points.append((safeDuration, total))
            }
            return QupuAnchorMap(points: points,
                                 mode: .lyricAnchored(anchors.count),
                                 unitCount: units.count)
        }

        // 2) 首句人声锚定：前奏单独计时，第一个带歌词单元对齐首句。
        if let firstVocal = usableSynced.first,
           let firstLyricUnit = fragments.first?.unit ?? units.firstIndex(where: {
               !$0.lyric.trimmingCharacters(in: .whitespaces).isEmpty
           }),
           firstVocal.time > 1, firstLyricUnit > 0 {
            let points: [(time: Double, position: Double)] = [
                (0, 0),
                (firstVocal.time, Double(firstLyricUnit)),
                (safeDuration, total),
            ]
            return QupuAnchorMap(points: points, mode: .vocalStart,
                                 unitCount: units.count)
        }

        // 3) 加权兜底：前奏/间奏/尾奏更慢，歌词段正常。
        var points: [(time: Double, position: Double)] = [(0, 0)]
        let weights = units.map { unit -> Double in
            let section = unit.section ?? ""
            let base = Double(max(unit.beats, 1)) / 4
            if section.contains("前奏") || section.contains("间奏")
                || section.contains("尾奏") {
                return base * 1.8
            }
            return unit.lyric.isEmpty ? base * 1.25 : base
        }
        let weightTotal = max(weights.reduce(0, +), 0.001)
        var accumulated = 0.0
        for (index, weight) in weights.enumerated() {
            accumulated += weight
            points.append((safeDuration * accumulated / weightTotal,
                           Double(index + 1)))
        }
        return QupuAnchorMap(points: points, mode: .weighted,
                             unitCount: units.count)
    }

    /// 谱面歌词片段：连续带歌词单元拼成一句（159 均分后的小节块
    /// 拼回去就是完整片段），记录起始单元。段落变化处断开。
    static func lyricFragments(units: [Unit]) -> [(unit: Int, text: String)] {
        var fragments: [(unit: Int, text: String)] = []
        var index = 0
        while index < units.count {
            let text = units[index].lyric.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { index += 1; continue }
            var joined = text
            var end = index + 1
            while end < units.count {
                let next = units[end].lyric.trimmingCharacters(in: .whitespaces)
                if next.isEmpty || units[end].section != nil { break }
                joined += next
                end += 1
            }
            if QupuText.normalize(joined).count >= 3 {
                fragments.append((index, joined))
            }
            index = end
        }
        return fragments
    }

    /// 片段与同步歌词行匹配分 0...1：归一化后包含关系优先，
    /// 否则最长公共子串占比。韩文/中文/英文都按字比。
    static func matchScore(fragment: String, line: String) -> Double {
        let a = Array(QupuText.normalize(fragment))
        let b = Array(QupuText.normalize(line))
        guard a.count >= 3, !b.isEmpty else { return 0 }
        let aString = String(a)
        let bString = String(b)
        if bString.contains(aString) || aString.contains(bString) {
            return Double(min(a.count, b.count)) / Double(max(a.count, b.count)) * 0.5 + 0.5
        }
        // 最长公共子串（片段与行都不长，DP 可接受；构建时算一次）。
        var previous = [Int](repeating: 0, count: b.count + 1)
        var longest = 0
        for i in 1...a.count {
            var current = [Int](repeating: 0, count: b.count + 1)
            for j in 1...b.count where a[i - 1] == b[j - 1] {
                current[j] = previous[j - 1] + 1
                longest = max(longest, current[j])
            }
            previous = current
        }
        return Double(longest) / Double(a.count)
    }
}
