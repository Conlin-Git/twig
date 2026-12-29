# Fork 与 Twig 的本机对照

2026 年 12 月 29 日，在 macOS 26.6.2 上对照 Fork 2.66.7 与基于 Twig 1.0.22 修改的 Release 构建。**工作区、暂存区、提交历史与储藏有同场景的双端截图。** 其他项目按菜单核对、Twig 自动化测试、单端截图分开记录。仍有界面差异和未覆盖的工作流。

## 对照样本

两款应用分别打开 HarborLight 的独立副本。两边的 HEAD 均为 `a5c3db9`，本地 main 领先 origin/main 一次提交。样本包含 27 个分支可达提交、2 个合并、7 个本地分支、3 个标签和两份储藏。5 个未暂存路径与 3 个已暂存路径中，`README.md` 同时出现在两区，因此侧栏显示 7 个改动路径。

使用 1024 × 768 点深色窗口，Fork 在后台取图，Twig 用原生离屏模式渲染。窗口激活状态、系统滚动条和应用图标会影响观感。测试使用虚构身份与本机 Git 仓库，远端写入自检仅使用另一份临时 bare 仓库。

## 四个双端实测场景

| 场景 | Fork 中观察到的行为 | Twig 本轮实现与差异 |
| --- | --- | --- |
| 工作区 | `Sources/Forecast.swift` 的文件名和差异工具共用一行。左侧显示两组文件，右下显示 Commit 3 Files | 对齐路径工具栏、文件计数、滚动标记、近期消息和首选文件。保留逐行勾选与 Stage Hunk。语法着色只处理常见的关键字、数字、字符串和注释 |
| 暂存区 | 选中 `Tests/ForecastTests.swift` 后可以 Unstage，Stage 禁用 | 两区标题旁的按钮只处理选中项。双下箭头批量暂存，右键可批量撤回。筛选时仅处理匹配项，按文件夹操作也排除隐藏的未跟踪文件 |
| 提交历史 | 从 main 查看 `Docs/Departure.md`。两条储藏位于 HEAD 上方，分支、远端和标签分别标注 | 默认展示储藏，选择 HEAD，显示当前分支的同步计数。图和详情的初始高度按实测比例划分。平行分支顺序、颜色、头像、长标签省略和部分工具栏按钮仍有差异 |
| 储藏 | 单击侧栏第一条储藏，图中定位到 `1c2b028`，下方展示文件变更 | 图中折叠储藏专用的辅助节点，保留有真实引用的对象。树形列表优先保留上次查看的文件，找不到时选首个文件。右键 Inspect Changes 或双击图中储藏可按三组查看，隐藏图中储藏时侧栏仍可打开分组视图 |

## 菜单和快捷键

核对了 Fork 的 File、View、Repository 实际菜单和部分本地界面资源。下表是 Twig 的对应操作。快捷键出现在菜单中只说明有入口，外部应用调用、账号登录及远端副作用另行验证。

| 操作 | Twig 入口 |
| --- | --- |
| 打开仓库、克隆、Quick Launch | ⌘O、⇧⌘N、⌘P。保留 ⌥⌘P |
| 本地改动、所有提交、定位 HEAD | ⌘1、⌘2、⌘0 |
| 提交摘要、变更、文件树、收起或展开 | ⌥⌘1、⌥⌘2、⌥⌘3、⇧⌘D |
| 当前分支、Reflog 提交、刷新 | ⇧⌘A、⇧⌘.、⌘R。筛选或隐藏引用时停用 Reflog 提交开关 |
| 隐藏标签、隐藏储藏、第一父提交、清除筛选、比较修订 | View 菜单及历史选项。Reflog 窗口查看当前工作树的 HEAD 日志 |
| 定位提交标题、执行提交 | ⇧⌘C、⌘↩。Commit and Push 先本地提交，再确认推送 |
| 检出分支、新建分支、新建标签 | ⌘B、⇧⌘B、⇧⌘T |
| Fetch、Pull、Push、Save Stash | ⇧⌘F、⇧⌘L、⇧⌘P、⇧⌘H。按住 ⌥ 显示快速操作，Quick Stash 保留未跟踪文件 |
| 在 Finder 显示、打开终端 | ⌃⌘O、⌃⌘T |
| 目录面积图、统计、性能数据 | Repository 菜单及 View → Repository Insights |

## 其他 Twig 验证

