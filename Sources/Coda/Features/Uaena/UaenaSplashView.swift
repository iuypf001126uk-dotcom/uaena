import SwiftUI
#if os(iOS)
import PhotosUI
import UIKit
#endif

/// Uaena Music 开屏（网易云节奏）：亮红底白 Logo 约 1.4 秒 → 纯黑底金色
/// UAENA 大字+光扫+倒影约 3 秒，左下小字、右下纯文字跳过；支持自定义开屏图。
/// 开屏只是覆盖层，首页在底下并行加载，不阻塞启动。
enum UaenaSplashTheme: String, CaseIterable {
    case goldOnBlack
    case redStick
    case both
    case random
    var title: String {
        switch self {
        case .goldOnBlack: return "黑金 UAENA"
        case .redStick: return "深红应援棒"
        case .both: return "一起"
        case .random: return "随机"
        }
    }
}

enum UaenaSplashStore {
    static var theme: UaenaSplashTheme {
        get { UaenaSplashTheme(rawValue: UserDefaults.standard.string(forKey: "uaena.splash.theme") ?? "") ?? .both }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "uaena.splash.theme") }
    }
    /// 「一起」的顺序：true=先深红后黑金（默认，黑金在后面），false=先黑金后深红。
    static var bothRedFirst: Bool {
        get { UserDefaults.standard.object(forKey: "uaena.splash.bothRedFirst") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "uaena.splash.bothRedFirst") }
    }
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "uaena.splash.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "uaena.splash.enabled") }
    }
    static var customImageURL: URL? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let url = dir?.appendingPathComponent("UaenaSplash/custom-splash.jpg"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
    static func saveCustomImage(_ data: Data) {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let folder = dir.appendingPathComponent("UaenaSplash", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent("custom-splash.jpg"), options: .atomic)
    }
    static func clearCustomImage() {
        if let url = customImageURL { try? FileManager.default.removeItem(at: url) }
    }
}

