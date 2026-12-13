# MixGlide 正式发版

- 默认走 [GitHub Actions 云端发布](docs/CLOUD-RELEASE.md#release)。先核对上游仓库、Actions 权限、目标版本及已有发布进度。发起云端任务无需本机 Xcode、私钥或替换应用。
- 按[变更范围验收](docs/RELEASE.md#before-tagging)，说明验证结果和未测风险。仅准备版本时不发布。需要安装验收用 `draft`，明确授权直接上线才用 `publish`。
- 提供运行链接、提交 SHA、标签和模式，提醒维护者审批 `production` 和后续的 `github-pages`。不要绕过审批或索取私钥。核对公开下载和线上更新源后汇报结果。

# MixGlide 本机开发与验证

- 用 `./scripts/build-beta.sh` 在独立目录构建测试版，检查签名和回归结果。
- 经本机用户授权后，可从项目根目录运行 `swift scripts/replace-running.swift build/<本次候选目录>` 替换运行版本。正常退出旧实例，保留可恢复副本。
- 界面改动应在实际运行的应用中验证。无法验证时说明原因和未测范围。
- 未经授权，不调整音量、切换音频设备、更改系统权限或启动测试音源。
- 本机截图、诊断日志和签名材料不得提交到仓库。
