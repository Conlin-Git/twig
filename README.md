# Twig

Twig 是一个 Fork 风格的 macOS Git 客户端。它解决的问题是：外部应用（如 Jiraboard）可以一次调用，就在**一个新窗口**里把多个仓库全部以标签页打开。

## 界面（对照 Fork）

| 区域 | 内容 |
| --- | --- |
| 左侧整高侧边栏 | 仓库名与 ⋯ 菜单、Local Changes (N)、All Commits、Filter、Branches（按 `/` 分目录、ahead/behind）、Remotes |
| 工具栏 | Fetch / Pull / Push，中间活动框显示仓库名和当前分支（下拉可切换分支），执行中显示进度 |
| 标签栏 | 一个仓库一个标签，worktree 显示为 `主仓库: 工作树`；悬停出现关闭按钮，`+` 打开新仓库；标签（单仓库窗口拖活动框）拖到另一个窗口的标签栏或活动框即并入该窗口，拖到窗口外松开则拆出为独立窗口 |
| Local Changes | Unstaged / Staged 文件树（Stage / Unstage、双击切换、右键菜单），右侧 diff（双行号、单词级高亮），底部提交区（Commit subject、Description、Amend、⌘↩ 提交） |
| All Commits | 提交图（泳道、合并节点）、ref 标签、作者、SHA、日期；下方 Commit / Changes 详情与文件 diff |

本期支持的操作：查看改动、暂存/取消暂存、提交（含 Amend）、Fetch、Pull、Push、切换分支（双击本地分支、活动框下拉；双击远程分支会建立跟踪分支后检出）、合并（右键分支 › Merge into '当前分支'…，冲突时可选用一侧、在 Twig 内逐块合并或用外部工具，提示条可 Abort）。

与 Fork 对齐的 git 操作（只做 Fork 有的，选项与 Fork 弹窗一致）：

| 位置 | 操作 |
| --- | --- |
| 提交右键 | New Branch / New Tag、Rebase 到此处、交互式 Rebase（Pick/Edit/Reword/Squash/Fixup/Drop、上下移动）、Reset（Soft/Mixed/Hard）、Checkout Commit、Cherry-pick / Revert（合并提交选父提交、可不提交、-x、冲突预判）、Save as Patch、Compare to Local Changes、Copy Commit SHA（⌘C） |
| 分支右键 | Checkout、Fast-Forward 到上游、Pull / Push、Merge / Rebase / 交互式 Rebase、New Branch / Tag、Tracking（设置/移除上游）、Rename、Delete（可同时删远程分支）、Copy Branch Name；远程分支另有 Pull into、Delete 远程分支 |
| 远程 / 标签 / 储藏 | 远程：Fetch、Edit、Delete、Add New Remote；标签：Checkout、Push、Merge / Rebase、Delete（可同时删远程）；储藏：Save（Stage new files）、Apply（可应用后删除）、Rename、Delete |
| 工作树 | 侧边栏 Worktrees（其他工作树）：Open（在当前窗口新开标签）、Show in Finder、Delete（有改动时再确认强制删除）、Copy Path；本地分支 › Checkout as Worktree…；Repository › New Worktree…（Start at + 新分支名，默认位置 `仓库名-worktrees/分支名`） |
| 本地改动右键 | Open、Show in Finder、Stage / Unstage（All）、Discard Changes、Ignore（文件 / 同扩展名 / 自定义规则）、Stash 选中文件、Save as Patch、Copy Path |
| Repository 菜单 | Fetch…（可 Fetch all remotes）、Quick Fetch / Pull / Push（按住 ⌥）、Pull（Stash and reapply）、Push（Push all tags、Force push）、Save Stash、New Branch、New Tag、New Worktree、Apply Patch |
| 进行中的操作 | Rebase / Cherry-pick / Revert 冲突或 edit 停下时，提示条提供 Abort / Skip / Continue，冲突解决与合并共用 |

所有 git 命令参数集中在 `TwigCore/Operations.swift`，`swift test` 会在临时仓库中逐条真实执行并核对结果。

## 开放接口

### URL Scheme（推荐）

```
twig://open?path=<仓库1>&path=<仓库2>&...            # 新开一个窗口，全部仓库作为标签，选中第一个
twig://open?window=current&path=<仓库>              # 加入最前面的 Twig 窗口
```

- `path` 可重复，需 URL 编码；也接受 `repo` 作为别名，支持 `~`。
- 仓库子目录会解析到仓库根目录；同一仓库重复传入只开一个标签。
- 新窗口方式打开时，如果已有窗口包含全部要打开的仓库（例如重复点击），不再新开窗口，而是切到该窗口并选中第一个仓库的标签；优先选仓库恰好一致的窗口。
- 不存在或不是 git 仓库的路径会弹出提示，不影响其余仓库。

Swift 调用示例（Jiraboard 中替换 `ForkWindowOpener`）：

```swift
var components = URLComponents()
components.scheme = "twig"
components.host = "open"
components.queryItems = [URLQueryItem(name: "window", value: "new")]
    + urls.map { URLQueryItem(name: "path", value: $0.path) }
NSWorkspace.shared.open(components.url!)
```

检测是否安装：`NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.conlin.Twig")`。

### 命令行

```
Twig.app/Contents/Resources/twig [-c|--current-window] [仓库路径...]
```

### Finder / open 命令

`open -a Twig 目录1 目录2`：一次多个目录会在新窗口打开，单个目录加入当前窗口（与 Fork 一致）。

## 构建

```bash
./scripts/build.sh            # 生成 .build/app.noindex/Twig.app（不进 Spotlight）
./scripts/build.sh --install  # 安装到 ~/Applications、注册 twig://，并删除构建副本（本机只保留一份）
swift test                    # 解析、提交图、打开请求与 git 往返测试
```

图标由 `scripts/make-icon.swift` 生成。

## 检查更新与发版

- 更新源是 GitHub Releases（`Info.plist` 的 `TwigUpdateRepository`，默认 `Conlin-Git/twig`）。
- 启动时每 24 小时自动检查一次，有新版才提示；菜单 **Twig › Check for Updates…** 可手动检查。
- 选择 **Install and Relaunch** 会下载 `Twig-<版本>.zip`，校验包标识、版本号与签名完整性，退出后原位替换并重新打开（失败时恢复旧版），本机始终只有一份。
- 发版：修改 `Resources/Info.plist` 的 `CFBundleShortVersionString` 并提交推送，然后执行：

```bash
./scripts/release.sh [说明文件]   # 不传说明文件时由 GitHub 自动生成
```

每个 Release 附带两个文件：`Twig-<版本>.zip` 供应用内更新，`Twig.dmg` 供手动安装。DMG 文件名固定，最新版下载链接始终是：

https://github.com/Conlin-Git/twig/releases/latest/download/Twig.dmg



### 自检模式

不需要屏幕录制权限，不激活应用，窗口放在屏幕外：

```bash
Twig --snapshot /tmp/shot [--commits] [--select 路径前缀] [--sheet pull|push|track|merge:分支|mergetool] [--merge 分支] [--about] ("twig://open?..." | 仓库路径...)   # 不给仓库时截空状态窗口
Twig --snapshot /tmp/shot --exercise <仓库>   # 依次执行暂存、提交、推送、检出、切换分支（会真实修改该仓库）
```
