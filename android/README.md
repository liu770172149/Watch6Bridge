# Android M0 最小工程

目标手机：一加 12，ColorOS 16（用户提供；实际 Android API/固件以手机页面为准）。
构建候选：AGP 8.13.2、Gradle 8.13、JDK 17、Kotlin 2.2.21、SDK 36。
此工程尚未编译，不包含 HTTPS 服务或业务解析器。

1. 使用 Android Studio 打开本目录，安装 Android SDK 36，选择 JDK 17。
2. 首次使用可信的本地 Gradle 8.13 安装生成 Wrapper（此提交没有 Wrapper 二进制或脚本）：`gradle wrapper --gradle-version 8.13 --distribution-type bin`。
3. Windows：`gradlew.bat :app:testDebugUnitTest :app:assembleDebug`；其他平台：`./gradlew :app:testDebugUnitTest :app:assembleDebug`。
4. 使用 SDK Platform-Tools 的 adb 或 Android Studio Run 安装；APK 预期路径 `app/build/outputs/apk/debug/app-debug.apk`。
5. 在首页确认系统版本，按需要打开通知访问权限。等待服务连接后才勾选美团、饿了么或高德。
6. 切换至目标应用，触发正常业务通知，再返回查看计数。测试后停止诊断并按需撤销通知权限。

不记录通知正文、订单号、地址、设备标识、取餐码或凭据。字段存在性不等于内容可获取，也不代表解析成功。
不要求 Root、Shizuku、Dhizuku；不启动前台服务，不声明 INTERNET，不接入华为运动健康。
ColorOS 16 的通知授权、锁屏、后台调度和通知可见性均需真机验证。不得以关闭系统安全防护为默认解决方案。