struct UaenaSplashOverlay: ViewModifier {
    @State private var showing = UaenaSplashStore.enabled
    func body(content: Content) -> some View {
        content
        // 159：强制消失兜底改从开屏真正出现时起算（见 UaenaSplashView.start）。
        // 原先从覆盖层创建起算 5 秒，iPad 启动慢、首页布局重，开屏还没
        // 显示完整就被截掉，看着一闪而过；手机启动快所以没这问题。
        .overlay {
            if showing {
                UaenaSplashView { withAnimation(.easeOut(duration: 0.35)) { showing = false } }
                    .transition(.opacity)
                    .zIndex(999)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct UaenaSplashView: View {
    let onFinish: () -> Void
    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
    @State private var appeared = false
    @State private var customImage: Image?
    /// 本次启动实际显示的主题：随机在出现时抽定，一起默认先亮红后黑金。
    @State private var stage: UaenaSplashTheme = .goldOnBlack
    /// 黑金光扫进度 0→1（斜扫过字母，倒影同步）。
    @State private var sweep: CGFloat = 0
    /// 倒影呼吸明暗。
    @State private var reflectionGlow = false
    @State private var finished = false
    @State private var started = false

    /// 开屏短文案每日随机一句：同一天固定、跨天换（日期种子）。
    static var dailyLine: String {
        let lines = [
            "只为知恩", "今天也听知恩", "月亮代表我的心", "夜信寄给你",
            "Palette 你的色彩", "Blueming 花开时见", "Love wins all",
            "Through the Night", "Celebrity 就是你", "eight 永恒的夏天",
            "Lilac 春日再见", "Strawberry Moon", "Hold My Hand",
            "心如明月 照你归途", "一首歌的时间", "知恩在耳边",
            "Uaena 一起走", "今夜有歌 不孤单", "你的声音 是礼物",
            "慢慢听 慢慢爱", "春夏秋冬 都有你", "把心事唱给你听",
            "星光不负赶路人", "余生请多指教", "与你相遇 好幸运",
            "歌声里 有光", "今天也要幸福", "知恩 知音 知心",
            "一曲终了 意未尽", "愿你被世界温柔以待",
        ]
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        return lines[abs(day) % lines.count]
    }

    var body: some View {
        ZStack {
            if let customImage {
                customImage.resizable().scaledToFill().ignoresSafeArea()
                bottomBar(left: "Uaena Music · \(Self.dailyLine)", light: true)
            } else if stage == .redStick {
                // 亮红段（网易云式）：亮红底、中间只放白色 Logo 本身、无图标框。
                Color(red: 0.902, green: 0, blue: 0.149).ignoresSafeArea()
                // 164: iPad 启动主线程忙，入场动画常被拖住，红色段 1.4 秒内
                // Logo 还没淡入就切走了（录屏实证整段纯红无图标）。iPad 上
                // Logo 直接完整显示不走淡入，尺寸也放大；手机保持原动画。
                Image("UaenaLogoWhite").resizable().scaledToFit()
                    .frame(width: isPad ? 240 : 168, height: isPad ? 240 : 168)
                    .shadow(color: .white.opacity(isPad || appeared ? 0.35 : 0),
                            radius: isPad || appeared ? 26 : 4)
                    .opacity(isPad || appeared ? 1 : 0)
                    .scaleEffect(isPad || appeared ? 1 : 0.9)
                    .offset(y: -30)
                bottomBar(left: "Uaena Music · \(Self.dailyLine)", light: true)
            } else {
                // 黑金段：纯黑底不透首页，金字更大居中偏上，倒影渐隐+波纹呼吸。
                Color.black.ignoresSafeArea()
                VStack(spacing: 2) {
                    goldText(sweeping: true)
                    goldText(sweeping: true)
                        .scaleEffect(x: 1, y: -1)
                        .opacity(reflectionGlow ? 0.34 : 0.22)
                        .blur(radius: 1.2)
                        .mask(LinearGradient(colors: [.clear, .black.opacity(0.9)],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(height: 52)
                        .clipped()
                        .offset(x: reflectionGlow ? 1.5 : -1.5)
                }
                .offset(y: -70)
                .opacity(appeared ? 1 : 0.1)
                .blur(radius: appeared ? 0 : 7)
                .scaleEffect(appeared ? 1 : 0.96)
                bottomBar(left: "Uaena Music · \(Self.dailyLine)", light: false)
            }
        }
        .onAppear { start() }
    }

    /// 左下小字 + 右下纯文字跳过（无胶囊底）。
    private func bottomBar(left: String, light: Bool) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                Text(left)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(light ? 0.85 : 0.55))
                Spacer()
                Button("跳过") { finish() }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 34)
        }
    }

    /// 金字 + 斜光扫（mask 裁切在字母内，约 1 秒扫过）。
    private func goldText(sweeping: Bool) -> some View {
        Text("UAENA")
            .font(.system(size: 76, weight: .bold, design: .serif))
            .kerning(7)
            .foregroundStyle(LinearGradient(
                colors: [Color(red: 0.99, green: 0.90, blue: 0.60),
                         Color(red: 0.85, green: 0.66, blue: 0.27),
                         Color(red: 0.55, green: 0.40, blue: 0.12)],
                startPoint: .top, endPoint: .bottom))
            .overlay {
                if sweeping {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.85), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.45)
                            .rotationEffect(.degrees(18))
                            .offset(x: -geo.size.width * 0.6 + sweep * geo.size.width * 1.7)
                    }
                    .mask(
                        Text("UAENA")
                            .font(.system(size: 76, weight: .bold, design: .serif))
                            .kerning(7)
                    )
                    .allowsHitTesting(false)
                }
            }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinish()
    }

    private func start() {
        // 横竖屏/窗口重建会让 onAppear 再触发，只启动一次不重排计时。
        guard !started else { return }
        started = true
        // 防盖死兜底：从真正出现起算 7 秒（正常约 4.4 秒结束）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { finish() }
        loadCustomImage()
        let theme = UaenaSplashStore.theme
        stage = theme == .random
            ? (Bool.random() ? .goldOnBlack : .redStick)
            : theme == .both
                ? (UaenaSplashStore.bothRedFirst ? .redStick : .goldOnBlack)
                : (theme == .redStick ? .redStick : .goldOnBlack)
        playStage()
        if customImage != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { finish() }
        } else if theme == .both {
            // 一起：亮红约 1.4 秒 → 黑金约 3 秒（顺序可调），总约 4.4 秒，可跳过。
            let firstDuration = stage == .redStick ? 1.4 : 3.0
            let secondDuration = stage == .redStick ? 3.0 : 1.4
            DispatchQueue.main.asyncAfter(deadline: .now() + firstDuration) {
                guard !finished else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    stage = UaenaSplashStore.bothRedFirst ? .goldOnBlack : .redStick
                }
                playStage()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + firstDuration + secondDuration) { finish() }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + (stage == .redStick ? 1.4 : 3.0)) { finish() }
        }
    }

    /// 每段入场：浮现缩放；黑金段金字浮现后光扫约 1 秒、倒影呼吸。
    private func playStage() {
        appeared = false
        sweep = 0
        withAnimation(.easeOut(duration: stage == .redStick ? 0.85 : 0.9)) { appeared = true }
        if stage == .goldOnBlack {
            withAnimation(.easeInOut(duration: 1.0).delay(0.55)) { sweep = 1 }
            reflectionGlow = false
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true).delay(0.4)) {
                reflectionGlow = true
            }
        }
    }

    private func loadCustomImage() {
        guard let url = UaenaSplashStore.customImageURL,
              let data = try? Data(contentsOf: url) else { return }
        #if os(iOS)
        if let ui = UIImage(data: data) { customImage = Image(uiImage: ui) }
        #elseif os(macOS)
        if let ns = NSImage(data: data) { customImage = Image(nsImage: ns) }
        #endif
    }
}

