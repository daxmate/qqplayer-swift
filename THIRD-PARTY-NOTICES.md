# 第三方许可清单（THIRD-PARTY NOTICES）

> 本文件由 `scripts/check-third-party-licenses.py --emit` 从
> `docs/third-party-licenses.json` 生成，**请勿手工编辑**。
> 修改清单请改 JSON，再重跑 --emit；CI 会校验本文件与 JSON 是否一致。

本仓库整体许可见 [LICENSE](LICENSE)，项目来源与上游附加许可见 [NOTICE.md](NOTICE.md)。

> ⚠️ 本清单只做**事实登记**（组件、版本、许可标识），**不构成法律意见**。
> 分发前请由法务复核下方「需法务确认」列出的组件。

## 概览

- SPM 依赖：22 个（直接 3 个，传递 19 个）
- 源码内置（vendored）：6 个
- 需法务确认：7 个

## SPM 依赖

| 组件 | 版本 | 许可 | 依赖类型 | 来源 |
|---|---|---|---|---|
| AVFAudioExtensions | 0.5.1 | MIT | 传递 | https://github.com/sbooth/AVFAudioExtensions |
| CDUMB | 2.0.3 | NOASSERTION | 传递 | https://github.com/sbooth/CDUMB |
| CSpeex | 1.2.1 | BSD-3-Clause | 传递 | https://github.com/sbooth/CSpeex |
| CXXAudioRingBuffer | 0.1.1 | MIT | 传递 | https://github.com/sbooth/CXXAudioRingBuffer |
| CXXDispatchSemaphore | 0.4.1 | MIT | 传递 | https://github.com/sbooth/CXXDispatchSemaphore |
| CXXMonkeysAudio | 12.13.0 | BSD-3-Clause | 传递 | https://github.com/sbooth/CXXMonkeysAudio |
| CXXRingBuffer | 0.6.1 | MIT | 传递 | https://github.com/sbooth/CXXRingBuffer |
| CXXTagLib | 2.3.0 | MPL-1.1 | 传递 | https://github.com/sbooth/CXXTagLib |
| CXXUnfairLock | 0.3.1 | MIT | 传递 | https://github.com/sbooth/CXXUnfairLock |
| flac-binary-xcframework | 0.2.0 | BSD-3-Clause | 传递 | https://github.com/sbooth/flac-binary-xcframework |
| GRDB.swift | 6.29.3 | MIT | 直接 | https://github.com/groue/GRDB.swift |
| lame-binary-xcframework | 0.1.2 | LGPL-2.0-or-later | 传递 | https://github.com/sbooth/lame-binary-xcframework |
| mpc-binary-xcframework | 0.1.2 | BSD-3-Clause AND LGPL-2.1-or-later | 传递 | https://github.com/sbooth/mpc-binary-xcframework |
| mpg123-binary-xcframework | 0.3.1 | LGPL-2.1-or-later | 传递 | https://github.com/sbooth/mpg123-binary-xcframework |
| ogg-binary-xcframework | 0.1.3 | BSD-3-Clause | 传递 | https://github.com/sbooth/ogg-binary-xcframework |
| opus-binary-xcframework | 0.3.0 | BSD-3-Clause | 传递 | https://github.com/sbooth/opus-binary-xcframework |
| SFBAudioEngine | 0.13.0 | MIT | 直接 | https://github.com/sbooth/SFBAudioEngine |
| sndfile-binary-xcframework | 0.1.2 | LGPL-2.1-or-later | 传递 | https://github.com/sbooth/sndfile-binary-xcframework |
| Sparkle | 2.10.1 | MIT | 直接 | https://github.com/sparkle-project/Sparkle |
| tta-cpp-binary-xcframework | 0.1.2 | LGPL-3.0-or-later | 传递 | https://github.com/sbooth/tta-cpp-binary-xcframework |
| vorbis-binary-xcframework | 0.1.2 | BSD-3-Clause | 传递 | https://github.com/sbooth/vorbis-binary-xcframework |
| wavpack-binary-xcframework | 0.2.0 | BSD-3-Clause | 传递 | https://github.com/sbooth/wavpack-binary-xcframework |

## 源码内置组件（vendored）

