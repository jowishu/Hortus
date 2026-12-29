# Hortus macOS

## 构建环境

运行目标为 Apple Silicon Mac，要求 macOS 26.0+；构建环境使用 Xcode 27.1（Swift 6.4）, rustup stable 和 Python 3.11+。在仓库根目录运行：

```sh
./tools/build-macos.sh
open build/Hortus.app
```

脚本依次编译 Rust 静态库、生成 UniFFI Swift 绑定、构建 SwiftPM 应用并做 ad-hoc 签名。绑定和 `.app` 均为可重建产物，不提交进仓库。

## 阅读与写作设置

按 `⌘,` 打开设置。修改时可查看排版预览，点击「保存」后才写入配置并更新已打开的窗口。

- **通用** 可以分别设置文件夹内笔记和单独打开文件的默认视图，以及关闭最后一个窗口后是否退出应用。文件夹内的笔记优先恢复历史视图，新建笔记直接进入编辑模式。更改默认视图不会切换已打开的文件。
- **外观** 可以选择跟随系统、浅色或深色，调整正文字体、字号、行高、段落间距和代码字体。正文宽度预设有自动、紧凑 640 pt、标准 720 pt、宽松 860 pt，也可以输入自定义点数。预览按可用空间缩放显示列宽。普通 Markdown 笔记的阅读和实时编辑共用正文排版，标题、列表和代码块保留各自的段间距。
- **编辑器** 可以设置文末留白、打字机模式和切换视图时的光标定位。打字机模式只在输入时尝试居中当前行，手动滚动和选中文字时不会强制回到光标。要让最后一行也能居中，请开启文末滚动并将留白设为至少 50%。

也可直接编辑 `~/.config/hortus/config.toml`。在所有表之前修改相应顶层键，已有的键不要重复添加。手动编辑后按 `⌘Q` 退出并重新启动应用。

```toml
font_size = 15.0
color_scheme = "system"              # system、light 或 dark
# reading_width = 720                # 不小于 120 pt，删除或注释即为自动
line_height = 1.6                    # 1.0 到 2.5
paragraph_spacing = 8                # 0 到 40 pt
scroll_past_end = true
scroll_past_end_ratio = 0.5          # 0.1 到 0.9，按可视区高度计算
typewriter_mode = false
preserve_cursor_position = true
quit_on_last_window_close = false
default_view = "reading"             # 文件夹内的笔记
standalone_default_view = "editing"  # 单独打开的文件
```

正文宽度是居中排版的最大宽度。窗口较窄时正文自动收缩，两侧各保留 30 pt。独立 Mermaid 图及嵌入视图保留原来的列宽。关闭光标定位后，使用 `⌘E` 或工具栏切换视图会回到文首，双击正文仍可直接编辑点击位置。

## 窗口交互

