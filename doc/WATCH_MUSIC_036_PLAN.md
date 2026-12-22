# Watch6Bridge Music 0.3.6-dev 功能开发计划

本轮迭代聚焦以下 **3 项功能**（明确**不包含** Audio Station MP3 省流模式兼容）：

1. **群晖 Audio Station 歌单 / 专辑 / 歌手浏览**
2. **本地收藏（红心 / 喜欢）**（手表本地按音源/服务器独立保存）
3. **睡眠定时关闭（Sleep Timer）**（到期保存断点、停止播放并退出应用界面）

---

## 一、功能设计与模块拆分

### 1. 群晖 Audio Station 歌单 / 专辑 / 歌手浏览

目标接入接口（由 `SYNO.API.Info` 动态发现）：
- `SYNO.AudioStation.Playlist`（v1–3，`AudioStation/playlist.cgi`）
- `SYNO.AudioStation.Album`（v1–3，`AudioStation/album.cgi`）
- `SYNO.AudioStation.Artist`（v1–4，`AudioStation/artist.cgi`）

**涉及文件：**
- `watchmusic/entry/src/main/ets/sources/synology/SynologyApiDiscovery.ets`
  - 扩展公开接口发现查询，将 `Playlist` / `Album` / `Artist` 作为**可选接口**（缺失时不阻断基础登录与文件夹/全部歌曲浏览）。
- `watchmusic/entry/src/main/ets/sources/synology/SynologyProtocol.ets`
  - 扩展 `SynoData` 支持 `playlists`、`albums`、`artists` 返回结构。
  - 新增虚拟目录 ID 编解码与解析：
    - 首页入口：`as:playlists`（歌单）、`as:folders`（文件夹）、`as:albums`（专辑）、`as:artists`（歌手）、`as:songs`（全部歌曲）
    - 二级展开：`as:playlist:<id>`（歌单内歌曲）、`as:album:<encodedAlbum>|<encodedAlbumArtist>`（专辑内歌曲）、`as:artist:<encodedArtist>`（该歌手全部歌曲，跳过专辑层以减少手表圆屏点击层级）
  - 新增对应列表映射函数，复用现有 100 条/页分页（`as:page:<offset>:<parent>`）及顺序播放跨页连播机制。
- `watchmusic/entry/src/main/ets/sources/synology/SynologyClient.ets`
  - `getUserViews`：按服务端实际发现的能力返回入口列表（歌单、文件夹、专辑、歌手、全部歌曲）。
  - `getItems`：根据虚拟 `parentId` 分发到 `Playlist.list` / `Playlist.getinfo`、`Album.list`、`Artist.list` 及带过滤条件（`album` / `album_artist` / `artist`）的 `Song.list`。

---

### 2. 本地收藏（红心 / 喜欢）

- **存储策略**：仅存手表本地，使用独立 `preferences` 存储（`watch6bridge_favorites`），按音源、规范化服务器地址、账号 ID 三项分桶隔离，避免退出登录或切换服务器时丢失或串数据。
- **隐私与安全**：仅保存 `{ id, name, artist, durationMs }`，严格不保存任何认证 URL 或会话令牌。
- **涉及文件**：
  - 新增 `watchmusic/entry/src/main/ets/common/FavoritesStore.ets`
    - 提供 `load`、`toggle`、`isFavorite`、`list` 方法及变更版本计数，供播放页红心按钮和「我的收藏」列表实时同步。
  - `watchmusic/entry/src/main/ets/common/MusicClient.ets`
    - 在 `getUserViews` 首位统一注入 `{ id: 'local:favorites', name: '我的收藏', collectionType: 'music' }`（Audio Station 与 Jellyfin 共用）。
    - 在 `getItems` 中拦截 `local:favorites`，直接返回当前音源/服务器的本地收藏曲目列表，复用现有 `BrowsePage` 列表与起播逻辑。
  - `watchmusic/entry/src/main/ets/pages/PlayerPage.ets`
    - 底部控制栏调整为 4 图标（`space: 18` 适配圆屏防误触）：**播放模式 / 红心收藏 / 音量 / 播放列表**。
    - 红心显示为空心或实心红色，持久化成功后更新；失败提示。单个账号桶最多 500 首。

---

### 3. 睡眠定时关闭（Sleep Timer）