| 组件 | 许可 | 所属包 | 许可文件 |
|---|---|---|---|
| utf8cpp | Boost-1.0 | CXXTagLib | `Sources/taglib/utfcpp/LICENSE` |
| loudness_ebur128 | Apache-2.0 | SFBAudioEngine | `Sources/CSFBAudioEngine/Analysis/loudness_ebur128/LICENSE.txt` |
| bsdiff | BSD-2-Clause | Sparkle | `LICENSE` |
| ed25519 | Zlib | Sparkle | `Vendor/ed25519-sparkle/license.txt` |
| sais-lite | MIT | Sparkle | `LICENSE` |
| SUSignatureVerifier | BSD-2-Clause | Sparkle | `LICENSE` |

## 需法务确认（requiresLegalReview）

以下组件在 JSON 里标记 requiresLegalReview: true。**此处不作任何兼容性结论**，分发前需法务确认：

- **CDUMB** 2.0.3 — NOASSERTION — 非 SPDX 标准许可，需人工核对原文
- **CXXTagLib** 2.3.0 — MPL-1.1 — 弱著佐权（按文件）条款与 GPL 组合的适用性待确认
- **lame-binary-xcframework** 0.1.2 — LGPL-2.0-or-later — LGPL 组件的链接 / 分发义务待确认
- **mpc-binary-xcframework** 0.1.2 — BSD-3-Clause AND LGPL-2.1-or-later — LGPL 组件的链接 / 分发义务待确认
- **mpg123-binary-xcframework** 0.3.1 — LGPL-2.1-or-later — LGPL 组件的链接 / 分发义务待确认
- **sndfile-binary-xcframework** 0.1.2 — LGPL-2.1-or-later — LGPL 组件的链接 / 分发义务待确认
- **tta-cpp-binary-xcframework** 0.1.2 — LGPL-3.0-or-later — LGPL 组件的链接 / 分发义务待确认

## LGPL 静态链接提示

本 App 的二进制以静态方式链接了下列 **LGPL** 组件（含 XCFramework 包内的上游 C 库）。
LGPL 对静态链接通常有源码提供 / 可重新链接等义务，**本清单不作结论**，分发前（含 App Store 场景）需法务确认合规路径。

- **lame-binary-xcframework** 0.1.2 — LGPL-2.0-or-later
- **mpc-binary-xcframework** 0.1.2 — BSD-3-Clause AND LGPL-2.1-or-later
- **mpg123-binary-xcframework** 0.3.1 — LGPL-2.1-or-later
- **sndfile-binary-xcframework** 0.1.2 — LGPL-2.1-or-later
- **tta-cpp-binary-xcframework** 0.1.2 — LGPL-3.0-or-later

## 备注

- **bsdiff**：Sparkle 内置 bspatch.c / bsdiff.c（bsdiff 4.3，Colin Percival）
- **CDUMB**：DUMB 自定义许可（zlib 风格，非 SPDX 标准标识）
- **ed25519**：Sparkle 内置 orlp/ed25519 可移植实现（有改动，见 Vendor/ed25519-sparkle/alterations.txt）
- **flac-binary-xcframework**：上游 FLAC（Xiph.Org），XCFramework 二进制分发
- **lame-binary-xcframework**：上游 LAME，XCFramework 二进制分发
- **loudness_ebur128**：SFBAudioEngine 源码内置的响度（EBU R128）分析实现，随编译器编入
- **mpc-binary-xcframework**：双许可：Musepack BSD-3-Clause + libmpcdec LGPL-2.1-or-later
- **mpg123-binary-xcframework**：上游 mpg123，XCFramework 二进制分发
- **ogg-binary-xcframework**：上游 libogg（Xiph.Org），XCFramework 二进制分发
- **opus-binary-xcframework**：上游 libopus（Xiph.Org），XCFramework 二进制分发
- **sais-lite**：Sparkle 内置 sais.c / sais.h（Yuta Mori）
- **sndfile-binary-xcframework**：上游 libsndfile，XCFramework 二进制分发
- **Sparkle**：LICENSE 内含 4 个内置组件的外部许可，见 vendored 条目
- **SUSignatureVerifier**：Sparkle 内置 SUSignatureVerifier.m（Mark Hamlin）
- **tta-cpp-binary-xcframework**：上游 TTA++（tta-cpp），XCFramework 二进制分发
- **utf8cpp**：taglib 源码内置的 UTF-8 转换库
- **vorbis-binary-xcframework**：上游 libvorbis（Xiph.Org），XCFramework 二进制分发
- **wavpack-binary-xcframework**：上游 WavPack，XCFramework 二进制分发

---

生成命令：`python3 scripts/check-third-party-licenses.py --emit`
