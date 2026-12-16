import PhotosUI
import SwiftUI

/// 背景定制面板：选图、透明度/模糊/暗化/玻璃透明度滑杆、
/// 一键用到全局、恢复默认。改动实时持久化并作用于当前页面
/// （面板半透明玻璃底，垫在页面背景层上预览即页面）。
///
/// 面板内容可滚动：半屏 detent 下内容比面板高，不滚动的话
/// 「一键用到全局」和「恢复默认」会被裁在屏幕外。
/// 恢复默认是独立入口，与一键用到全局分开，点了先确认。
struct UaenaBackgroundSettingsView: View {
    /// 本页背景定制 key；"global" 即改全局默认。
    var pageKey: String = UaenaBackgroundStore.globalKey
    /// 页面名，仅用于文案（如「首页」）；nil 时用通用说法。
    var pageTitle: String?
    /// 改动后回调，供 UIKit/AppKit 宿主刷新背板；SwiftUI 侧可不传。
    var onChange: (() -> Void)?

    @ObservedObject private var store = UaenaBackgroundStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var params: UaenaBackgroundParams = .default
    @State private var loaded = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var status: String?
    @State private var confirmApplyToGlobal = false
    @State private var confirmReset = false
    @State private var cropRequest: UaenaBackgroundCropRequest?

