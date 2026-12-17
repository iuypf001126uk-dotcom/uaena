import SwiftUI

// Uaena 曲谱插件（156）：谱版本三路来源 + 修改曲编辑器。
// 来源性质如实标注：Uaena 扒谱版（逐首扒，确定/推测分开写）/
// 网上整理版（参照公开和弦进行整理，不整库爬版权站）/
// 生成可弹版（按和弦生成兜底）/ 我的修改版（用户编辑，本地保存）。
// 同一首歌多版本可选择切换并记住选择；编辑基于当前版本另存，
// 不覆盖其他来源版本，原版可一键恢复。

enum QupuSourceKind: String, Codable, CaseIterable {
    case transcribed, web, generated, user, imported
    var title: String {
        switch self {
        case .transcribed: return "Uaena 扒谱版"
        case .web: return "网上整理版"
        case .generated: return "生成可弹版"
        case .user: return "我的修改版"
        case .imported: return "用户导入版"
        }
    }
}

struct QupuScoreVersion: Identifiable, Hashable {
    var id: String
    var kind: QupuSourceKind
    var note: String
    var bars: [QupuTabBar]
    /// 用户自定义版本名（仅 Uaena 扒谱版，本地保存，远程更新不冲掉）。
    var customTitle: String? = nil
    var title: String { customTitle ?? kind.title }
}

/// 用户修改版持久化结构（本地保存，覆盖显示但不覆盖其他来源版本）。
struct QupuEditedScore: Codable, Hashable {
    var songID: String
    var baseVersionID: String
    var title: String
    var artist: String
    var key: String
    var tempo: Int?
    var timeSignature: String
    var bars: [QupuTabBar]
}

enum QupuVersionBuilder {
    /// 组装一首歌的全部可用版本。seed 谱为参照公开进行整理的网上整理版；
    /// 生成可弹版为分解/扫弦生成；真扒版仅在有逐小节数据时出现。
    static func versions(entry: QupuSongEntry, score: QupuScore,
                         transpose: Int, edited: QupuEditedScore?,
                         transcribedCustomName: String? = nil) -> [QupuScoreVersion] {
        var result: [QupuScoreVersion] = []
        if let edited {
            result.append(QupuScoreVersion(
                id: "user", kind: .user,
                note: "基于\(edited.baseVersionID)修改，本地保存，可一键恢复原版",
                bars: edited.bars))
        }
        if let remote = entry.tab, !remote.isEmpty {
            result.append(QupuScoreVersion(
                id: "transcribed", kind: .transcribed,
                note: "Uaena 扒谱版（已缓存）：曲库逐小节数据，确定部分与推测部分见谱面标注，离线可看",
                bars: remote.map { bar in
                    var copy = bar
                    copy.chord = QupuTranspose.chord(bar.chord, by: transpose)
                    return copy
                }))
        }
        if let hand = handTranscribed(entry: entry, score: score, transpose: transpose) {
            result.append(hand)
        }
        // 扒谱版自定义名只改显示名，不动谱数据与缓存；无自定义名时
        // 版本选择器显示「Uaena 扒谱版（已缓存）」。
        for index in result.indices where result[index].kind == .transcribed {
            result[index].customTitle = transcribedCustomName ?? "Uaena 扒谱版（已缓存）"
        }
        result.append(QupuScoreVersion(
            id: "web", kind: .web,
            note: "参照公开和弦进行整理（简化编配，歌词片段），非版权站整库搬运",
            bars: QupuTabGenerator.bars(score: score, transpose: transpose, strumVerse: true)))
        result.append(QupuScoreVersion(
            id: "generated", kind: .generated,
            note: "按和弦进行生成的可弹版（前奏/主歌分解、副歌扫弦），非原曲逐音扒谱",
            bars: QupuTabGenerator.bars(score: score, transpose: transpose)))
        return result
    }

    /// Uaena 扒谱版：仅给已逐首核对编配型的歌，确定/推测分开标注。
    /// 前奏分解型为确定部分，主歌/副歌为按进行推测的弹法。
    private static func handTranscribed(entry: QupuSongEntry, score: QupuScore,
                                        transpose: Int) -> QupuScoreVersion? {
        let known: Set<String> = ["zhaolei-chengdu", "zhaolei-nanfang-guniang",
                                  "iu-through-the-night", "iu-celebrity"]
        guard known.contains(entry.id) else { return nil }
        return QupuScoreVersion(
            id: "transcribed", kind: .transcribed,
            note: "Uaena 扒谱版（已缓存）：前奏分解型为确定部分，主歌/副歌弹法为推测，已分开标注，离线可看",
            bars: QupuTabGenerator.bars(score: score, transpose: transpose))
    }
}

// MARK: - 修改曲编辑器（深色谱面，点小节弹出编辑面板）