- **预设档位**：`关闭`、`播完本曲`、`15 分钟`、`30 分钟`、`45 分钟`、`60 分钟`。
- **到期行为**：
  1. 先捕获真实播放位置并提交书签；「播完本曲」保存本曲起点、不推进下一首。
  2. 停止播放、释放 `AVPlayer` 与 `SessionService`（后台长时任务）；
  3. 等待书签写入和资源释放，再用 `terminateSelf()` 关闭应用界面。写入失败时停播并保留界面提示；不绕过现有群晖断点策略（只有 HTTPS 且启用记住登录才跨冷启动保留）。
- **涉及文件**：
  - 新增 `watchmusic/entry/src/main/ets/common/SleepTimer.ets`
    - 纯逻辑计时状态管理（支持 `off` / `track` / 分钟倒计时，格式化剩余展示文案如 `15m`、`本曲后停`）。
  - `watchmusic/entry/src/main/ets/common/PlayerModel.ets`
    - 暴露 `@Observed` 字段 `sleepMode`、`sleepLabel` 及设置方法 `setSleepTimer(mode)`。
    - 在 `completed` 事件中处理「播完本曲」模式：不推进下一首，直接执行到期保存与退出。
    - 退出/切音源时自动清理定时句柄。
  - `watchmusic/entry/src/main/ets/views/MenuPanel.ets`
    - 在「播放设置」中新增 `睡眠定时` 入口行及档位选择子页。
  - `watchmusic/entry/src/main/ets/pages/PlayerPage.ets`
    - 当睡眠定时开启时，在播放页顶部显示倒计时小标（如 `⏱ 15m` / `本曲后停`），点击可弹出快捷面板修改档位或取消。

---

## 二、版本与文档更新

- `watchmusic/AppScope/app.json5` 与 `watchmusic/entry/src/main/ets/common/JellyfinClient.ets`：原功能计划基线为 `0.3.6-dev`（`versionCode: 10`）；当前验收使用 main 的 `0.3.6-fix1`（`versionCode: 12`），另含缓冲满后续传修复。
- `doc/PROGRESS.md`：记录本轮改动与测试结果。

---

## 三、验证与验收计划

1. **自动化单元测试**
   - 扩展 `watchmusic/tests/protocol.test.ts`：覆盖群晖 `Playlist` / `Album` / `Artist` 接口发现、虚拟目录编解码、响应映射与分页。
   - 新增 `FavoritesStore`（收藏增删、按音源/服务器隔离、不保存 URL）与 `SleepTimer`（倒计时、播完本曲拦截、到期回调）单元测试。
2. **本机编译与签名**
   - 使用 DevEco Studio 26.0.1 / HarmonyOS API 26.0.1 编译并生成签名调试 HAP。
3. **WATCH 6 真机安装与验收**
   - 通过 WLAN `hdc` 安装到 WATCH 6 并启动，真机验证：
     - Audio Station 首页能进入「歌单」「专辑」「歌手」并正常播放曲目；
     - 播放页点红心收藏后，首页「我的收藏」能看到并播放，取消后消失；
     - 「播放设置」与播放页顶部均可操作睡眠定时，验证「播完本曲」到期后自动停止并退出应用。

## 一次验收用例

1. **群晖**：普通账号分别打开歌单、专辑和歌手并起播；准备一个超过 100 首的歌单，确认第 100 首结束后从第 101 首顺序继续。至少检查一个含空格或中文的专辑名。可选接口缺失时，文件夹与全部歌曲仍可用。
2. **收藏**：在 Jellyfin 和群晖各收藏一首，从「我的收藏」点播，再取消。重启后重登同一账号检查保留；在同一服务器切换另一账号检查不会串收藏。收藏仅在这块表上，不上传服务器。
3. **定时**：测试「播完本曲」不会继续下一首；测试 15 分钟档在 WATCH 6 熄屏播放时仍能停播并退出。冷启动不主动播放，满足记住登录策略时手动点继续应接回所存位置。取消定时或退出登录后不应有残留定时。

- **重复曲目回归**：创建 A → B → A 的歌单，点第一条和第三条 A 分别选中对应行；若第 100、101 首同为 A，第 100 首结束后应再播一次 A。开启记住登录时，退出后重开应还原选中的那条 A；两条 A 的收藏状态相同。