    private var isGlobal: Bool { pageKey == UaenaBackgroundStore.globalKey }
    private var pageName: String { pageTitle ?? "当前页面" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(isGlobal
                     ? "改的是全局背景，全 App 跟随全局的页面统一生效；图片只存本机"
                     : "改的是\(pageName)的背景，未定制的页面跟随全局；图片只存本机")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                preview

                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("从相册选择背景图", systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)

                // 已有图可直接重新裁剪/调整显示内容，不用重新选图。
                if store.hasImage(for: pageKey) || store.hasGlobalImage {
                    Button {
                        if let image = store.currentImageForCrop(for: pageKey) {
                            cropRequest = UaenaBackgroundCropRequest(image: image, isNewPick: false)
                        } else {
                            status = "现有背景图读不出来，请重新选择一张"
                        }
                    } label: {
                        Label("裁剪/调整", systemImage: "crop")
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.bordered)
                }

                slider("背景不透明度", value: percent(\.opacity), step: 1)
                slider("背景模糊", value: percent(\.blur), step: 1)
                slider("背景暗化", value: percent(\.dim), step: 1)
                // 玻璃透明度默认 96%、步进 2%，卡片实时跟随。
                slider("玻璃透明度", value: percent(\.glassTransparency), step: 2)

                if !isGlobal {
                    Button {
                        confirmApplyToGlobal = true
                    } label: {
                        Label("一键用到全局", systemImage: "globe")
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("一键用到全局会把本页图片与四项参数设为全局默认，并清除其他页面的单独定制")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !isGlobal {
                    Text(store.isCustomized(pageKey)
                         ? "本页已单独定制，不跟随全局变化"
                         : "本页未单独定制，当前跟随全局背景")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Divider()

                // 独立入口：与一键用到全局分开摆放，先确认再执行。
                Button(role: .destructive) {
                    confirmReset = true
                } label: {
                    Label(isGlobal ? "恢复默认（清除全局背景）"
                                   : "恢复默认（跟随全局）",
                          systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.bordered)
            }
            .padding(24)
            // 底部留足间距：最后一项与提示不被迷你播放栏/导航栏压住。
            .padding(.bottom, 160)
        }
        .uaenaBackground(pageKey: pageKey)
        .navigationTitle("自定义背景")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            guard !loaded else { return }
            loaded = true
            params = store.resolvedParams(for: pageKey)
        }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            status = "正在读取背景图…"
            Task { @MainActor in
                let data = try? await item.loadTransferable(type: Data.self)
                pickerItem = nil
                // 选图不直接套用：先降采样再进裁剪页，确认后才保存生效，
                // 取消不改原有背景。
                guard let data,
                      let image = UaenaBackgroundStore.downsampledImage(data: data) else {
                    status = "这张图读不出来，请换一张再试"
                    return
                }
                status = nil
                cropRequest = UaenaBackgroundCropRequest(image: image, isNewPick: true)
            }
        }
        .alert("一键用到全局？", isPresented: $confirmApplyToGlobal) {
            Button("取消", role: .cancel) {}
            Button("用到全局") {
                if store.applyToGlobal(from: pageKey, params: params) {
                    params = store.resolvedParams(for: pageKey)
                    status = "已用到全局：全 App 页面统一此背景，逐页差异已清除"
                } else {
                    status = "用到全局失败，全局背景未改动，请重试"
                }
                onChange?()
            }
        } message: {
            Text(store.hasImage(for: pageKey)
                 ? "把本页图片与四项参数设为全局默认，全 App 页面统一此背景，其他页面的单独定制（图片与参数）会被清除。"
                 : "本页没有单独选图：不会删除或替换现有全局图片，只把四项参数设为全局默认；其他页面的单独定制（图片与参数）会被清除，全 App 页面统一跟随全局。")
        }
        .alert("恢复默认？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) {
                if isGlobal {
                    store.resetGlobal()
                } else {
                    store.resetPage(pageKey)
                }
                onChange?()
                dismiss()
            }
        } message: {
            Text(isGlobal
                 ? "清除全局背景图与四项参数，所有跟随全局的页面恢复默认渐变。各页的单独定制不受影响。"
                 : "只清除本页的单独定制（图片与参数），改为跟随全局背景。全局背景本身不受影响。")
        }
        .modifier(UaenaBackgroundCropPresentation(request: $cropRequest) { request, cropped in
            guard let cropped else { return } // 取消：不改原有背景
            guard let saved = store.saveCroppedImage(
                cropped, for: pageKey, applyPickedParams: request.isNewPick) else {
                status = "裁剪保存失败，原背景未改动，请重试"
                return
            }
            // 同步面板状态与滑杆，避免随后操作用旧参数覆盖。
            params = saved
            status = isGlobal
                ? "背景已应用到全局；拖滑杆实时调整"
                : "背景已应用到\(pageName)；拖滑杆实时调整，或点一键用到全局"
            onChange?()
        })
    }

    private var preview: some View {
        ZStack {
            UaenaBackgroundLayer(pageKey: pageKey, fullScreen: false)
            Text("预览")
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .uaenaGlass(in: Capsule(), pageKey: pageKey)
        }
        // 预览按屏幕比例（钳制在 0.75...1.8 防手机预览过高），
        // 显示裁剪后的实际效果；iPad 横竖屏比例与真机一致。
        .aspectRatio(UaenaBackgroundCropView.screenAspectClamped, contentMode: .fit)
        .frame(maxHeight: 240)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.35), lineWidth: 1)
        }
    }

    private func percent(
        _ keyPath: WritableKeyPath<UaenaBackgroundParams, Double>
    ) -> Binding<Double> {
        Binding(
            get: { params[keyPath: keyPath] * 100 },
            set: { newValue in
                params[keyPath: keyPath] = min(max(newValue / 100, 0), 1)
                store.setParams(params, for: pageKey)
                onChange?()
            })
    }

    private func slider(_ title: String, value: Binding<Double>,
                        step: Double) -> some View {
        // 上下排布：标签与百分比各占一行两端，单行不折行
        // （iPad 横屏旧版标签列太窄、百分比折成两行），滑杆整行宽。
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                Text("\(Int(value.wrappedValue.rounded()))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Slider(value: value, in: 0...100, step: step)
                .accessibilityLabel(title)
        }
    }
}

