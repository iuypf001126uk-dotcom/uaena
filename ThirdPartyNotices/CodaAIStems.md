# CodaAIStems (Linwf2004/Coda)

- Source: https://github.com/Linwf2004/Coda (branch `ai-stems-plugin`)
- License: GNU Affero General Public License v3.0 (AGPL-3.0)

Ported and integrated natively into Coda's accompaniment engine (local-only subset):
- 6-connection parallel HTTP Range resumable `SegmentedDownloader` with `.part` + `.json` sidecar persistence, exact byte verification, and `hf-mirror.com` mirror-first + `huggingface.co` fallback.
- Local CoreML HTDemucs stem separation with cross-platform fuzzy stem cache reuse. Online separation channels from upstream (Replicate / HuggingFace Gradio Space / Custom API) are deliberately NOT included: audio never leaves the device.
- HTDemucs CoreML FP16 model optimization (`computeUnits = .all`, 1/8 overlap-add window).
- Model files are additionally verified against pinned SHA-256 digests before compilation (digests from the HuggingFace LFS metadata of dexxdean/htdemucs-coreml; Manifest.json digest computed from the official file).
