// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 8dc11423 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
@preconcurrency import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

enum AutoMixPreparationError: LocalizedError {
    case itemFailed(Error?)

    var errorDescription: String? {
        switch self {
        case .itemFailed(let error):
            error?.localizedDescription
                ?? String(localized: "下一首歌曲预载失败。")
        }
    }
}

@MainActor
final class AutoMixDeckTransitionController {
    var onTransitionBegan:
        ((Int, AutoMixTransitionPlan) -> Void)?
    var onTransitionProgress: ((Double) -> Void)?
    var onPlaybackHandoff: ((Int) -> Void)?
    var onTransitionCompleted: ((Int) -> Void)?
    var onPreparationFailed:
        ((Int, Error) -> Void)?
    var onActiveDeckChanged: (() -> Void)?

    let decks: [AudioPlaybackDeck]
    private(set) var activeDeckIndex = 0

    private struct PreparedTransition {
        let identifier: Int
        let deckIndex: Int
        let itemID: UUID
        let plan: AutoMixTransitionPlan
    }

    private final class ActiveTransition {
        let identifier: Int
        let outgoingDeckIndex: Int
        let incomingDeckIndex: Int
        let plan: AutoMixTransitionPlan
        let outgoingStartPosition:
            TimeInterval
        let incomingStartPosition:
            TimeInterval
        var hasHandedOff = false
        var lastProgress = 0.0
        var lastPublishedProgress = 0.0

        init(
            identifier: Int,
            outgoingDeckIndex: Int,
            incomingDeckIndex: Int,
            plan: AutoMixTransitionPlan,
            outgoingStartPosition:
                TimeInterval,
            incomingStartPosition:
                TimeInterval
        ) {
            self.identifier = identifier
            self.outgoingDeckIndex =
                outgoingDeckIndex
            self.incomingDeckIndex =
                incomingDeckIndex
            self.plan = plan
            self.outgoingStartPosition =
                outgoingStartPosition
            self.incomingStartPosition =
                incomingStartPosition
        }
    }

    private var preparationGeneration = 0
    private var baseVolume: Float = 1
    private var deckGains: [Float] = [1, 0]
    private var preparedTransition:
        PreparedTransition?
    private var activeTransition:
        ActiveTransition?
    private var envelopeTask:
        Task<Void, Never>?
    private var wantsPlayback = false

    var activeDeck: AudioPlaybackDeck {
        decks[activeDeckIndex]
    }

    var hasPreparedTransition: Bool {
        preparedTransition != nil
            || activeTransition != nil
    }

    private var standbyDeckIndex: Int {
        activeDeckIndex == 0 ? 1 : 0
    }

    init() {
        decks = [AudioPlaybackDeck(), AudioPlaybackDeck()]
        applyOutputVolumes()
    }

    deinit {
        envelopeTask?.cancel()
    }

    func prepare(
        _ source: PlaybackSource,
        identifier: Int,
        plan: AutoMixTransitionPlan,
        httpDataSink: ((HTTPAudioDataChunk) -> Void)?,
        cachedChunkReader: ((Int64, Int) -> CachedAudioSlice?)? = nil,
        sampleSink: ((AVAudioPCMBuffer) -> Void)?
    ) async {
        guard plan.duration > 0 || plan.isGapless else { return }
        preparationGeneration += 1
        let generation = preparationGeneration
        clearStandbyDeck()
        let deckIndex = standbyDeckIndex
        let deck = decks[deckIndex]
        deckGains[deckIndex] = 0
        applyOutputVolumes()
        deck.httpDataSink = httpDataSink
        deck.cachedChunkReader = cachedChunkReader
        deck.sampleSink = sampleSink
        let ready = await deck.load(
            source.url, identifier: identifier, startAt: plan.incomingStartTime,
            bufferDuration: source.bufferDuration,
            startTimeout: source.url.isFileURL ? nil : StreamAttempts.noDataTimeout
        )
        guard generation == preparationGeneration,
              !Task.isCancelled, activeTransition == nil else { return }
        guard ready, let itemID = deck.itemID else {
            onPreparationFailed?(identifier, AutoMixPreparationError.itemFailed(deck.error))
            return
        }
        preparedTransition = PreparedTransition(
            identifier: identifier, deckIndex: deckIndex, itemID: itemID, plan: plan
        )
        startIfNeeded(wantsPlayback: wantsPlayback)
    }

