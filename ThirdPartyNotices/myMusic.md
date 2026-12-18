# myMusic (mytv-android/myMusic) aggregate roaming reference

Source:

- [mytv-android/myMusic](https://github.com/mytv-android/myMusic), GNU Affero
  General Public License, version 3 (AGPL-3.0). The multi-channel
  recommendation ("聚合漫游 2.0") design was reference-ported into this app
  via the `91vrvd/Coda` v1.4.0 upstream, which itself credits myMusic as the
  inspiration for its `AggregateFeedMixer`.

What was ported (concepts and algorithm shape, re-implemented in Swift; no
Kotlin/Android code is bundled or run):

- `Sources/Coda/Core/Player/AggregateFeedMixer.swift` — per-platform
  multi-lane selection, per-lane frequency weights (1 = 普通 / 2 = 较多 /
  3 = 更多) with weighted round-robin interleaving, conservative
  same-recording cross-platform deduplication (title + artist set + variant
  tags + duration), legacy single-mode migration, and the local
  `UserTasteProfile` re-ranking (liked songs, completion / early-skip
  signals, novelty cooldown, dislikes). Corresponds to myMusic's
  `AggregateFeedMixer` and its track normalizer/matcher.
- `Sources/Coda/Core/Player/AggregateRoamingService.swift` — the roaming
  session service (concurrent per-lane fetch, live tail replacement,
  endless extension), corresponding to myMusic's `AggregateActiveFeed`.
- `Sources/Coda/Features/Studio/AggregateRoamingSheet.swift` — the home
  banner card and multi-lane configuration sheet, corresponding to
  myMusic's `AggregateListenCard` / `AggregateListenSheet`.

Differences from myMusic / the v1.4.0 upstream port:

- Playback-feedback reporting back to a platform (Qishui `played_media`
  durations, FM dislike/trash feedback to NetEase/Qishui/etc.) is opt-in
  and off by default (`settings.aggregateRoamingReportPlaybackEnabled`);
  with it off, the taste profile is computed purely on-device.
- Lanes map onto this app's existing platform capabilities (NetEase
  heartbeat / personal FM / daily / similar, Qishui preference modes and
  scene channels, QQ/Kugou/Bodian FM / daily / recommended / similar)
  instead of myMusic's own platform integrations.

The adaptation retains the upstream AGPL-3.0 license, consistent with this
app's own AGPL-3.0 licensing. myMusic is not affiliated with this app.
