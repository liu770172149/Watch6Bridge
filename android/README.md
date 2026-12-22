# Android M0 最小工程

目标手机：一加 12，ColorOS 16（用户提供；实际 Android API/固件以手机页面为准）。
构建候选：AGP 8.13.2、Gradle 8.13、JDK 17、Kotlin 2.2.21、SDK 36。
已在 GitHub Actions 完成首次 Debug APK 编译、单测与签名校验；真机未验收。不包含 HTTPS 服务或业务解析器。

1. 使用 Android Studio 打开本目录，安装 Android SDK 36，选择 JDK 17。
2. 已提交 Gradle 官方 8.13 Wrapper（脚本、JAR、分发包 SHA-256）；无需预装 Gradle。首次构建会下载 Gradle 8.13。详见 `gradle/wrapper/README.md`。
3. Windows：`gradlew.bat :app:testDebugUnitTest :app:assembleDebug`；其他平台：`./gradlew :app:testDebugUnitTest :app:assembleDebug`。
4. 使用 SDK Platform-Tools 的 adb 或 Android Studio Run 安装；APK 预期路径 `app/build/outputs/apk/debug/app-debug.apk`。
5. 在首页确认系统版本，按需要打开通知访问权限。等待服务连接后才勾选美团、饿了么或高德。
6. 切换至目标应用，触发正常业务通知，再返回查看计数。测试后停止诊断并按需撤销通知权限。

不记录通知正文、订单号、地址、设备标识、取餐码或凭据。字段存在性不等于内容可获取，也不代表解析成功。
不要求 Root、Shizuku、Dhizuku；不启动前台服务，不声明 INTERNET，不接入华为运动健康。
ColorOS 16 的通知授权、锁屏、后台调度和通知可见性均需真机验证。不得以关闭系统安全防护为默认解决方案。

## GitHub Actions 云端构建

在 `dev/m0-bootstrap` 分支修改 `android/**` 或 `.github/workflows/android-build.yml` 时自动触发 [Android Debug APK](https://github.com/liu770172149/Watch6Bridge/actions/workflows/android-build.yml)。构建执行单元测试、APK 签名验证和 SHA-256 校验文件生成。成功后从对应 Run 的 Artifacts 下载 `Watch6Bridge-debug-<commit SHA>` ZIP，解压 APK 和 SHA256SUMS.txt。产物保留 14 天。

当前仅在开发分支配置，手动 Run workflow 按钮可能要求默认分支包含工作流；可通过正常开发分支提交自动触发。不合并 main。云端 Debug APK 使用 runner 临时调试签名，不保证不同构建间可覆盖安装；若签名不同，应先备份必要数据再卸载旧调试包。真机验收仍需一加 12 / ColorOS 16。

## 自动发布 APK

成功构建后自动创建 [GitHub Releases](https://github.com/liu770172149/Watch6Bridge/releases) 开发预发布，直接提供 `Watch6Bridge-debug.apk` 与 `SHA256SUMS.txt`，不必下载 ZIP。每次使用唯一标签并指向实际构建提交，不覆盖历史版本、不标记为正式最新版本。首次发布复用已经验证的构建 49737048913，之后 Android 或工作流变更自动重新构建。发布步骤只有在构建通过或首轮已验证产物复用条件满足时运行。仓库仍为私有。

### 自动发布授权（仅需配置一次）

首次发布任务 49737950692 已成功下载并校验 APK，但创建 Release 返回 403。由于开发分支含 main 尚未收录的 workflow 文件，GitHub 的 GITHUB_TOKEN 不具备创建指向该提交的新 release 标签所需的 Workflows 写权限。参见 https://docs.github.com/en/rest/releases/releases#create-a-release 。

由仓库所有者在 GitHub 创建仅授权 Watch6Bridge 的 fine-grained PAT，设置 Contents 和 Workflows 为 Read and write，选择适当过期时间；将其保存在仓库 Actions secret `WATCH6BRIDGE_RELEASE_TOKEN`。不要把 token 发送给聊天助手或提交 Git。发布 job 专用该 secret，构建 job 继续使用默认只读 token。配置后重新运行最新失败的发布 job（Re-run failed jobs）。首次重试仍复用已通过的构建 49737048913。若 token 过期或撤销，需更新 secret。

## v0.1.1-dev 导航诊断

仅高德被主动勾选且监听已连接时，短暂读取标准通知标题、正文、展开正文。输出固定方向枚举、状态和有限距离，未识别/冲突不猜测；不读取道路名称、通知原文不保存、不记录日志、不联网。通知身份采用进程内随机盐摘要，状态全部在内存中。重复同键同状态只更新确认时间；同键无法解析时隐藏旧指令，其他通知撤销不影响当前卡片。30 秒未确认新通知隐藏旧指令，非导航结束证明。取消勾选、停止或断开监听清空。测试仅用合成样例。升级可能因临时 Debug 签名不同需卸载旧包后安装，再授权通知。

## v0.1.2-dev Shizuku 增强诊断

官方 SDK 13.1.5（https://github.com/RikkaApps/Shizuku-API，MIT）。可选，普通通知无需授权 Shizuku；仅 ADB shell UID 2000 可请求授权。不执行 shell 命令、不读取 UMS 私有内容、不使用隐藏 API。Provider 的导出、启用、声明读取权限和路径权限仅作预检，DUMP 权限不证明任何具体系统服务可访问。Dhizuku 仅检测安装状态。

高德快照在应用前台由用户开启，最多 60 秒，每秒读取活动通知，按高德白名单过滤；仅保留存在性、有限方向/距离/状态和计数。未解析原文的变化不一定被发现。OPLUS Live Alert 只检测字段是否存在。离开页面停止，无后台轮询，无网络权限。