    func cancel(wantsPlayback: Bool) {
        self.wantsPlayback = wantsPlayback
        preparationGeneration += 1
        envelopeTask?.cancel()
        envelopeTask = nil

        if let activeTransition {
            // Once the incoming deck owns playback, cancelling a fade must
            // retain it rather than returning to the previous song.
            let retainedIndex = activeTransition.hasHandedOff
                ? activeTransition.incomingDeckIndex
                : activeTransition.outgoingDeckIndex
            let discardedIndex = activeTransition.hasHandedOff
                ? activeTransition.outgoingDeckIndex
                : activeTransition.incomingDeckIndex
            activeDeckIndex = retainedIndex
            decks[discardedIndex].clear()
        } else if let preparedTransition {
            decks[
                preparedTransition.deckIndex
            ].clear()
        } else {
            clearStandbyDeck()
        }

        preparedTransition = nil
        activeTransition = nil
        resetAutoMixEqualizers()
        deckGains = activeDeckIndex == 0
            ? [1, 0]
            : [0, 1]
        activeDeck.rate =
            wantsPlayback ? 1 : 0
        applyOutputVolumes()
        onTransitionProgress?(0)
    }

    func reset() {
        cancel(wantsPlayback: false)
        for deck in decks {
            deck.clear()
        }
        activeDeckIndex = 0
        deckGains = [1, 0]
        applyOutputVolumes()
    }

    func setVolume(_ volume: Double) {
        baseVolume = Float(
            min(max(volume, 0), 1)
        )
        applyOutputVolumes()
    }

    func applyStudioConfiguration(_ config: StudioRenderConfiguration) {
        for deck in decks {
            deck.applyStudioConfiguration(config)
        }
    }

    func pauseAll(immediate: Bool = false) {
        wantsPlayback = false
        for deck in decks {
            deck.pause(immediate: immediate)
        }
    }

    func resumeIncomingIfNeeded() {
        wantsPlayback = true
        guard let activeTransition, !activeTransition.plan.isGapless else {
            return
        }
        let progress = currentProgress(
            for: activeTransition
        )
        decks[
            activeTransition.outgoingDeckIndex
        ].rate = outgoingRate(
            for: activeTransition,
            progress: progress
        )
        decks[
            activeTransition.incomingDeckIndex
        ].play(
            atRate:
                incomingRate(
                    for: activeTransition,
                    progress: progress
                )
        )
    }

    func startIfNeeded(wantsPlayback: Bool) {
        self.wantsPlayback = wantsPlayback
        guard activeTransition == nil, let preparedTransition, wantsPlayback,
              decks[preparedTransition.deckIndex].isReady,
              decks[preparedTransition.deckIndex].itemID == preparedTransition.itemID,
              let seconds = activeDeck.currentPlaybackTime,
              seconds >= preparedTransition.plan.outgoingStartTime else { return }
        start(preparedTransition)
    }

    /// 167：交接前最后 1.5 秒收紧引擎时钟轮询，保证无缝唤醒准时。
    var isNearPreparedStart: Bool {
        guard activeTransition == nil, let preparedTransition,
              let current = activeDeck.currentPlaybackTime else { return false }
        return preparedTransition.plan.outgoingStartTime - current <= 1.5
    }

    func finishIfOutgoingEnded(at deckIndex: Int, wantsPlayback: Bool) -> Bool {
        self.wantsPlayback = wantsPlayback
        if let activeTransition, activeTransition.outgoingDeckIndex == deckIndex {
            if activeTransition.plan.isGapless {
                finishGapless(activeTransition)
            } else {
                finish(activeTransition, wantsPlayback: wantsPlayback)
            }
            return true
        }
        if activeTransition == nil,
           let prepared = preparedTransition,
           prepared.plan.isGapless,
           deckIndex == activeDeckIndex,
           prepared.deckIndex == standbyDeckIndex,
           decks[prepared.deckIndex].isReady,
           decks[prepared.deckIndex].itemID == prepared.itemID {
            handoffGapless(prepared, wantsPlayback: wantsPlayback)
            return true
        }
        return false
    }

