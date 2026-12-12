# Xcode Cloud 配置记录

日常构建与发布验证已转至 [GitHub Actions](RELEASE.md)。以下记录适用于迁移前的 Xcode Cloud 工作流，仓库迁入组织后尚未确认自动触发。

## 查看和重跑

打开 `MixGlide.xcodeproj`，按 ⌘9，在 Cloud 中选择 **MixGlide → MixGlide CI → main**。先核对提交，再展开 **Build - macOS → Logs**。查找 `PASS: MixGlide CI completed` 可确认离线检查已执行。需要重跑同一提交时，在 Overview 里点 Rebuild。

工作流由 Xcode Cloud 管理。在 Xcode 的 Integrate 菜单中可以查看和修改。仓库中的 [manifest.json](../MixGlide.xcodeproj/xcshareddata/xcodecloud/manifest.json) 关联云端产品和目标，构建使用[共享方案](../MixGlide.xcodeproj/xcshareddata/xcschemes/MixGlide.xcscheme)。

| 设置 | 当前配置 |
| --- | --- |
| 自动触发 | `main` 上任意文件变更。同一条件有更新的推送时取消旧构建 |
| 手动触发 | 选择分支启动 |
| 环境 | Xcode 与 macOS 均选 Latest Release |
| 动作 | Build · macOS · Any Mac · MixGlide。工程编译 arm64，最低系统 macOS 26 |
| 分发 | 无归档或分发动作，不上传 TestFlight |

## 验证范围

[构建后脚本](../ci_scripts/ci_post_xcodebuild.sh) 只处理 MixGlide 的 Build 动作。编译成功后依次执行以下检查，任何一项失败都会返回非零状态。结果显示在构建日志中，不单列为 XCTest 用例。

1. 检查本次 Debug 应用包的签名、沙盒权限、标识、图标、隐私清单和内测命令是否意外进入产物。Xcode 将代码放入 `MixGlide.debug.dylib` 时一并检查。Release 和本机内测包仍禁止调试权限。
2. 比对源码键、英文与简体中文目录和包内实际编译的字符串，检查权限文案、格式参数以及加长文本的格式化。不启动 MixGlide。
3. [离线回归](../Tests/run-offline-checks.sh) 使用模拟设备和内存音频缓冲区，覆盖进程归属切换、设备重连、睡眠恢复、双路 DSP、系统输出、快捷键和登录项。测试程序单独编译，不调用真实音频设备或更改系统设置。

## 本机复现

在项目根目录运行以下命令。脚本读取本次构建目录中的 Debug 包，不使用正在运行的内测包。

```sh
(
  set -eu
  export CI_DERIVED_DATA_PATH="$(mktemp -d)"
  trap 'rm -rf "$CI_DERIVED_DATA_PATH"' EXIT
  xcodebuild build -project MixGlide.xcodeproj -scheme MixGlide \
    -destination 'generic/platform=macOS' -derivedDataPath "$CI_DERIVED_DATA_PATH" \
    CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES COMPILER_INDEX_STORE_ENABLE=NO
  ./ci_scripts/ci_post_xcodebuild.sh
)
```

若日志显示找不到脚本，核对 `ci_scripts` 与工程是否同级、文件名和 Git 执行权限。若改动共享方案的构建配置，同时核对产物路径和审计模式。参考 Apple 的[自定义构建脚本](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts)与[环境变量](https://developer.apple.com/documentation/xcode/environment-variable-reference)说明。

发布前另跑 `./scripts/check-archive.sh`，按[真机验收清单](五分钟真机验收.md)验证授权、双音源听感、浏览器、麦克风桥接和设备拔插。站外签名和公证见[发布流程](RELEASE.md)。