/// 右上角玻璃定制按钮：点开本页背景定制面板。
/// 集成时放进各页 toolbar，或叠在页面右上角。
struct UaenaBackgroundCustomizeButton: View {
    var pageKey: String = UaenaBackgroundStore.globalKey
    var pageTitle: String?
    var onChange: (() -> Void)?

    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .uaenaGlass(in: Circle(), pageKey: pageKey)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("自定义背景")
        .accessibilityIdentifier("background-customize")
        .sheet(isPresented: $presented) {
            NavigationStack {
                UaenaBackgroundSettingsView(pageKey: pageKey,
                                            pageTitle: pageTitle,
                                            onChange: onChange)
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            #elseif os(macOS)
            .frame(minWidth: 420, minHeight: 560)
            #endif
        }
    }
}

// MARK: - 背景图裁剪

struct UaenaBackgroundCropRequest: Identifiable {
    let id = UUID()
    let image: PlatformImage
    /// true 为刚从相册选的新图（保存时写入推荐参数）；
    /// false 为已有图重新调整（保留现有四项参数）。
    let isNewPick: Bool
}

/// iOS 全屏呈现裁剪页（比例与真机屏幕一致），macOS 用 sheet。
private struct UaenaBackgroundCropPresentation: ViewModifier {
    @Binding var request: UaenaBackgroundCropRequest?
    let onFinish: (UaenaBackgroundCropRequest, PlatformImage?) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.fullScreenCover(item: $request) { req in
            UaenaBackgroundCropView(request: req) { cropped in
                request = nil
                onFinish(req, cropped)
            }
        }
        #else
        content.sheet(item: $request) { req in
            UaenaBackgroundCropView(request: req) { cropped in
                request = nil
                onFinish(req, cropped)
            }
            .frame(minWidth: 520, minHeight: 640)
        }
        #endif
    }
}

/// 自定义背景裁剪页：裁剪框按当前设备屏幕比例（手机/iPad 各自比例、
/// 横竖屏跟随当前方向），拖动调整显示位置、双指缩放调整显示范围，
/// 「自动适配」一键按屏幕比例居中填满（aspect fill），之后仍可微调。
/// 确认保存裁剪结果，取消不改原有背景。
struct UaenaBackgroundCropView: View {
    let request: UaenaBackgroundCropRequest
    let onFinish: (PlatformImage?) -> Void

    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStartOffset: CGSize?
    @State private var pinchStartScale: CGFloat?
    @State private var hint: String?
    @State private var autoFitted = false

    /// 当前设备屏幕宽高比（iOS 取真机屏幕，含当前横竖方向）。
    static var screenAspect: CGFloat {
        #if os(iOS)
        let bounds = UIScreen.main.bounds
        return bounds.height > 0 ? bounds.width / bounds.height : 0.5
        #else
        return 0.75
        #endif
    }

    static var screenAspectClamped: CGFloat {
        min(max(screenAspect, 0.75), 1.8)
    }

    private var imageSize: CGSize {
        #if os(iOS)
        return request.image.size
        #else
        return request.image.representations.first.map {
            CGSize(width: $0.pixelsWide, height: $0.pixelsHigh)
        } ?? request.image.size
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let frame = cropFrame(in: proxy.size)
            VStack(spacing: 16) {
                Text("裁剪背景图")
                    .font(.headline)
                    .padding(.top, 18)
                Text(hint ?? "拖动调整显示位置，双指缩放调整显示范围")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                cropCanvas(frame: frame)
                    .frame(width: frame.width, height: frame.height)

                HStack(spacing: 12) {
                    Button("取消") { onFinish(nil) }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, minHeight: 48)
                    Button("自动适配") {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            scale = 1
                            offset = .zero
                        }
                        autoFitted = true
                        hint = "已按屏幕比例居中填满，点保存生效；也可拖动微调"
                        RunLog.info(.app, "自定义背景自动适配（按屏幕比例居中填满）")
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    Button("保存") {
                        // 裁剪失败不静默当取消：留在本页明确提示。
                        if let cropped = croppedImage(frame: frame) {
                            RunLog.info(.app, "自定义背景裁剪确认（缩放 \(String(format: "%.1f", scale))x，自动适配=\(autoFitted)）")
                            onFinish(cropped)
                        } else {
                            hint = "这张图裁剪失败，请换一张再试"
                            RunLog.warning(.app, "自定义背景裁剪失败（未改动原背景）")
                        }
                    }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.ultraThinMaterial)
        .ignoresSafeArea(edges: .bottom)
    }