    /// Immediately promotes a ready standby deck (used for zero-latency manual next-track).
    func promotePreparedGapless(for identifier: Int, wantsPlayback: Bool) -> Bool {
        self.wantsPlayback = wantsPlayback
        guard activeTransition == nil,
              let prepared = preparedTransition,
              prepared.identifier == identifier,
              prepared.deckIndex == standbyDeckIndex,
              decks[prepared.deckIndex].isReady,
              decks[prepared.deckIndex].itemID == prepared.itemID else {
            return false
        }
        handoffGapless(prepared, wantsPlayback: wantsPlayback)
        return true
    }

    private func handoffGapless(_ prepared: PreparedTransition, wantsPlayback: Bool) {
        let outgoingIndex = activeDeckIndex
        let incomingIndex = prepared.deckIndex
        preparedTransition = nil
        resetAutoMixEqualizers()
        deckGains[outgoingIndex] = 0
        deckGains[incomingIndex] = 1
        activeDeckIndex = incomingIndex
        applyOutputVolumes()
        if wantsPlayback {
            decks[incomingIndex].play(atRate: 1)
        } else {
            decks[incomingIndex].pause()
        }
        decks[outgoingIndex].pause()
        decks[outgoingIndex].clear()
        onActiveDeckChanged?()
        onPlaybackHandoff?(prepared.identifier)
        onTransitionCompleted?(prepared.identifier)
    }


    private func start(
        _ prepared: PreparedTransition
    ) {
        guard prepared.deckIndex
                == standbyDeckIndex,
              decks[prepared.deckIndex]
                .itemID
                == prepared.itemID else {
            return
        }
        if prepared.plan.isGapless {
            startGapless(prepared)
            return
        }
        let outgoingPosition =
            activeDeck.currentPlaybackTime
        let incomingPosition =
            decks[prepared.deckIndex]
                .currentPlaybackTime
        let transition = ActiveTransition(
            identifier: prepared.identifier,
            outgoingDeckIndex:
                activeDeckIndex,
            incomingDeckIndex:
                prepared.deckIndex,
            plan: prepared.plan,
            outgoingStartPosition:
                outgoingPosition
                    ?? prepared.plan
                        .outgoingStartTime,
            incomingStartPosition:
                incomingPosition
                    ?? prepared.plan
                        .incomingStartTime
        )
        preparedTransition = nil
        activeTransition = transition
        deckGains[
            transition.outgoingDeckIndex
        ] = 1
        deckGains[
            transition.incomingDeckIndex
        ] = 0
        applyAutoMixEqualizer(
            progress: 0,
            transition: transition
        )
        applyOutputVolumes()
        decks[transition.incomingDeckIndex].play(
                atRate:
                    incomingRate(
                        for: transition,
                        progress: 0
                    )
            )
        onTransitionBegan?(
            transition.identifier,
            transition.plan
        )
        runEnvelope(transition)
    }

