# 叙界移动端协作指南

本文件适用于 `scriverse-app` 整个仓库。子目录有更具体的 `AGENTS.md` 时，进入该目录前先阅读。默认用中文沟通、编写说明和代码注释，运行日志用英文。新增内容避免使用表情符号。

## 开始修改前

1. 执行 `git status --short --branch` 和 `git remote -v`，确认当前仓库、分支及已有改动。保留用户的未提交内容，只暂存本次修改涉及的文件或代码块。
2. 先确定复现步骤、受影响的平台和验收方式，再改代码。优先复用现有组件和原生桥接方法，避免无关重构、全文件格式化和改动历史缩进或注释。
3. 先检查问题出在共享页面、移动端补丁还是平台原生代码。涉及共享界面或桥接协议时，同时检查 Android 和 iOS 的调用方。

## 源码位置

| 任务 | 首先查看 |
| --- | --- |
| 工作区列表、连接地址、离线入口 | `www/index.html`、`www/launcher.js`、`www/launcher.css` |
| 工作台启动、请求转发、文件导出 | `src/native-bootstrap.js`、`src/native-fetch.js`、`src/native-web-apis.js`、`src/native-download.js` |
| 导航、系统栏、字号与行号 | `src/mobile-interface.js`、`src/app-appearance*.js`、`www/mobile-ui.css`、`www/app-appearance.css`、`runtime-overlay/public/mobile-chapter-layout.js` |
| 离线副本、同步队列、冲突合并 | `runtime-overlay/public/desktop-sync-store.js`、`desktop-sync-client.js`、`desktop-offline-api.js`、`three-way-merge.js`，均位于同一目录 |
| 本机 AI | `www/local-ai/`、`src/local-ai-store.js`、`src/local-ai/` |
| Android 原生能力 | `android/app/src/main/java/top/scriverse/app/` 下的 `MainActivity.java` 和 `NativeWorkspacePlugin.java` |
| iOS 原生能力 | `ios/App/App/` 下的 `WorkspaceViewController.swift`、`NativeWorkspacePlugin.swift`、`WorkspaceHTTP.swift`、`WorkspaceSession.swift` 和 `WorkspaceMedia.swift` |

## 构建与上游

- 从仓库根目录运行命令。使用项目本地 npm 依赖和 `android/gradlew`。首次检出或锁文件变化后执行 `npm ci`。
- `scripts/build-web.mjs` 从 `@musnows/scriverse` 复制工作台，用 `git apply` 应用 `runtime-overlay/web.patch`，再整合 `runtime-overlay/public/`、`www/` 和 `src/`。修改上游工作台的移动端行为时，优先在现有覆盖层实现，确需修改上游文件时再调整补丁。
- 直接修改源码。构建会覆盖 `dist/public/`、`www/app-version.json`、`android/app/src/main/assets/public/`、`ios/App/App/public/` 等生成内容。检查同步引起的工程文件变化，避免提交本机路径、签名信息或无关依赖更新。
- 变更静态资源后检查所有引用入口的缓存版本和测试断言。工作台入口由构建脚本生成，工作区首页和本机 AI 页分别位于 `www/index.html` 和 `www/local-ai/index.html`。
- 升级内置工作台时，核对 `package.json` 的 `scriverseServerVersion` 和 `@musnows/scriverse`、`package-lock.json`、`runtime-overlay/upstream.json`，重新验证补丁和离线同步。App 自身版本单独管理，发布时核对 npm 包版本、Android 版本来源和 Xcode 的 `MARKETING_VERSION`。

## 运行时约束