- Markdown 编辑模式的格式工具栏位于正文上方。分栏时仅在当前编辑栏显示。
- 顶部文件标签在各自栏内靠左排列，每个标签宽 160 pt。空间不足时保留当前标签，点击右侧下拉按钮可切换所有打开的文件。仅在单个标签也放不下时缩窄。
- 默认情况下，按 `⌘E` 或点击工具栏切换阅读和编辑视图时，自动定位到当前光标，尽量保持光标所在行的屏幕高度。光标已滚出可视区域时，切换后保留正在阅读的位置。
- 在编辑视图中，滚到文末后可以继续向下滚动，让最后一行停在窗口中间附近。下方留白随窗口高度调整，不会写入笔记。
- 界面采用贴边贯通半透明侧栏与单层液态玻璃顶栏，兼顾 macOS 26 与 macOS 27。
- 通过 **文件 → 打开文件夹…**（`⌘O`）进入文件夹模式，通过 **文件 → 打开文件…**（`⇧⌘O`）或访达双击、右键「打开方式」、拖入程序坞图标打开单个文件或文件夹。
- 从菜单、最近打开、访达或程序坞打开新文件或文件夹时，复用当前文档窗口。切换前保存修改，取消切换或目标打开失败时保留原内容。当前文件夹内的 Markdown 文件仍按标签打开。一次打开多个独立文件时依次替换，最后显示最后一个成功打开的文件。
- 文件夹模式下，左侧目录显示普通文件，仍跳过隐藏项、符号链接及 `node_modules`。仅 Markdown 文件（`.md`、`.markdown`、`.mkd`、`.mdown`、`.mkdn`，大小写不限）可打开、编辑、搜索或恢复为标签。其他文件以浅色显示，点击只选中，不会切换正文，也不能在目录中直接重命名或移到废纸篓。
- 文件夹模式默认进入阅读视图，双击任意位置或按 `⌘E` 在阅读和编辑视图间切换，`⌘/` 在实时预览与源码模式间切换，`⌃\`` 开关终端。
- 单文件模式覆盖 13 种格式（`.md`, `.markdown`, `.mkd`, `.mdown`, `.mkdn`, `.mmd`, `.txt`, `.yaml`, `.yml`, `.toml`, `.json`, `.csv`, `.tsv`，纯文本上限 4 MB），支持隐藏目录与符号链接：默认在当前窗口中进入无侧栏、无标签栏的编辑视图，保留可选单文大纲、Mermaid 专注模式与「打开所在文件夹」入口；若 Markdown 文件落在已打开文件夹窗口的可见文件树内，则自动激活该文件夹窗口并切到对应标签页；单文件的编辑状态不写入文件夹模式的 `session.toml` 与 `layout.toml`。
- `⌘W` 在有标签时关闭当前标签，在无标签、辅助窗口或单文件窗口中直接关闭窗口；`⇧⌘W` 关闭当前窗口；顶部标签右键菜单与「文件」菜单支持批量关闭其他或全部标签。
- 关闭最后一个窗口后，Hortus 默认仍会运行。点击程序坞里的 Hortus 图标可打开空窗口，按 `⌘Q` 退出应用。
- 在文件夹或单文件窗口中按 `⌃⌘F` 进入全屏，再按一次退出全屏。
- 面板切换快捷键为 `⌃⌘S`, `⌥⌘I`, `⌘J`。
- 停止输入 1 秒后自动保存，`⌘S` 立即保存；切换标签、切换文件夹、窗口失焦和退出时均会保存。
- 外部修改在无本地改动时自动载入，有本地改动时提示使用磁盘版本、保留本地内容或另存冲突副本；单文件监听仅监测当前文件，不递归扫描父目录。

## 编辑细节

- 编辑实时预览中，点击未标注语言的代码块左上角「＋ 添加语言」，输入语言名（如 `python`、`c++`），按回车写入开头的围栏。按 Esc 取消，按 `⌘Z` 撤销。
- 阅读和编辑实时预览都会高亮正文中的 `// TODO:` 和代码块注释开头的 `TODO:` 等标记。支持 `TODO`、`FIXME`、`BUG`、`XXX`、`HACK`、`NOTE`、`WARNING`，忽略大小写，兼容中英文冒号。源码模式保留原来的着色。
- 阅读视图和编辑模式的实时预览将普通 Markdown 段落内的单次换行合并，按正文宽度自动折行。段落之间留一个空行。需要强制换行时，在行尾保留两个空格。源码模式和保存的文件保留原始分行。为保持输入流畅，实时预览会对超过 128 行或 16,384 个 UTF-16 单元的单个段落分批排版，批次之间可能保留源码换行。
- 编辑视图采用按光标行展开的实时预览：代码块支持原位多语言词法高亮编辑，GFM 表格支持原位格内编辑，非源码模式下不退回原始围栏源码。
- 在 Markdown 实时编辑模式的空行连续输入三个反引号或三个波浪号，会自动补齐结束行。可在开头继续输入语言名，按回车进入代码正文。立即退格会同步缩短或移除自动补出的结束行。源码模式和粘贴保留原文。
- 支持打开并编辑文件夹中的伴随纯文本文件（`.txt`, `.yaml`, `.yml`, `.toml`, `.json`, `.csv`, `.tsv`），采用等宽双态排版并为 YAML, TOML 和 JSON 提供词法高亮。
- 列表末尾回车续写前缀，空列表项回车结束列表；`Tab` / `Shift-Tab` 调整缩进；点击任务方括号或按 `⌘⏎` 切换勾选，每次操作记为一步撤销。
- `⌘F` 打开查找栏，`⌘G` / `⇧⌘G` 跳到下一处或上一处，`⇧⌘H` 打开查找并替换；图块内匹配会先展开源码。
- 粘贴默认按纯文本处理；无障碍标题转子提供标题级别与源码字节范围。

