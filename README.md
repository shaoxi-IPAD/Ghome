# 劭希评琴 · iOS 版（越狱 iPad 可用）

安卓版「劭希评琴」的 iOS 复刻版：本地离线打分，不依赖原 App 的 `libAIPianoRoom.so` 引擎，
打分核心是自研纯算法（`ScoreAnalyzer`），逐函数移植自安卓版 Java 实现。

- 目标设备：越狱 iPad（arm64），部署目标 iOS 12.0
- 编译：GitHub Actions 的 macOS runner（本仓库已配置 `.github/workflows/build.yml`）
- 安装：下载编译产物 `ShaoXiPiano_unsigned.ipa`，用爱思助手「越狱安装 / 自签安装」推到 iPad

## 功能

| 模块 | 说明 |
|---|---|
| 曲库 | 48 首内置（MIDI + 真实 MusicXML），支持 Documents/PianoSongs 导入 .mid |
| 练习 | 麦克风 16kHz 单声道录音 → 本地逐列打分（音准/节奏/完整度），五线谱 OSMD 显示 + 红标 |
| 报告 | 两位小数总分 + 音准/节奏/完整三分项 + 错音/漏弹/多弹/音量计数 + 回听/标准/回看 |
| 回看 | 合并错误清单（同音多条合并成一行），点行自动跳谱并放大定位红圈 |
| 历史 | 本地记录（UserDefaults 持久化），可进回看、可删除 |
| 设置 | BPM 覆盖、识谱/乐句/全曲模式、C4 校准偏移 |

## 目录

```
ShaoXiPiano.xcodeproj/       工程文件（由 gen_xcodeproj.py 生成）
ShaoXiPiano/
  Info.plist                 麦克风权限、启动屏、arm64
  LaunchScreen.storyboard    黑底「劭希评琴」启动屏
  Assets.xcassets/AppIcon    黑底白「劭」+ 琴键图标（18 尺寸）
  Sources/                   Swift 源码（12 个文件）
  Resources/Songs/           48 首 MIDI + 48 首 MusicXML + catalog.json
  Resources/OSMD/            score.html + osmd.min.js（五线谱渲染）
gen_xcodeproj.py             重新生成 project.pbxproj
gen_icons_ios.py             重新生成 AppIcon
```

## 本地改代码后

改动 Swift 文件或新增文件后，运行 `python gen_xcodeproj.py` 重新生成工程（源码按目录自动收录），
提交推送即可触发云编译。

## 打分算法（与安卓一致）

1. 起音检测：能量包络 + 自适应阈值，噪声门（`ONSET_NOISE_RATIO = 0.10`）过滤微弱杂音
2. 时间对齐：用首尾起音/首尾列回归斜率 `real = A + B * score`，吸收起录时延与速度差异
3. 逐列判定：最近起音认领 → Goertzel 背景中位数音高比对 → 抢拍/拖拍/音量偏差
4. 多弹：仅统计距所有列 > ±0.25s 的孤立起音（同列重触发不算）