- 工作区由用户选择。保留 Server 地址校验、会话与工作区及来源的绑定、离线状态检查和媒体路径限制。核对 Android 与 iOS 的自定义 URL scheme、相对路径、请求取消、流式响应和错误返回。
- 离线数据按工作区和用户隔离。同步失败、权限变化或发生冲突时保留未上传的本机修改。设备上的字号和行号偏好只影响本机显示。
- 沿用原生凭据存储接口。日志、截图、测试夹具和提交中不得包含真实密钥、登录令牌、签名文件或用户作品。
- 沿用现有字体、主题和控件样式。背景延伸至屏幕边缘，按钮和正文避开系统栏、刘海、手势区及键盘。检查每一层是否已处理安全区，避免重复留白。正文行号对应逻辑行，自动折行后要验证下一行的起始位置。

## 测试与验收

先运行与改动直接相关的测试，再按顺序执行基础检查。如下命令共享 `dist/public/`，其中 `npm test` 会再次执行构建。等测试结束后再运行原生同步命令，避免把构建中的临时入口复制进安装包。

```sh
npm run build
npm run typecheck
npm test
```

### 隔离服务

启动前检查 `.ai-docs/mobile-e2e/` 和 `.ai-docs/mobile-e2e-auth/` 是否已被其他任务使用。两个服务分别在对应目录生成 `fixture.json` 和 `novel.db`。同一仓库副本内的服务共用固定目录，切换端口无法隔离数据。需要并发测试时使用独立的干净副本。

```sh
tmux new-session -d -s scriverse-app-dev 'NODE_ENV=development APP_DEV_SKIP_AUTH=true npm run dev'
tmux new-session -d -s scriverse-app-auth 'PORT=24500 node tests/fixtures/auth-server.mjs'
```

已有预览服务时复用它。开发端口使用 10000 以上的空闲端口，冲突时以各自 `fixture.json` 中的实际地址为准。先核对 `baseUrl`、`databasePath` 和 `/api/health`，再进行写入测试。只使用隔离服务和示例数据。

### 同步

启动开发服务后执行 `npm run test:e2e:sync`。该测试会写入示例作品、制造并解决冲突、切换离线权限。检查测试前后的作品、章节和版本数量，并在隔离库执行 `PRAGMA integrity_check` 和 `PRAGMA foreign_key_check`。

### Android

执行 `npm run cap:sync` 和 `./android/gradlew -p android :app:assembleDebug`。运行原生端到端测试时同时启动上面的两个服务，用 `adb devices` 确定模拟器编号，再执行 `ANDROID_SERIAL=emulator-5554 npm run test:e2e:android`，按实际编号替换。测试使用 `top.scriverse.app.e2e`，会自动构建和映射端口。交付前重新构建普通包并核对应用 ID 为 `top.scriverse.app`。

### iOS

执行 `npm run ios:sync`，使用 `ios/App/App.xcodeproj` 的 `App` scheme 和专用模拟器。将开发服务 `fixture.json` 的 `baseUrl` 和 `entities.chapter` 分别传给 `xcodebuild` 的 `SCRIVERSE_TEST_ORIGIN` 和 `SCRIVERSE_TEST_CHAPTER_ID`。缺少这些值时部分测试会跳过，核对实际执行项。

### 界面与收尾

用内置浏览器打开隔离工作区并检查截图。针对改动验证窄屏、横屏、明暗主题、不同字号、输入焦点和横向溢出。涉及键盘、系统栏、原生返回、文件或离线重启时，在对应平台的模拟器复测。检查实际可见结果和控制台错误。

结束后关闭本次打开的测试页面和测试 App。仅停止自己启动的服务，例如 `tmux send-keys -t scriverse-app-dev C-c` 和 `tmux send-keys -t scriverse-app-auth C-c`。用 `rmtrash` 清理本次创建的临时文件，保留既有数据、回归测试和用户要求的交付物。

## 提交

每个可独立验证的改动单独测试和提交。提交前运行 `git diff --check`、`git diff --cached --check` 和 `git status --short`，核对暂存范围。提交信息使用 Angular 格式、英文祈使句，例如 `fix(mobile): align line numbers after soft wraps`。提交后再次检查工作区，向用户说明验证结果和未验证项。推送、创建 PR 和发布按用户当次指示执行。