struct UaenaSplashSettingsView: View {
    @State private var theme = UaenaSplashStore.theme
    @State private var enabled = UaenaSplashStore.enabled
    @State private var bothRedFirst = UaenaSplashStore.bothRedFirst
    @State private var hasCustom = UaenaSplashStore.customImageURL != nil
    #if os(iOS)
    @State private var pickerItem: PhotosPickerItem?
    #endif

    var body: some View {
        Form {
          Group {
            Section("开屏") {
                Toggle("显示开屏", isOn: $enabled)
                    .onChange(of: enabled) { UaenaSplashStore.enabled = $0 }
                Picker("开屏主题", selection: $theme) {
                    ForEach(UaenaSplashTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: theme) { UaenaSplashStore.theme = $0 }
                if theme == .both {
                    Picker("一起的顺序", selection: $bothRedFirst) {
                        Text("先深红，后黑金").tag(true)
                        Text("先黑金，后深红").tag(false)
                    }
                    .onChange(of: bothRedFirst) { UaenaSplashStore.bothRedFirst = $0 }
                }
            }
            Section("自定义启动图") {
                #if os(iOS)
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label(hasCustom ? "更换自定义启动图" : "选择自定义启动图", systemImage: "photo")
                }
                .onChange(of: pickerItem) { item in
                    Task {
                        if let data = try? await item?.loadTransferable(type: Data.self) {
                            UaenaSplashStore.saveCustomImage(data)
                            hasCustom = UaenaSplashStore.customImageURL != nil
                        }
                        pickerItem = nil
                    }
                }
                #endif
                if hasCustom {
                    Button("移除自定义启动图", role: .destructive) {
                        UaenaSplashStore.clearCustomImage()
                        hasCustom = false
                    }
                }
                Text("自定义启动图会全屏显示，右下角仍可跳过。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
          }
          .pageFormRows()
        }
        .pageFormStyle()
        .navigationTitle("开屏设置")
            .navigationBarTitleDisplayMode(.inline)
            .compatHiddenToolbarBackground()
    }
}
