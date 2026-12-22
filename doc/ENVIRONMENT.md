# 新电脑开发环境

当前音乐工作线使用 dev/watch-music；见 [WATCH_HAP_BUILD.md](WATCH_HAP_BUILD.md) 和 [watchmusic/README.md](../watchmusic/README.md)。下方手机联调内容为历史计划。

## 1. 获取并核对仓库

当前仓库为公开仓库。写入需要有权限的 GitHub 账号。以下命令适用于新工作目录。已有克隆时先检查本地改动，不要覆盖。

```sh
git clone https://github.com/liu770172149/Watch6Bridge.git
cd Watch6Bridge
git status -sb
git remote -v
git rev-parse HEAD
git ls-remote origin refs/heads/main
git fsck --full
```

刚克隆的 main 应跟踪 origin/main，本地提交应与远端 main 一致。若两次查询之间有人推送，先核对最新提交。Git 对象完整性检查不能判断源码是否曾被透明加密。

在仓库根目录开启 Python 3 交互环境，粘贴以下代码。Windows 可使用 `py -3`，macOS 或 Linux 可使用 `python3`。它检查 Git 中的文本是否能解码，并比较签出后的内容。

```python
import pathlib, subprocess
git = lambda *args: subprocess.check_output(["git", *args])
paths = git("ls-files", "-z").decode().split("\0")
texts = [p for p in paths if p.endswith((".md", ".java", ".kt", ".kts", ".ets", ".ts", ".json", ".json5", ".xml", ".py"))]
assert "doc/DEVELOPMENT_PLAN_V1.md" in texts
for name in texts:
    original = git("show", "HEAD:" + name).decode("utf-8-sig")
    local = pathlib.Path(name).read_text(encoding="utf-8-sig")
    assert "\0" not in original and original.replace("\r\n", "\n") == local, name

print("Checked", len(texts), "text files")
```

在编辑器打开[首版计划](DEVELOPMENT_PLAN_V1.md)核对中文，打开 [FinTune 说明](../code/fintune/README.md)检查截图。发现乱码、文件格式错误或本地与 Git 不一致时，记录路径并暂停使用该副本构建。

## 2. 安装工具

| 工具 | 用途与检查 |
|---|---|
| Git、Python 3 | 版本管理、文档校验与后续模拟服务。记录 git --version 和 Python 版本 |
| DevEco Studio、HarmonyOS SDK、HDC | 参考 FinTune 作者环境选用 DevEco Studio 26+ 和 API 26，先核对本机 SDK 可用版本及手表固件。使用 SDK 内的 hdc list targets 检查设备 |
| Android Studio、SDK Platform-Tools、JDK | 通过 SDK Manager 配置工具，使用对应 SDK 中的 adb devices 检查手机。新工程创建时锁定与 Gradle 插件匹配的 JDK、SDK 和 Wrapper 版本 |

IDE 能使用内置工具时，终端 PATH 里可能没有对应命令。Windows 可用 `Get-Command adb,hdc,java -All` 核对来源，避免误用旧固件工具自带的 adb。工具入口见 [DevEco Studio](https://developer.huawei.com/consumer/cn/deveco-studio/) 和 [Android Studio](https://developer.android.com/studio)。

## 3. 分开处理参考工程与自研工程

- 阅读文档无需 Android 或鸿蒙 SDK。当前仓库根目录没有统一构建命令。
- 如需运行 FinTune，先复制整个 `code/fintune/` 到仓库外。在副本根目录将 `build-profile.json5.example` 复制为 `build-profile.json5`。通过 DevEco Studio 配置本机调试签名并替换模板中的占位项。用本人开发账号完成设备授权，开启手表开发者模式，用 HDC 确认目标后再运行。
- 本项目不依赖 LSPosed 或第三方宿主注入模块。
- 自研工程创建后，用 DevEco Studio 打开 `watchmusic/`，用 Android Studio 打开 `android/`。分别生成调试包，先验证两台真机可以启动首页。将实际通过的 IDE、SDK、构建命令和设备版本写入[进度](PROGRESS.md)。
- 每台机器单独配置 SDK 路径和调试签名。不要复制他人的密钥、密码、签名描述文件或 IDE 缓存到 Git。应用签名与局域网 HTTPS 身份验证分开管理。

## 4. 联调前检查

先让电脑、手机、手表加入同一可互访的 Wi-Fi 或电脑热点。确认热点没有隔离客户端。记录当前服务端显示的地址和端口，不能沿用旧热点地址。仅为测试服务放行所需的本地网络端口。

M1 先让手表访问电脑模拟服务，再切换到手机上的最小测试端点。电脑可达不能证明两个热点客户端能直接互访。用实际 HTTPS 请求判断连通性，分别检查蓝牙连接与断开时的手表网络选择。失败时依次检查路由、服务监听、客户端隔离、防火墙、证书和配对状态。不要通过关闭证书校验解决连接问题。
