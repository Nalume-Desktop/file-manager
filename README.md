# file-manager

Nalume 桌面环境的独立 Wayland 文件管理器，聚焦本地文件与回收站，并基于 `Location` + `Provider` 抽象保留云磁盘扩展能力。

## 目录结构

```text
src/
├── file_manager.zig             # 程序入口
├── file_manager_test.zig        # 单元测试与无头 DVUI UI 回归测试
└── file_manager/
    ├── app.zig                  # 窗口生命周期、主题/字体/appearance_bus、异步任务调度
    ├── model/
    │   ├── location.zig         # Location (scheme/authority/path) 与用户输入路径解析
    │   ├── entry.zig            # Arena 紧凑目录项与排序/筛选索引
    │   ├── selection.zig        # 多选模型 (单选/Ctrl切换/Shift范围/全选)
    │   ├── bookmarks.zig        # 收藏夹持久化 ($XDG_CONFIG_HOME/nalume/file-manager/bookmarks.json)
    │   ├── volumes.zig          # 磁盘卷模型与容量格式化
    │   ├── settings.zig         # 视图/排序/隐藏文件偏好持久化
    │   ├── tabs.zig             # 多标签页与每标签独立导航历史
    │   └── state.zig            # 纯状态机与剪贴板/拖拽/菜单/对话框/首字母定位状态
    ├── fs/
    │   ├── provider.zig         # 文件系统 Provider 与 Capabilities 抽象
    │   ├── mounts.zig           # /proc/self/mounts 解析与 statvfs 容量查询
    │   ├── volume_worker.zig    # 异步磁盘卷刷新线程
    │   ├── watcher.zig          # Linux inotify 实时目录变更监听
    │   └── worker.zig           # 双通道异步 Worker（浏览通道 + 支持进度与取消的批量操作通道）
    └── ui/
        ├── layout.zig           # 共享布局度量、Action 枚举、列宽对齐、时间/权限格式化
        ├── tabs.zig             # 水平多标签页栏（支持中键/按钮关闭与新建）
        ├── sidebar.zig          # 左侧栏（收藏夹 + 快捷收藏 + 固定回收站 + 磁盘容量条）
        ├── breadcrumb.zig       # 导航栏（默认可点击面包屑，右键切换为路径输入框）
        ├── toolbar.zig          # 统一 32px 导航工具栏、搜索框、视图与排序切换
        ├── listing.zig          # 网格视图与 4 列对齐可排序列表视图（含框选与中键新标签）
        ├── menus.zig            # 右键上下文菜单（含打开方式、新标签页打开、重命名收藏）
        ├── dialogs.zig          # 新建、重命名、打开方式、收藏重命名、确认删除/清空与属性对话框
        └── root.zig             # 顶层 UI 组合、操作进度条、状态栏、拖拽浮标与快捷键
```

## 构建与测试

```sh
zig build
zig build test
```