## 渲染管线

- `SceneRenderer` 提供纯 Core Graphics / Core Text 绘制；`DiagramView` 负责命中测试、指针样式和逐节点无障碍。
- `DiagramService` 在后台持有 Rust 图引擎，缓存当前文档不可变 Core Text 行；字宽显式对齐 Rust `wght` / `opsz` 轴。
- 正文连接 `DiagramContentStorage → NSTextLayoutManager → NSTextContainer → DiagramTextView`，始终使用 TextKit 2；底层 `NSTextStorage` 保存完整源码，只排版可见视口区域。
- 输入法组合期间冻结图投影、语义样式和自动保存，组合结束后统一刷新。

## 原子保存

- 使用系统 `itemReplacementDirectory` 在同卷暂存写入，复制原文件创建时间、扩展属性、权限、所有者和 ACL，替换前再次核对内容基线。
- 已有文件走原子 rename，新文件走不覆盖同名文件的硬链接发布；整卷根目录作为文件夹打开时，仅允许短暂系统 `.TemporaryItems/…/NSIRD_*` 暂存并事后清理。
- 保留原始 LF / CRLF, UTF-8 BOM 和结尾换行；非 UTF-8 或只读文件以只读打开。
- 未保存草稿按文件夹路径和笔记路径的 FNV-1a 64 位哈希存入缓存 `recovery/`，重启后可选择恢复或丢弃。

## 目录隔离

- 配置默认存于 `~/.config/hortus/`，可重建缓存存于 `~/Library/Caches/Hortus/`，Agent 快照存于 `~/Library/Application Support/Hortus/agent-sessions/`。
- 自动化检查通过 `HORTUS_CONFIG_DIR` 和 `HORTUS_CACHE_DIR` 传入隔离目录，避免触碰个人状态。
- 应用不向用户文件夹写入任何配置、缓存或状态文件。

## 图片说明

在阅读和编辑视图中，`![湖边的日落](images/sunset.jpg)` 会在图片下方居中显示“湖边的日落”。长说明自动换行，`![](images/sunset.jpg)` 不显示说明。编辑时将光标移入图片语法即可修改方括号中的文字。

## 滚动稳定

阅读和编辑视图共用 `DiagramScrollView`：经典滚动条模式下固定预留系统滚动条宽度，覆盖模式下不预留，两者从同一稳定内容宽度计算正文、图表、表格、公式和图片；文档宽度通知忽略滚动条显隐引起的瞬时 frame 波动。

## 自动化检查

常用单元测试和专项检查脚本：

```sh
./tools/test-macos.sh
python3 -B tools/check-macos-workspace.py
python3 -B tools/check-idle-and-tabs.py --output target/reports/idle-and-tabs
python3 -B tools/check-diagram-view.py
python3 -B tools/check-edit-and-save.py
python3 -B tools/check-save-metadata.py
python3 -B tools/check-styled-source.py
```

滚动稳定性四组合检查：

```sh
python3 -B tools/check-diagram-scroll-stability.py --scrollbars=always --mode=reading --output target/reports/scroll-stability/always-reading
python3 -B tools/check-diagram-scroll-stability.py --scrollbars=always --mode=editing --output target/reports/scroll-stability/always-editing
python3 -B tools/check-diagram-scroll-stability.py --scrollbars=when-scrolling --mode=reading --output target/reports/scroll-stability/overlay-reading
python3 -B tools/check-diagram-scroll-stability.py --scrollbars=when-scrolling --mode=editing --output target/reports/scroll-stability/overlay-editing
```

真实 HID 输入回归（需简体拼音输入法 `com.apple.inputmethod.SCIM.ITABC` 与终端辅助功能授权）：

```sh
python3 -B tools/check-real-edit.py --output target/reports/real-edit
python3 -B tools/check-editor-commands.py --output target/reports/editor-commands
```

自检常用应用参数：`--empty`、`--vault=<绝对路径>`、`--note=<相对路径>`、`--light` / `--dark`、`--snapshot=<绝对路径>`、`--metrics=<绝对路径>`。截图基于本进程 ScreenCaptureKit 接口，无需系统录屏授权。