    /// Dedicated gapless hand-over: wakes the incoming deck at full volume and
    /// fades out & clears the outgoing deck without ever touching `outgoing.rate`
    /// or `outgoing.play()` (which would restart a `.stopped` deck from 0:00).
    private func startGapless(_ prepared: PreparedTransition) {
        let outgoingIndex = activeDeckIndex
        let incomingIndex = prepared.deckIndex
        let transition = ActiveTransition(
            identifier: prepared.identifier,
            outgoingDeckIndex: outgoingIndex,
            incomingDeckIndex: incomingIndex,
            plan: prepared.plan,
            outgoingStartPosition: activeDeck.currentPlaybackTime ?? prepared.plan.outgoingStartTime,
            incomingStartPosition: 0
        )
        transition.hasHandedOff = true
        preparedTransition = nil
        activeTransition = transition
        resetAutoMixEqualizers()

        deckGains[incomingIndex] = 1
        activeDeckIndex = incomingIndex
        applyOutputVolumes()
        if wantsPlayback {
            decks[incomingIndex].play(atRate: 1)
        } else {
            decks[incomingIndex].pause()
        }
        onActiveDeckChanged?()
        onPlaybackHandoff?(prepared.identifier)

        // Use sample-accurate render gain ramp on the outgoing deck instead of
        // stepped AVAudioMixerNode outputVolume updates to avoid digital clicks.
        let fadeDuration: TimeInterval = 0.08
        decks[outgoingIndex].fadeOut(duration: fadeDuration)

        envelopeTask?.cancel()
        envelopeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, self.activeTransition === transition else { return }
            self.finishGapless(transition)
        }
    }

    private func finishGapless(_ transition: ActiveTransition) {
        envelopeTask?.cancel()
        envelopeTask = nil
        activeTransition = nil
        deckGains[transition.outgoingDeckIndex] = 0
        deckGains[transition.incomingDeckIndex] = 1
        applyOutputVolumes()
        decks[transition.outgoingDeckIndex].pause()
        decks[transition.outgoingDeckIndex].clear()
        onTransitionCompleted?(transition.identifier)
    }

    private func runEnvelope(
        _ transition: ActiveTransition
    ) {
        envelopeTask?.cancel()
        envelopeTask = Task {
            @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled,
                  let current =
                    self.activeTransition,
                  current.identifier
                    == transition.identifier {
                let progress =
                    self.currentProgress(
                        for: current
                    )
                let gains =
                    AutoMixFadeEnvelope.gains(
                        at: progress,
                        curve:
                            current.plan.fadeCurve
                    )
                self.deckGains[
                    current.outgoingDeckIndex
                ] = gains.outgoing
                self.deckGains[
                    current.incomingDeckIndex
                ] = gains.incoming
                self.applyAutoMixEqualizer(
                    progress: progress,
                    transition: current
                )
                self.applyOutputVolumes()

                let outgoingPlayer =
                    self.decks[
                        current.outgoingDeckIndex
                    ]
                let incomingPlayer =
                    self.decks[
                        current.incomingDeckIndex
                    ]
                if self.wantsPlayback {
                    outgoingPlayer.rate =
                        self.outgoingRate(
                            for: current,
                            progress: progress
                        )
                    incomingPlayer.rate =
                        self.incomingRate(
                            for: current,
                            progress: progress
                        )
                } else {
                    if outgoingPlayer.rate != 0 {
                        outgoingPlayer.pause()
                    }
                    if incomingPlayer.rate != 0 {
                        incomingPlayer.pause()
                    }
                }
                self.publishProgressIfNeeded(
                    progress,
                    transition: current
                )
                self.handoffIfNeeded(current, progress: progress)
                guard self.activeTransition === current else { return }
                if progress >= 1 {
                    self.finish(
                        current,
                        wantsPlayback:
                            self.wantsPlayback
                    )
                    return
                }
                try? await Task.sleep(
                    for: .milliseconds(20)
                )
            }
        }
    }

    private func currentProgress(
        for transition: ActiveTransition
    ) -> Double {
        guard let outgoingPosition = decks[
                  transition.outgoingDeckIndex
              ].currentPlaybackTime,
              let incomingPosition = decks[
                  transition.incomingDeckIndex
              ].currentPlaybackTime else {
            return transition.lastProgress
        }

        let outgoingProgress =
            AutoMixTempoEnvelope.progress(
                forContentDuration:
                    max(
                        outgoingPosition
                            - transition
                                .outgoingStartPosition,
                        0
                    ),
                wallClockDuration:
                    transition.plan.duration,
                startRate: 1,
                endRate:
                    transition.plan
                        .outgoingEndPlaybackRate
            )
        let incomingProgress =
            AutoMixTempoEnvelope.progress(
                forContentDuration:
                    max(
                        incomingPosition
                            - transition
                                .incomingStartPosition,
                        0
                    ),
                wallClockDuration:
                    transition.plan.duration,
                startRate:
                    transition.plan
                        .incomingStartPlaybackRate,
                endRate: 1
            )
        transition.lastProgress = max(
            transition.lastProgress,
            min(
                max(
                    min(
                        outgoingProgress,
                        incomingProgress
                    ),
                    0
                ),
                1
            )
        )
        return transition.lastProgress
    }

    private func outgoingRate(
        for transition: ActiveTransition,
        progress: Double
    ) -> Float {
        AutoMixTempoEnvelope.playbackRate(
            at: progress,
            startRate: 1,
            endRate:
                transition.plan
                    .outgoingEndPlaybackRate
        )
    }

    private func incomingRate(
        for transition: ActiveTransition,
        progress: Double
    ) -> Float {
        AutoMixTempoEnvelope.playbackRate(
            at: progress,
            startRate:
                transition.plan
                    .incomingStartPlaybackRate,
            endRate: 1
        )
    }

    private func handoffIfNeeded(
        _ transition: ActiveTransition,
        progress: Double
    ) {
        guard activeTransition === transition,
              !transition.hasHandedOff,
              progress >= 0.5 else { return }
        transition.hasHandedOff = true
        activeDeckIndex = transition.incomingDeckIndex
        // Publish the new primary deck and its metadata in the same actor turn.
        onPlaybackHandoff?(transition.identifier)
    }

    private func finish(
        _ transition: ActiveTransition,
        wantsPlayback: Bool
    ) {
        guard activeTransition?.identifier
                == transition.identifier else {
            return
        }
        handoffIfNeeded(transition, progress: 1)
        guard activeTransition === transition else { return }
        envelopeTask?.cancel()
        envelopeTask = nil
        decks[
            transition.outgoingDeckIndex
        ].clear()
        activeDeckIndex =
            transition.incomingDeckIndex
        resetAutoMixEqualizers()
        activeDeck.rate =
            wantsPlayback ? 1 : 0
        deckGains = activeDeckIndex == 0
            ? [1, 0]
            : [0, 1]
        activeTransition = nil
        applyOutputVolumes()
        // 152：smart 计划让 incoming 从中段（如 12s）静音 seek 起播，
        // 初始 seek 落点若与名义位置有差，之后整首歌内容都超前/
        // 落后名义位置，歌词按名义位置高亮必然对不上（2026-12-17
        // 04:49 smart out=64 in=12 len=18.6，04:50 录屏内容超前
        // 约 9 秒）。transition 结束后对当前名义位置再 seek 一次
        // 校正：走与用户拖动相同的已验证 seek 路径，落点正确时
        // 内容回到名义位置、歌词恢复同步；落点本就正确时只是
        // 同位置重定位。fallback 计划 incoming 从 0 起播不 seek，
        // 不受影响。
        if wantsPlayback, transition.plan.incomingStartTime > 0.5,
           let nominal = activeDeck.currentPlaybackTime, nominal.isFinite {
            resyncSeek(transition, nominal: nominal)
        }
        onActiveDeckChanged?()
        onTransitionProgress?(1)
        onTransitionCompleted?(
            transition.identifier
        )
    }

    #if os(iOS)
    /// 153：校正 seek 期间的静音保活（与 PlayerService 的实例分开，
    /// 互不干扰；只在非活跃状态启用，见 resyncSeek）。
    private let resyncKeepAlive = BackgroundPlaybackKeepAlive()
    #endif
    private var resyncWatchdog: Task<Void, Never>?

    /// 153：smart 校正 seek 的安全包裹。152 日志 06:41:48 校正 seek
    /// 卡 loading 后 6 秒进程消失重开（成功两次有 keep-alive 包裹、
    /// 失败那次没有）：seek 前先取得后台任务断言+静音保活，3 秒
    /// 看门狗超时放弃本次校正按名义位置继续（不重载 deck 不停播），
    /// 目标超出已播区间（不在缓冲内）跳过，可远程关。
    /// 不做「偏差≤2 秒不 seek」：名义位置掩盖内容偏移，偏差测不出
    /// 真偏移，加阈值会把歌词错位放回来。
    private func resyncSeek(_ transition: ActiveTransition, nominal: TimeInterval) {
        let deck = activeDeck
        guard RemoteControl.shared.automixResyncEnabled else {
            PlaybackDiagnostics.note("automix resync skip \(transition.identifier) remote-off")
            return
        }
        // 已播区间门控：incoming 从 incomingStartTime 起播、transition
        // 期间一直在播，名义位置应落在该区间内；超出说明位置异常
        // （不在缓冲区间），跳过校正不冒险 seek 到未缓冲处。
        let playedCeiling = transition.plan.incomingStartTime
            + transition.plan.duration + 5
        guard deck.state == .playing, nominal <= playedCeiling else {
            PlaybackDiagnostics.note("automix resync skip \(transition.identifier) "
                + "state=\(deck.state) nominal=\(Int(nominal)) ceiling=\(Int(playedCeiling))")
            return
        }
        PlaybackDiagnostics.note("automix resync seek \(transition.identifier) "
            + "in=\(Int(transition.plan.incomingStartTime)) expect=\(Int(nominal))")
        #if os(iOS)
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = UIApplication.shared.beginBackgroundTask(
            withName: "Uaena.AutoMixResync") {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        if UIApplication.shared.applicationState != .active,
           SettingsManager.shared.backgroundTransitionKeepAlive {
            resyncKeepAlive.update(needed: true)
        }
        #endif
        let itemID = deck.itemID
        let startedAt = ContinuousClock.now
        deck.seek(to: nominal)
        resyncWatchdog?.cancel()
        resyncWatchdog = Task { @MainActor [weak self, weak deck] in
            // 轮询完成/超时：3 秒未落稳放弃校正，全程落日志带耗时。
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, let deck, deck.itemID == itemID else { break }
                let elapsed = startedAt.duration(to: .now)
                if !deck.isSeekPending {
                    PlaybackDiagnostics.note("automix resync done \(transition.identifier) "
                        + "expect=\(Int(nominal)) elapsed=\(elapsed)")
                    break
                }
                if elapsed >= .seconds(3) {
                    deck.abandonPendingSeek()
                    PlaybackDiagnostics.note("automix resync timeout \(transition.identifier) "
                        + "expect=\(Int(nominal)) elapsed=\(elapsed) abandon-keep-playing")
                    break
                }
            }
            #if os(iOS)
            self?.resyncKeepAlive.update(needed: false)
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
            }
            #endif
        }
    }

    func failPrepared(
        on deckIndex: Int,
        error: Error?
    ) {
        guard let preparedTransition,
              preparedTransition.deckIndex
                == deckIndex else {
            return
        }
        let identifier =
            preparedTransition.identifier
        decks[deckIndex].clear()
        self.preparedTransition = nil
        deckGains[deckIndex] = 0
        applyOutputVolumes()
        onPreparationFailed?(
            identifier,
            AutoMixPreparationError
                .itemFailed(error)
        )
    }

    private func clearStandbyDeck() {
        guard activeTransition == nil else {
            return
        }
        let index = standbyDeckIndex
        decks[index].clear()
        deckGains[index] = 0
        preparedTransition = nil
    }

    private func applyOutputVolumes() {
        for index in decks.indices {
            decks[index].volume =
                baseVolume * deckGains[index]
        }
    }

    private func applyAutoMixEqualizer(
        progress: Double,
        transition: ActiveTransition
    ) {
        let adjustments =
            AutoMixEqualizerEnvelope
                .adjustments(at: progress)
        decks[
            transition.outgoingDeckIndex
        ].setAutoMixEqualizer(
            lowGain:
                adjustments.outgoing.low,
            midGain:
                adjustments.outgoing.mid,
            highGain:
                adjustments.outgoing.high
        )
        decks[
            transition.incomingDeckIndex
        ].setAutoMixEqualizer(
            lowGain:
                adjustments.incoming.low,
            midGain:
                adjustments.incoming.mid,
            highGain:
                adjustments.incoming.high
        )
    }

    private func resetAutoMixEqualizers() {
        for deck in decks {
            deck.resetAutoMixEqualizer()
        }
    }

    private func publishProgressIfNeeded(
        _ progress: Double,
        transition: ActiveTransition
    ) {
        let minimumStep = max(
            0.004,
            0.08
                / max(
                    transition.plan.duration,
                    0.1
                )
        )
        guard progress >= 1
                || progress
                    - transition
                        .lastPublishedProgress
                    >= minimumStep else {
            return
        }
        transition.lastPublishedProgress =
            progress
        onTransitionProgress?(progress)
    }

    private func normalizedRate(
        _ rate: Double
    ) -> Float {
        Float(min(max(rate, 0.5), 2))
    }

}
