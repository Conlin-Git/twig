# Twig

Twig 是一款原生 macOS Git 客户端。你可以把同一项目的多个仓库放进一个窗口，在各自的标签页里检查改动、整理提交和同步分支。遇到合并冲突时，可以逐块选择要保留的代码，并在写回文件前预览结果。

**[下载 Twig for macOS（DMG）](https://github.com/Conlin-Git/twig/releases/latest/download/Twig.dmg)** · [查看版本记录](https://github.com/Conlin-Git/twig/releases)

![Twig 工作区。顶部打开了 Tidebook 和 HarborKit 两个仓库，中间是未暂存与已暂存的文件，右侧显示预报时长的代码改动。](docs/images/workspace.png)

*三张图均截自 Twig。潮汐预报应用 Tidebook、配套仓库 HarborKit，以及图中的作者、分支、提交和代码均为虚构的演示数据。*

## 安装与第一次提交

1. 当前发布的安装包适用于搭载 Apple 芯片的 Mac，系统要求为 macOS 14 或更高版本。打开下载的 `Twig.dmg`，将 **Twig.app** 拖入「应用程序」，然后启动 Twig。
2. 按 **⌘O** 选择本地 Git 仓库。打开 **Local Changes**（**⌘1**），从 **Unstaged** 选一个文件。右侧会显示新旧行号，并突出显示一行中发生变化的词。
3. 双击文件，或选中文件后点 **Stage**，将改动加入暂存区。在 **Staged** 里点选文件，可以复核这次将要提交的内容。代码可以跨行选取，按 **⌘C** 复制的是不带行号的源码，按 **⌘F** 在当前文件里查找。只想暂存几行时，点行号左侧的圆圈，按住拖动或 **⇧**-单击可连续选择。上图中，文档和测试已暂存，正在查看的 `TideWindow.swift` 仍在工作区。
4. 填写 **Commit subject**，需要时在 **Description** 补充说明，然后按 **⌘↩** 提交。要修订最近一次提交，可勾选 **Amend**。

安装后，Twig 会定期从 GitHub Releases 检查更新。也可以打开 **Twig → Check for Updates…**，发现新版本后选择 **Install and Relaunch**。

### 工作区快捷操作

- **⌘P** 打开 Quick Launch，**⌘B** 查找要切换的分支，**⇧⌘C** 把光标移到提交标题。标题右侧的菜单能回填近期提交消息。
- 文件列表顶部的放大镜按路径筛选，两区的 **Stage** 和 **Unstage** 只处理所选项。双下箭头批量暂存，右键菜单可批量撤回。设置路径筛选或隐藏未跟踪文件后，批量操作只处理符合条件的路径。
- 在 **Repository → Add .gitignore…** 中每行输入一条规则，核对匹配的未跟踪文件后按 **Add** 写入。预览只检查本次输入，子目录中的已有规则可能影响最终结果。
- 在工作区、提交历史和文件树中选中 SVG、PNG、JPEG、WebP、GIF、ICO 或 ICNS 等图片即可预览。查看 SVG 时，点 **Source** 查看源码，点 **Preview** 切回图片。
- 图片有两个版本时可以并排看、拖动分隔线或叠加查看。差异高亮基于预览尺寸。动图只显示首帧，Git LFS 图片需要本机已有对应对象。单张预览上限为 32 MiB、6400 万像素。
- 右键已跟踪的文件，选择 **File History…** 或 **Blame / Timeline…**，可以在独立窗口追溯修改。

## 在一个窗口管理多个仓库

按 **⌘T** 或点击标签栏的 **+** 添加仓库，按 **⇧⌘O** 在独立窗口打开。在标签栏里左右拖动标签可以调整顺序。把标签拖到另一个 Twig 窗口的两个标签之间可以把相关仓库放在一起，拖出窗口则将它拆开。用 **⌃Tab** 和 **⌃⇧Tab** 切换标签，鼠标中键关闭标签。再次启动 Twig 时会恢复默认工作区上次打开的标签。切换标签后，侧边栏里的分支、远程和暂存区都随当前仓库切换。

需要同时维护同一仓库的两个分支时，可以右键本地分支，选择 **Checkout as Worktree…**，或通过 **Repository → New Worktree…** 创建工作树和新分支。之后从侧边栏的 **Worktrees** 打开对应目录，就能在单独的标签页处理该分支的改动。

## 查看提交历史

打开 **All Commits**（**⌘2**）可以沿提交图追踪分支从哪里分出、又在哪里合并。每行显示提交说明、作者、短 SHA 和日期，分支与标签直接标在对应提交旁。选中提交，下方的 **Commit** 显示提交信息，**Changes** 列出这次提交涉及的文件和差异。

![Twig 提交历史。图中能看到站点搜索和潮汐图表两条分支合入主线，下方展开了所选提交对 Forecast.md 的修改。](docs/images/history.png)

图中选中了 `feature/forecast` 的最新提交。要确认这次改动写了什么，可以在下方点开 `Forecast.md`。要核对从这次提交到当前工作区又改了什么，可以右键提交，选择 **Compare to Local Changes**。

**⌘0** 回到 HEAD，**⇧⌘A** 切换当前分支筛选。用 **⌥⌘1**、**⌥⌘2**、**⌥⌘3** 分别查看摘要、文件改动和完整文件树，**⇧⌘D** 收起或展开详情。提交图默认列出储藏。单击侧栏中的储藏可定位到对应记录，右键选择 **Inspect Changes** 可按暂存区、工作区和未跟踪文件分组查看。

## 合并分支与解决冲突

先切到接收改动的目标分支，再右键要合入的来源分支，选择 **Merge into '目标分支'…**。例如，将夜间图表功能合入主线时，当前分支应是 `main`，右键的是 `feature/night-chart`。

![Twig 内置合并工具。左侧是功能分支的夜间配色，右侧是主线的日间配色，下方预览中有两处待解决的冲突。](docs/images/merge-conflicts.png)

1. 合并遇到冲突时，窗口顶部会显示剩余的冲突文件数。点 **Resolve** 定位文件，可以直接采用某一侧的完整版本。对于双方都修改过的文本文件，还可以选择 **Merge in Twig**。
2. 在内置工具中，先看两个面板上方的分支名，再点击每个冲突块中要保留的一侧。两侧都需要时，按希望它们出现在结果中的顺序依次点选。下方同步预览合并后的文件。
3. 上图的配色和时间刻度是两个独立的冲突块，可以分别取自不同分支。所有块都选好后，点 **Resolve** 写回并暂存该文件。解决完普通合并的全部冲突后，检查暂存区并提交，即可完成合并。

**Revert** 和 **Cherry-pick** 也可能遇到冲突。前者用一次反向修改撤销所选提交，后者把所选提交的改动应用到当前分支。对合并提交执行这两种操作时，需在 **Mainline parent** 选择作为比较基准的父提交。操作暂停后，顶部会按当前状态提供 **Continue**、**Skip** 或 **Abort**。

## 其他常用操作

| 任务 | 在 Twig 中的入口 |
| --- | --- |
| 同步远程 | 工具栏提供 **Fetch**、**Pull**、**Push**。在 **Repository** 菜单中按住 **⌥** 可使用对应的快捷操作。网络卡住时按 **⌘.** 取消。 |
| 管理分支和标签 | 在侧边栏双击本地分支切换，双击远程分支建立本地跟踪分支。右键分支可设置上游、重命名或合并，右键提交可从该位置创建分支或标签。 |
| 整理提交 | 右键提交可发起交互式 Rebase，调整提交顺序、修改说明或合并提交。**Reset** 提供 Soft、Mixed、Hard 三种模式，其中 Hard 会同时重置暂存区和已跟踪文件的工作区改动。 |
| 暂时收起改动 | 通过 **Repository → Save Stash…** 保存当前改动，也可以在文件列表中只储藏选中的文件。之后从侧边栏 **Stashes** 恢复。 |
| 交换补丁 | 从文件或提交的右键菜单保存补丁，用 **Repository → Apply Patch…** 将补丁应用到当前仓库。 |

## 从终端或其他应用打开仓库

以下示例假设两个仓库都位于 `~/Projects`，使用时换成自己的路径。

```bash
# 从终端一次打开两个仓库，各占一个标签页
open -a Twig "$HOME/Projects/Tidebook" "$HOME/Projects/HarborKit"

# 使用随应用提供的命令，将仓库加入当前窗口
"/Applications/Twig.app/Contents/Resources/twig" -c "$HOME/Projects/HarborKit"
```

要从脚本、启动器或其他 macOS 应用打开一组仓库，可以使用 `twig://open`。每个仓库传一个 `path` 参数，默认作为一组打开。若已有窗口包含全部指定仓库，Twig 会复用该窗口并选中第一个仓库。传入 `window=current` 则将仓库加入当前窗口。路径可以指向仓库子目录，同一仓库传入多次只会打开一个标签页。

```bash
open 'twig://open?window=new&path=~/Projects/Tidebook&path=~/Projects/HarborKit'
```

<details>
<summary>在 Swift 中生成打开链接</summary>

用 `URLQueryItem` 传递本地路径，可以正确处理空格和中文目录名。通过包标识 `com.conlin.Twig` 可以查询是否已安装 Twig。

```swift
import AppKit

func openInTwig(_ repositories: [URL]) {
    var link = URLComponents()
    link.scheme = "twig"
    link.host = "open"
    link.queryItems = repositories.map { URLQueryItem(name: "path", value: $0.path) }
    if let url = link.url {
        NSWorkspace.shared.open(url)
    }
}
```

</details>

[查看本机 Fork 与 Twig 的功能对照和操作入口](docs/fork-comparison.md)

## 从源码构建与验证

在仓库根目录使用 Swift 5.10 或更高版本构建和测试。

```bash
./scripts/build.sh            # 生成 .build/app.noindex/Twig.app
./scripts/build.sh --install  # 构建并安装到 ~/Applications
swift test                    # 运行常规测试
```

大仓库压力测试会在临时 Git 仓库中滚动包含 12,000 个文件的列表，逐个解决 1,000 个冲突文件，采样内存，并核对最终合并提交的两个父提交和文件树。[查看压力测试源码](Tests/TwigCoreTests/LargeRepositoryTests.swift)

```bash
TWIG_STRESS=1 swift test -c release --filter LargeRepositoryTests
```

性能基准在临时仓库中创建 1,001 个本地分支和 800 个未跟踪文件，测量打开仓库、刷新、读取侧栏、解析多个路径、折叠合并历史以及解析日志和 diff 的耗时。每项运行五次，输出中位数（毫秒）。本轮测量数据、环境和范围见[性能对照报告](docs/performance.md)。

```sh
TWIG_BENCH=1 swift test -c release --filter PerformanceScenarios
```

维护者发布新版时，先更新 `Resources/Info.plist` 中的 `CFBundleShortVersionString`，提交并推送，再执行 `./scripts/release.sh publish`。脚本会为该版本创建 GitHub Release，附上供手动安装的 DMG 和供应用内更新的 ZIP。

## 签名与发版

构建正式应用需要本项目的品牌证书和私钥。签名指纹、仓库与产物路径见 [release.conf](scripts/release.conf)。证书缺失时构建停止。请保留 Bundle ID 和签名身份，避免影响已有系统授权。自签名无法替代 Apple 公证。

请把 Sparkle 的 `generate_keys` 和 `sign_update` 放在 `~/Library/Developer/Sparkle/bin`，或设置 `SPARKLE_BIN`。脚本使用钥匙串中的更新密钥，为每个安装包生成同名 `.sig`。应用内下载会在使用安装包前验证 Ed25519 签名。发布前递增版本号和构建号。

```bash
./scripts/release.sh package   # 只在本地构建、打包并验签
./scripts/release.sh verify    # 复验本地产物
./scripts/release.sh publish   # 提交并推送后，重新打包并创建 GitHub Release
```