| 范围 | 已验证内容 | 边界 |
| --- | --- | --- |
| 文件历史与逐行作者 | 从本地文件、提交变更和文件树打开独立窗口。可调整大小、查看旧版本和跳回来源提交。移动仓库标签后定位到新窗口，关闭仓库后关闭关联窗口 | 本轮通过 Twig 离屏窗口和 Git 追溯测试，未逐控件比对 Fork 的时间线 |
| 图片 | 分别读取 HEAD、暂存区、工作树和指定提交的内容。支持并排、滑动、叠加与预览差异。覆盖新增、无效内容、含空格的中文路径及符号链接 | 单个文件限制 32 MiB、6400 万像素。缩略图最长边 2048 像素，差异显示按预览尺寸计算。未验证所有格式和动态帧 |
| 忽略规则 | Repository → Add .gitignore… 支持输入多行，用 Git 预览未跟踪文件的匹配结果，确认后追加。覆盖否定规则、中文路径、重复追加与 CRLF | 预览在临时工作树中检查本次输入，未复现每一层子目录已有的规则 |
| 分支、提交和恢复 | 有提交图搜索和分页、固定或隐藏引用、合并与冲突解决、提交比较、拣选、还原、重置、交互变基、工作树和补丁入口 | 实测本地 Git 行为和部分面板。没有逐种核对 Fork 的 rebase 备份、依赖分支与所有错误恢复组合 |
| 仓库工具 | 验证了本地设置、Bisect、子模块、Git Flow 与 LFS。LFS 传输使用本地 bare 目标 | Flow 和 LFS 依赖本机扩展。仓库工具的控件分组与 Fork 仍有差异 |
| 多仓库和窗口 | 验证标签切换、拖拽、合并、窗口位置和单标签滚动条。改动后复查了浅色与深色外观 | 欢迎页、工作区管理、偏好设置与各窗口尺寸未做全量视觉比对 |

### 面板检查范围

本次离屏检查了 22 个 Twig 弹窗。截图覆盖了表单、按钮、输入状态和部分提示，不代表逐一在两端执行了所有动作。

- 远端和工作树共 6 个，涵盖 Fetch、Pull、Push、跟踪远程分支、编辑远端、创建工作树。
- 引用和历史操作共 9 个，涵盖新建分支、新建标签、删除分支、合并、变基、交互式变基、重置、拣选、还原。
- 储藏与仓库检查共 7 个，涵盖保存储藏、应用储藏、忽略规则、比较本地修改、比较两个修订、Reflog、仓库设置。

### 仍需单独验收

自定义命令、Issue Tracker、托管平台的 PR 和账号流程、AI 代码审查、批量推送、扩展工具的全部子操作、快捷键冲突和各类上下文菜单组合均未完成逐项对齐。对照测试阶段未使用真实托管账户，未安装、签名或发布新版本。

## 1.0.23 发布前复验

新增三项回归，覆盖文件与同名目录互换时的暂存和撤回，以及单条忽略规则覆盖早先例外的行为。Release 全部 181 项测试通过，零跳过。12,001 行列表的滚动帧间隔第 95 百分位为 20.09 毫秒，1,000 个冲突处理完成后核对了合并结果。

## 对照测试记录

- SwiftPM Release 共运行 178 项 Twig 测试，全部通过，零跳过。开启了大仓库压力测试和性能基准，Git Flow、Git LFS 使用本机命令行扩展。测试总数包含既有回归，不能换算成 Fork 的功能覆盖率。
- 12,001 行列表的滚动帧间隔第 95 百分位为 22.56 毫秒，最长 25.08 毫秒。逐个解决 1,000 个冲突后核对了合并父提交和最终文件树。数据仅反映这台机器上的一次测试。
- 本地流程自检依次暂存两个文件、撤回一个文件后重新暂存、提交并推送到独立 bare 仓库。复核两边 main 一致，随后检出并跟踪 origin/develop，切换分支后工作区干净。
- 最新一轮生成 33 张主窗口截图、22 张弹窗截图和 2 张独立文件窗口截图。主窗口截图包含弹窗背后的重复场景。选取的 32 张 Twig 截图和 4 张 Fork 截图仅存本机，不随代码提交。

- [工作区、菜单、文件窗口、储藏与忽略规则](../Tests/TwigCoreTests/ForkParityTests.swift)
- [图片版本读取与边界](../Tests/TwigCoreTests/ImageComparisonTests.swift)
- [差异显示与逐行操作](../Tests/TwigCoreTests/DiffTextTests.swift)
- [输入焦点、危险操作确认和取消](../Tests/TwigCoreTests/OperationSafetyTests.swift)
- [大仓库滚动和冲突处理](../Tests/TwigCoreTests/LargeRepositoryTests.swift)

有 Git Flow 与 Git LFS 的环境可在 Twig 源码目录运行以下命令。离屏示例中的仓库使用独立测试副本。

```sh
TWIG_STRESS=1 TWIG_BENCH=1 TWIG_TEST_OPTIONAL_GIT_TOOLS=1 swift test -c release
.build/release/Twig --snapshot "$OUT/local" -TwigAppearance dark --size 1024x768 --select Sources/Forecast.swift "$SAMPLE"
.build/release/Twig --snapshot "$OUT/history" -TwigAppearance dark --size 1024x768 --commits "$SAMPLE"
.build/release/Twig --snapshot "$OUT/stash" -TwigAppearance dark --size 1024x768 --stash "$SAMPLE"
.build/release/Twig --snapshot "$OUT/blame" --blame --select Sources/Forecast.swift "$SAMPLE"
.build/release/Twig --snapshot "$OUT/ignore" --sheet ignore "$SAMPLE"
```

`OUT` 指向已创建的输出目录，`SAMPLE` 指向具备相应文件和储藏的本地 Git 测试仓库。`--summary` 和 `--tree` 进入另外两种提交详情，`--file-history` 结合 `--select` 打开指定文件的历史。
