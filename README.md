# 叙界移动端 · Scriverse App

叙界移动端是 [Scriverse](https://github.com/musnows/scriverse) 的 Android 和 iOS 客户端。你可以在手机上管理多个工作区，阅读和编辑正文，查阅设定库，也可以把作品下载到本机，离线写作后再同步。

## 第一次连接

准备一个手机能够访问的 Scriverse Server 地址和对应的账号。想先体验界面，可以直接使用下方的[本地示例工作区](#本地示例工作区)。

1. 在「工作区」点「添加工作区」，填写显示名称和 Server 地址。
2. 地址只填协议、主机和可选端口，例如 `https://example.com`。如果浏览器中打开的是 `https://example.com/#view=shelf`，请去掉 `/#view=shelf`。地址中也不能包含账号、密码、`/api` 路径或查询参数。
3. 点「保存并连接」，按提示登录，然后从书架打开作品。底部「正文」可以打开目录，「设定库」可以查找角色、时间线和大纲等资料。

### 离线写作与同步

首次连接时可选「立即离线全部」，也可以稍后在「更多 → 离线与同步」逐部下载。只有 Server 允许离线访问的作品才能下载。

离线前，回到工作区列表确认卡片上显示可离线使用的作品数量。点「离线进入」即可编辑已下载的正文和设定库。新建、删除和云端管理操作需要联网。恢复网络后，从同一工作区在线进入，在「离线与同步」查看待上传的修改，遇到版本冲突时核对本机和远端内容后再合并。

### 本机设置

- **显示与字号**　在工作区首页点右上角「更多」，可以调整全局字号和「显示行号」。这些偏好只在当前设备生效。
- **本机 AI**　在首页「更多 → 本机 AI 设置」中添加供应商和模型，测试连接后即可使用。离线副本不包含 Server 的 AI 配置。离线工作区可以使用本机 AI，手机仍需能访问所选模型服务。

## 从源码运行

Android 和 iOS 共用一套 Web 界面，通过 Capacitor 接入原生能力。以下命令在仓库根目录执行，示例使用 macOS 或 Linux 的 shell。

| 环境 | 要求 |
| --- | --- |
| 通用 | Git、Node.js 22.5 及以上、npm。仓库的 Android 发布流程使用 Node.js 24 |
| Android | JDK 21、Android SDK Platform 36、Build Tools 36.0.0、Platform Tools。最低支持 Android API 24 |
| iOS | macOS、完整的 Xcode 和所需的模拟器运行时。最低支持 iOS 17，依赖由 Swift Package Manager 管理 |

```sh
npm ci
npm run build
```

构建脚本从锁定版本的 Server 包提取工作台，应用移动端补丁和本地资源，生成 `dist/public/`。修改页面或脚本后需要重新构建。真机和模拟器还需同步资源并重新运行原生应用。

### 本地示例工作区

安装 `tmux` 后，启动带示例作品《星海纪事》的隔离服务。该服务只监听本机回环地址，并跳过登录，仅用于开发测试。

```sh
tmux new-session -d -s scriverse-app-dev 'NODE_ENV=development APP_DEV_SKIP_AUTH=true npm run dev'
tmux capture-pane -pt scriverse-app-dev
```

服务启动后，在浏览器打开日志中的地址，默认是 `http://127.0.0.1:24400`。点「添加工作区」，将同一地址填入 Server 地址栏。端口被占用时服务会自动换端口，可以从以下文件读取实际地址。

```sh
node -p "require('./.ai-docs/mobile-e2e/fixture.json').baseUrl"
```

示例数据库位于 `.ai-docs/mobile-e2e/novel.db`。预览服务直接读取构建产物，修改后运行 `npm run build` 并刷新页面。测试完成后执行 `tmux send-keys -t scriverse-app-dev C-c`。

### Android

配置好 Android SDK 后，使用仓库内的 Gradle Wrapper 构建调试包。

```sh
npm run cap:sync
./android/gradlew -p android :app:assembleDebug
```

APK 位于 `android/app/build/outputs/apk/debug/app-debug.apk`。也可以在同步后用 `npm run android:open` 打开 Android Studio，或用 `npm run android:run` 选择运行设备。

Android 设备上的 `127.0.0.1` 指向设备自身。连接上面的本地示例服务时，先用 `adb devices` 找到目标设备，再映射实际端口。例如模拟器编号为 `emulator-5554`，服务端口为 `24400` 时，执行以下命令后，App 中就能填写 `http://127.0.0.1:24400`。

```sh
adb -s emulator-5554 reverse tcp:24400 tcp:24400
```

使用后通过 `adb -s emulator-5554 reverse --remove tcp:24400` 撤销本次映射。

### iOS

```sh
npm run ios:open
```

该命令会构建、同步并打开 `ios/App/App.xcodeproj`。在 Xcode 选择 `App` scheme 和 iPhone 模拟器，点击运行。也可以执行 `npm run ios:run` 从命令行选择设备。使用真机时，在 Xcode 的「Signing & Capabilities」选择开发团队，安装后在 App 内填写手机能访问的 Server 地址。

如需在命令行构建模拟器版本，执行以下命令。产物为 `.ai-docs/ios-build/Build/Products/Debug-iphonesimulator/App.app`。

```sh
npm run ios:sync
xcodebuild -project ios/App/App.xcodeproj -scheme App -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .ai-docs/ios-build \
  -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile build
```

## 验证

首次安装依赖后，按顺序运行以下命令。部分测试会读取构建产物。

```sh
npm run build
npm run typecheck
npm test
```

隔离同步测试、原生端验收步骤与代码修改约定见 [AGENTS.md](AGENTS.md)。

## 许可证

本项目采用 [GNU Affero General Public License v3.0](https://www.gnu.org/licenses/agpl-3.0.html)（`AGPL-3.0-only`）。工作台和离线模块的上游来源记录在 [runtime-overlay/upstream.json](runtime-overlay/upstream.json)。
