# sf2ce-ios

《街头霸王2 CE（DDJ Easy Move 补丁版）》iOS 单游戏打包版。

## 设计
- 横屏全屏，Metal 渲染，AudioQueue 立体声
- 左侧八向十字键，右下 6 个拳脚（轻/中/重 × 拳/脚）
- 右下内侧 3 个独立必杀键（轻/中/重），方向决定招式：
  - 不按方向 → 波动拳（→+P）
  - 按前 → 升龙拳（↓+P）
  - 按后 → 旋风腿（↓+K）
- 玩家过到右边时点右上「换边」，前后对调

## 编译（两条路）
1. macOS + Xcode：`xcodegen generate` 后 `xcodebuild -target SF2CE`
2. 任意 Linux（无 Xcode）：`bash build-ios-linux.sh`，用 zig 直接交叉编译 Mach-O

## 兼容
arm64，iOS 11.0+，未签名 IPA（TrollStore 直接装）
