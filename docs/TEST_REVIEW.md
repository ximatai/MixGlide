# 隔离测试与音频边界复核

在 the test Mac 的 AppMixer 目录运行 `./Tests/run-route-dsp.sh`。脚本从生产 Swift 和 C 源码编译独立测试进程，最低部署目标为 arm64 macOS 26.0。本次环境为 macOS 27.2.1 (26B131)、Xcode 27.2 (27B52) 和 Swift 6.4.2（Swift 6 语言模式）。本机执行结果为 PASS，退出码为 0。

| 测试 | 覆盖 |
| --- | --- |
| 显式输出 | 用 UID 匹配，默认设备变化不覆盖显式选择；断开时等待，同名设备无法冒充；同 UID 重连时更新 HAL 对象 ID。 |
| 跟随系统 | 默认设备变化时更新选择，默认设备不在支持列表时等待，手动清除显式 UID 后才跟随系统。 |
| 偏好 | 编解码保留音量、静音与 UID；解除静音恢复原音量；100%、未静音且跟随系统时清除定制标记。 |
| 格式 | 验证 packed native Float32 交错和非交错立体声，拒绝非本机字节序和错误的交错帧长度。 |
| DSP | 将合成交错 Float32 缓冲区直接送入生产回调；首个缓冲区从第一帧静音，解除静音时输出不超过设定增益，左或右单侧信号均计为有效并保持原声道。空输入增加 IO 回调计数，输出归零且有效帧计数不增加。 |

测试对路由选择使用合成设备列表，对 DSP 使用进程内数组。测试运行期间不会启动 AppMixer、查询设备、建立 tap 或产生可听声音。定制标记测试只覆盖释放条件中的偏好判断，实际停用、注销回调与资源释放需要另行验证。

## 代码复核发现的风险和人工验收

- **输入流与声道。** 聚合设备包含 tap 作为输入，SDK 将 `kAudioTapPropertyFormat` 定义为聚合设备可访问的 tap 数据格式。实体验证仍需核对 tap 到 IOProc 缓冲区的映射，特别是带输入的 USB 耳麦、非交错布局及采样率变化。用低音量的左右交替信号确认没有串声或把物理输入送回输出。[Apple Core Audio tap 样例](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
- **停止与释放。** 回调 context 的生命周期应覆盖 IOProc 注册期，包括设备移除后 HAL 返回错误的情况。正常退出、设备拔出、睡眠和快速切换时，记录 Stop、注销与聚合设备销毁结果，再确认 AppMixer 退出后源应用恢复原始输出。[Apple AudioDeviceDestroyIOProcID 文档](https://developer.apple.com/documentation/coreaudio/audiodevicedestroyioprocid(_:_:))
- **源应用静音。** 路由决策等待时不选择内置扬声器。若 macOS 在调整源 tap 前已迁移到扬声器、更早启用新的辅助进程，或拒绝捕获，无声无法由路由决策测试证明。以低音量在明确选择耳机后断开，观察 UI、原始应用实际声音和重连，随后手动切回跟随系统。另测授权拒绝和恢复授权。SDK 头文件说明 `mutedWhenTapped` 的静音依赖 tap 被读取，和持续 `muted` 的语义有区别。[Apple CATapMuteBehavior 文档](https://developer.apple.com/documentation/coreaudio/catapmutebehavior)
- **恢复和输出状态。** IOProc 回调推进、源输入有样本、样本写入 HAL 输出缓冲区、设备实际发声是不同的观测。播放中切换默认、暂停后继续、辅助进程重启和睡眠唤醒后，逐步对照 UI 状态与设备上的声音。单测没有执行授权、睡眠或设备操作。[Apple Core Audio tap 样例](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)

## 主 Agent 最终集成记录

复核后已收紧生产路径：输出设备只要声明输入流就先拒绝，聚合输入必须唯一；不以格式相同冒充物理来源已知。回调核对声道总数，异常布局只写零。停止时先原子归零，成功注销且 in-flight 计数归零后才释放 C 状态；不确定时隔离并阻止新路由。失败指纹排除增益变化，设备/进程变化允许重新尝试，停止推进的输出帧最多一次同路由恢复。快照序号、启动时安装 delegate 和异步退出所有者也已补上。最终源码再次运行该脚本通过。上述修正仍未替代本页的真实权限/设备/听感验收。
