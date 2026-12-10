# bell-ui-kit

AgentBell 的公共界面组件：颜色、字号、布局常量，以及各个页面共用的小控件（卡片、分隔线、搜索框、筛选按钮、复制按钮、行内报错等）。只依赖 SwiftUI 和 AppKit，不认识任何具体功能。

- `BellUI`：`Palette`、`BellLayout`、`Font`／`Color` 的扩展、`WorkspacePage`、`toolCard()`、`ToolValueRow`、`FilterPill`、`InlineError`、`FoldRow`、Liquid Glass 的几个修饰符等。

放在 AgentBell 仓库的 `Packages/bell-ui-kit`，不单独发布。AgentBell 用 `.package(path: "Packages/bell-ui-kit")` 引用；本机的其他 App 和扩展包用指向这个目录的路径引用，这样它们的页面和麦麦长得一样。

要求 macOS 14、Swift 6。包里没有资源文件。