struct QupuEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    let entry: QupuSongEntry
    let baseVersion: QupuScoreVersion
    var onSave: (QupuEditedScore) -> Void
    var onRestore: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var key: String
    @State private var tempoText: String
    @State private var timeSignature: String
    @State private var bars: [QupuTabBar]
    @State private var editingBar: Int?
    @State private var importText = ""
    @State private var showImport = false

    init(entry: QupuSongEntry, baseVersion: QupuScoreVersion,
         edited: QupuEditedScore?,
         onSave: @escaping (QupuEditedScore) -> Void,
         onRestore: @escaping () -> Void) {
        self.entry = entry
        self.baseVersion = baseVersion
        self.onSave = onSave
        self.onRestore = onRestore
        _title = State(initialValue: edited?.title ?? entry.title)
        _artist = State(initialValue: edited?.artist ?? entry.artist)
        _key = State(initialValue: edited?.key ?? entry.key ?? "C")
        _tempoText = State(initialValue: (edited?.tempo ?? entry.tempo).map(String.init) ?? "")
        _timeSignature = State(initialValue: edited?.timeSignature ?? entry.timeSignature ?? "4/4")
        _bars = State(initialValue: edited?.bars ?? baseVersion.bars)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    metaFields
                    Text("点小节编辑和弦 / 六线音符 / 简谱 / 歌词")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                        Button { editingBar = index } label: {
                            barRow(index: index, bar: bar)
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        bars.append(QupuTabBar(id: (bars.map(\.id).max() ?? 0) + 1,
                                               section: nil, chord: bars.last?.chord ?? "C",
                                               beats: 4, notes: [], jianpu: [], lyric: ""))
                    } label: {
                        Label("加一小节", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                    }
                    exportImport
                    Button(role: .destructive) {
                        onRestore()
                        dismiss()
                    } label: {
                        Label("恢复原版（删除我的修改）", systemImage: "arrow.uturn.backward")
                            .font(.subheadline)
                    }
                }
                .padding(14)
                .padding(.bottom, 60)
            }
            .background { UaenaAwarePageBackground(fallback: Theme.LikedMusic.background(colorScheme)) }

            .navigationTitle("修改曲")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.fontWeight(.bold)
                }
            }
            .sheet(item: Binding(
                get: { editingBar.map { QupuBarEditItem(index: $0) } },
                set: { editingBar = $0?.index })) { item in
                if bars.indices.contains(item.index) {
                    QupuBarEditor(bar: $bars[item.index]) {
                        bars.remove(at: item.index)
                        editingBar = nil
                    }
                }
            }
            .sheet(isPresented: $showImport) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("导入 ChordPro / JSON").font(.headline)
                    TextEditor(text: $importText)
                        .frame(minHeight: 220)
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.4)))
                    Button("导入并覆盖当前编辑") { importScore() }
                        .fontWeight(.semibold)
                    Spacer()
                }
                .padding(16)
            }
        }
    }

    private var metaFields: some View {
        VStack(spacing: 8) {
            field("歌名", text: $title)
            field("歌手", text: $artist)
            HStack(spacing: 8) {
                field("调", text: $key)
                field("拍速", text: $tempoText)
                field("拍号", text: $timeSignature)
            }
        }
        .padding(.vertical, 4)
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary)
                .frame(width: 36, alignment: .leading)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func barRow(index: Int, bar: QupuTabBar) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if let section = bar.section {
                        Text(section).font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    Text(bar.chord).font(.subheadline.weight(.bold).monospaced())
                        .foregroundStyle(Theme.accent)
                    Text("\(bar.beats)/4").font(.caption2).foregroundStyle(.secondary)
                    Text("\(bar.notes.count) 音").font(.caption2).foregroundStyle(.secondary)
                }
                Text(bar.lyric.isEmpty ? "（无歌词）" : bar.lyric)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
    }

    private var exportImport: some View {
        HStack(spacing: 14) {
            ShareLink(item: exportJSON) {
                Label("导出 JSON", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
            }
            ShareLink(item: exportChordPro) {
                Label("导出 ChordPro", systemImage: "doc.text")
                    .font(.subheadline.weight(.semibold))
            }
            Button {
                showImport = true
            } label: {
                Label("导入", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private var currentEdited: QupuEditedScore {
        QupuEditedScore(songID: entry.id, baseVersionID: baseVersion.title,
                        title: title, artist: artist, key: key,
                        tempo: Int(tempoText), timeSignature: timeSignature,
                        bars: bars)
    }
    private var exportJSON: String {
        guard let data = try? JSONEncoder().encode(currentEdited),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }
    private var exportChordPro: String {
        var lines = ["{title: \(title)}", "{artist: \(artist)}", "{key: \(key)}",
                     "{time: \(timeSignature)}"]
        if let tempo = Int(tempoText) { lines.append("{tempo: \(tempo)}") }
        var section: String?
        for bar in bars {
            if let name = bar.section, name != section {
                lines.append("{comment: \(name)}")
                section = name
            }
            lines.append("[\(bar.chord)]\(bar.lyric)")
        }
        return lines.joined(separator: "\n")
    }

    private func importScore() {
        let text = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(QupuEditedScore.self, from: data) {
            title = decoded.title; artist = decoded.artist; key = decoded.key
            tempoText = decoded.tempo.map(String.init) ?? ""
            timeSignature = decoded.timeSignature; bars = decoded.bars
        } else {
            let parsed = QupuChordPro.parse(text)
            if let value = parsed.title { title = value }
            if let value = parsed.artist { artist = value }
            if let value = parsed.key { key = value }
            if let value = parsed.tempo { tempoText = String(value) }
            if let value = parsed.timeSignature { timeSignature = value }
            bars = QupuTabGenerator.bars(score: parsed, transpose: 0)
        }
        showImport = false
    }

    private func save() {
        onSave(currentEdited)
        dismiss()
    }
}

private struct QupuBarEditItem: Identifiable {
    var index: Int
    var id: Int { index }
}

/// 单小节编辑面板：段落/和弦/拍数/歌词/简谱/六线音符（弦位品位技巧）。
struct QupuBarEditor: View {
    @Binding var bar: QupuTabBar
    var onDeleteBar: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var jianpuText: String

    init(bar: Binding<QupuTabBar>, onDeleteBar: @escaping () -> Void) {
        _bar = bar
        self.onDeleteBar = onDeleteBar
        _jianpuText = State(initialValue: bar.wrappedValue.jianpu
            .map { "\($0.degree)" }.joined(separator: " "))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("小节") {
                    TextField("段落名（前奏/主歌/副歌…）",
                              text: Binding(get: { bar.section ?? "" },
                                            set: { bar.section = $0.isEmpty ? nil : $0 }))
                    TextField("和弦", text: $bar.chord)
                    Stepper("拍数 \(bar.beats)/4", value: $bar.beats, in: 2...6)
                    TextField("歌词", text: $bar.lyric)
                    HStack {
                        Text("简谱数字").foregroundStyle(.secondary)
                        TextField("如 1 3 5 1", text: $jianpuText)
                            .onChange(of: jianpuText) { value in
                                let degrees = value.split(separator: " ")
                                    .compactMap { Int($0) }
                                bar.jianpu = degrees.enumerated().map { index, degree in
                                    QupuJianpuNote(degree: min(max(degree, 0), 7),
                                                   beat: Double(index) * 0.5)
                                }
                            }
                    }
                }
                Section("六线音符（弦 1=高音e … 6=低音E，0=扫弦）") {
                    ForEach(Array(bar.notes.enumerated()), id: \.offset) { index, _ in
                        noteRow(index)
                    }
                    .onDelete { bar.notes.remove(atOffsets: $0) }
                    Button {
                        bar.notes.append(QupuTabNote(
                            string: 3, fret: 0,
                            beat: Double(bar.notes.count) * 0.5))
                    } label: {
                        Label("加音符", systemImage: "plus.circle")
                    }
                }
                Section {
                    Button(role: .destructive) { onDeleteBar() } label: {
                        Label("删除这一小节", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("编辑小节")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.fontWeight(.bold)
                }
            }
        }
    }

    @ViewBuilder
    private func noteRow(_ index: Int) -> some View {
        if bar.notes.indices.contains(index) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Stepper("弦 \(bar.notes[index].string)",
                            value: $bar.notes[index].string, in: 0...6)
                    Stepper("品 \(bar.notes[index].fret ?? -1)",
                            value: Binding(get: { bar.notes[index].fret ?? -1 },
                                           set: { bar.notes[index].fret = $0 < 0 ? nil : $0 }),
                            in: -1...24)
                }
                HStack(spacing: 10) {
                    Picker("技巧", selection: $bar.notes[index].technique) {
                        Text("普通").tag(QupuTabTechnique.none)
                        Text("闷音×").tag(QupuTabTechnique.mute)
                        Text("滑音").tag(QupuTabTechnique.slide)
                        Text("击勾弦").tag(QupuTabTechnique.hammer)
                        Text("下扫").tag(QupuTabTechnique.strumDown)
                        Text("上扫").tag(QupuTabTechnique.strumUp)
                    }
                    .pickerStyle(.menu)
                    Stepper("拍位 \(String(format: "%.1f", bar.notes[index].beat))",
                            value: $bar.notes[index].beat, in: 0...3.5, step: 0.5)
                }
                if bar.notes[index].technique == .slide {
                    Stepper("滑到品 \(bar.notes[index].slideTo ?? 0)",
                            value: Binding(get: { bar.notes[index].slideTo ?? 0 },
                                           set: { bar.notes[index].slideTo = $0 }),
                            in: 0...24)
                }
            }
        }
    }
}