    /// 裁剪框：屏幕比例塞进可用区域（左右各留 20、上下留标题与按钮）。
    private func cropFrame(in size: CGSize) -> CGSize {
        let aspect = Self.screenAspect
        let maxWidth = max(size.width - 40, 100)
        let maxHeight = max(size.height - 240, 100)
        var width = maxWidth
        var height = width / aspect
        if height > maxHeight {
            height = maxHeight
            width = height * aspect
        }
        return CGSize(width: width, height: height)
    }

    /// aspect fill 基准缩放（自动适配状态）：图居中填满裁剪框。
    private func baseScale(frame: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return max(frame.width / imageSize.width, frame.height / imageSize.height)
    }

    private func clampedOffset(_ value: CGSize, frame: CGSize, scale: CGFloat) -> CGSize {
        let base = baseScale(frame: frame)
        let maxX = max((imageSize.width * base * scale - frame.width) / 2, 0)
        let maxY = max((imageSize.height * base * scale - frame.height) / 2, 0)
        return CGSize(width: min(max(value.width, -maxX), maxX),
                      height: min(max(value.height, -maxY), maxY))
    }

    private func cropCanvas(frame: CGSize) -> some View {
        let base = baseScale(frame: frame)
        let displayWidth = imageSize.width * base * scale
        let displayHeight = imageSize.height * base * scale
        return ZStack {
            Color.black.opacity(0.85)
            Image(platformImage: request.image)
                .resizable()
                .frame(width: displayWidth, height: displayHeight)
                .offset(offset)
        }
        .frame(width: frame.width, height: frame.height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.5), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in
                    if dragStartOffset == nil { dragStartOffset = offset }
                    let start = dragStartOffset ?? .zero
                    autoFitted = false
                    offset = clampedOffset(
                        CGSize(width: start.width + value.translation.width,
                               height: start.height + value.translation.height),
                        frame: frame, scale: scale)
                }
                .onEnded { _ in dragStartOffset = nil }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    if pinchStartScale == nil { pinchStartScale = scale }
                    let start = pinchStartScale ?? 1
                    autoFitted = false
                    scale = min(max(start * value, 1), 4)
                    offset = clampedOffset(offset, frame: frame, scale: scale)
                }
                .onEnded { _ in pinchStartScale = nil }
        )
        .accessibilityLabel("裁剪预览，拖动调整位置，双指缩放")
    }

    /// 按当前缩放/位移算出原图坐标的裁剪矩形并切图；失败返回 nil，
    /// 调用方保留原背景不清空。
    private func croppedImage(frame: CGSize) -> PlatformImage? {
        #if os(iOS)
        guard let cg = request.image.cgImage else { return nil }
        #else
        guard let cg = request.image.cgImage(forProposedRect: nil, context: nil,
                                             hints: nil) else { return nil }
        #endif
        let base = baseScale(frame: frame) * scale
        guard base > 0, imageSize.width > 0 else { return nil }
        // 显示坐标 -> 原图坐标（point），再换算到像素。
        let originX = ((imageSize.width * base - frame.width) / 2 - offset.width) / base
        let originY = ((imageSize.height * base - frame.height) / 2 - offset.height) / base
        let pixelScale = CGFloat(cg.width) / imageSize.width
        var rect = CGRect(x: originX * pixelScale,
                          y: originY * pixelScale,
                          width: frame.width / base * pixelScale,
                          height: frame.height / base * pixelScale)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard rect.width > 10, rect.height > 10,
              let cropped = cg.cropping(to: rect) else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cropped)
        #else
        return NSImage(cgImage: cropped,
                       size: NSSize(width: cropped.width, height: cropped.height))
        #endif
    }
}
