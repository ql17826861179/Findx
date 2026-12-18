import AppKit
import SwiftUI
import ServiceManagement

struct SettingsTool: View {
    @EnvironmentObject var app: AppModel
    @State var page = "顶部栏"
    @State private var configurationBusy = false
    @State private var finderDesktopHidden = FinderDesktopControl.isHidden()
    let pages = ["顶部栏", "侧边栏", "底部栏", "路径", "外观", "右键菜单", "新建模板", "配置与日志", "关于"]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @FocusState private var searching: Bool

    private let descriptions = [
        "顶部栏": "选择顶部显示的按钮，拖动工具调整顺序。",
        "侧边栏": "选择侧边栏显示的分区和常用位置。",
        "底部栏": "设置路径面包屑、状态栏和暂存架的显示方式。",
        "路径": "设置新标签页路径、排序方式和导航按键。",
        "外观": "调整界面配色和显示效果。",
        "右键菜单": "选择右键菜单中的操作，调整分组和顺序。",
        "新建模板": "管理新建文件时可用的模板。",
        "配置与日志": "导入或导出工作区与设置，查看运行日志。",
        "关于": "查看 Findx 的版本、作者和支持方式。"
    ]

    private var results: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return pages }
        let keywords = [
            "顶部栏": "工具栏 新建窗格 重置桌面 视图 暂存架 预览 " + CommandLayout.toolbar.map(\.title).joined(separator: " "),
            "底部栏": "暂存栏 文件数量 体积 大小 浮动 拖动 路径栏",
            "路径": "默认目录 分组 列表 文件夹 导航 按键",
            "侧边栏": "下载 文稿 桌面 应用程序 iCloud",
            "外观": "主题 颜色 强调色 深色 浅色",
            "配置与日志": "备份 恢复",
            "关于": "GitHub 捐赠 Levy Qian"
        ]
        return pages.filter { title in
            [title, descriptions[title] ?? "", keywords[title] ?? ""]
                .contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                    TextField("搜索设置", text: $query)
                        .textFieldStyle(.plain).focused($searching)
                        .onSubmit { if let first = results.first { page = first; searching = false } }
                    if !query.isEmpty {
                        Button { query = ""; searching = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 11).frame(height: 32)
                .background(Color.primary.opacity(0.045), in: Capsule())
                .overlay(Capsule().stroke(searching ? app.accent : Color.primary.opacity(0.08)))
                .padding(.horizontal, 1)
                Text("设置").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary).padding(.leading, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if results.isEmpty {
                            Text("未找到相关设置").foregroundStyle(.secondary).padding(8)
                        }
                        ForEach(results, id: \.self) { title in
                            Button { page = title; searching = false } label: {
                                Text(title).font(.system(size: 14))
                                    .foregroundStyle(Color.primary.opacity(page == title ? 1 : 0.8))
                                    .padding(.horizontal, 8)
                                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                                    .background(Color.primary.opacity(page == title ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(page == title ? .isSelected : [])
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.top, 14).frame(width: 200)
            .background(Color(white: scheme == .dark ? 0.12 : 0.978))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(page).font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                        Text(descriptions[page] ?? "").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary).frame(width: 28, height: 28).contentShape(Rectangle())
                    }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭设置")
                }
                .padding(.leading, 24).padding(.trailing, 16).padding(.top, 22).padding(.bottom, 6)
                settingsContent
                    .headerProminence(.increased)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 4)
            }
            .background(Color(white: scheme == .dark ? 0.15 : 1))
        }
        .frame(width: 880, height: 650)
        .onChange(of: query) { _, _ in
            if let first = results.first, !results.contains(page) { page = first }
        }
    }
    @ViewBuilder var settingsContent: some View {
        switch page {
        case "顶部栏": toolbarSettings
        case "侧边栏": sidebarSettings
        case "底部栏": bottomBarSettings
        case "路径": pathSettings
        case "外观": appearance
        case "浏览": browsing
        case "桌面管理": desktopManagement
        case "视图样式": ViewProfilesEditor()
        case "文件种类": FileKindsEditor()
        case "右键菜单": CommandLayoutEditor(toolbar: false)
        case "新建模板": templates
        case "文件着色": colors
        case "快捷启动": quickActions
        case "快捷键": hotkeys
        case "关于": aboutSettings
        default: configuration
        }
    }
    var toolbarSettings: some View {
        VStack(spacing: 0) {
            Form {
                Section("固定工具按钮") {
                    Toggle("显示边栏切换按钮", isOn: Binding(get: { app.preferences.toolbarShowSidebarToggle != false }, set: { app.preferences.toolbarShowSidebarToggle = $0 }))
                    Toggle("显示新建窗格按钮", isOn: Binding(get: { app.preferences.toolbarShowAddPane != false }, set: { app.preferences.toolbarShowAddPane = $0 }))
                    Toggle("显示重置桌面窗格按钮", isOn: Binding(get: { app.preferences.toolbarShowResetDesktop != false }, set: { app.preferences.toolbarShowResetDesktop = $0 }))
                    Toggle("显示窗格操作菜单", isOn: Binding(get: { app.preferences.toolbarShowPaneActions != false }, set: { app.preferences.toolbarShowPaneActions = $0 }))
                    Toggle("显示视图与排序菜单", isOn: Binding(get: { app.preferences.toolbarShowDisplayMenu != false }, set: { app.preferences.toolbarShowDisplayMenu = $0 }))
                }
                Section {
                    Button("恢复默认顶部栏") {
                        app.preferences.toolbarShowSidebarToggle = nil
                        app.preferences.toolbarShowAddPane = nil
                        app.preferences.toolbarShowResetDesktop = nil
                        app.preferences.toolbarShowPaneActions = nil
                        app.preferences.toolbarShowDisplayMenu = nil
                        app.preferences.visibleTools = Preferences().visibleTools
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 300)
            Divider()
            CommandLayoutEditor(toolbar: true)
        }
    }
    var sidebarSettings: some View {
        let builtinNames = ["个人", "桌面", "下载", "文稿", "图片", "应用程序", "iCloud Drive"]
        return Form {
            Section("边栏分区") {
                Toggle("工作区", isOn: Binding(get: { app.preferences.sidebarShowWorkspaces != false }, set: { app.preferences.sidebarShowWorkspaces = $0 }))
                Toggle("常用位置", isOn: Binding(get: { app.preferences.sidebarShowFavorites != false }, set: { app.preferences.sidebarShowFavorites = $0 }))
                Toggle("自定义收藏分组", isOn: Binding(get: { app.preferences.sidebarShowBookmarks != false }, set: { app.preferences.sidebarShowBookmarks = $0 }))
                Toggle("“收藏当前文件夹”按钮", isOn: Binding(get: { app.preferences.sidebarShowAddBookmark != false }, set: { app.preferences.sidebarShowAddBookmark = $0 }))
                Toggle("设备与连接", isOn: Binding(get: { app.preferences.sidebarShowDevices != false }, set: { app.preferences.sidebarShowDevices = $0 }))
                Toggle("快捷启动", isOn: Binding(get: { app.preferences.sidebarShowQuickActions != false }, set: { app.preferences.sidebarShowQuickActions = $0 }))
                Toggle("最近访问", isOn: Binding(get: { app.preferences.sidebarShowRecent != false }, set: { app.preferences.sidebarShowRecent = $0 }))
                Stepper(
                    "最近访问显示条数：\(max(1, min(20, app.preferences.sidebarRecentLimit ?? 5)))",
                    value: Binding(
                        get: { max(1, min(20, app.preferences.sidebarRecentLimit ?? 5)) },
                        set: { app.preferences.sidebarRecentLimit = max(1, min(20, $0)) }
                    ),
                    in: 1...20
                )
            }
            Section("常用位置项目") {
                ForEach(builtinNames, id: \.self) { name in
                    Toggle(name, isOn: Binding(
                        get: { !(app.preferences.sidebarHiddenLocations ?? []).contains(name) },
                        set: { visible in
                            var hidden = Set(app.preferences.sidebarHiddenLocations ?? [])
                            if visible { hidden.remove(name) } else { hidden.insert(name) }
                            app.preferences.sidebarHiddenLocations = hidden.sorted()
                        }
                    ))
                }
            }
            Section {
                Button("恢复默认侧边栏设置") {
                    app.preferences.sidebarWidth = nil
                    app.preferences.sidebarShowWorkspaces = nil
                    app.preferences.sidebarShowFavorites = nil
                    app.preferences.sidebarHiddenLocations = nil
                    app.preferences.sidebarSectionOrder = nil
                    app.preferences.sidebarLocationOrder = nil
                    app.preferences.sidebarBookmarkGroupOrder = nil
                    app.preferences.sidebarVolumeOrder = nil
                    app.preferences.sidebarShowBookmarks = nil
                    app.preferences.sidebarShowAddBookmark = nil
                    app.preferences.sidebarShowDevices = nil
                    app.preferences.sidebarShowQuickActions = nil
                    app.preferences.sidebarShowRecent = nil
                    app.preferences.sidebarRecentLimit = nil
                }
            }
        }.formStyle(.grouped)
    }
    private var customSortRules: [SortRule] {
        app.preferences.customSortRules ?? SortRule.defaults
    }
    private func updateCustomSortRules(_ mutate: (inout [SortRule]) -> Void) {
        var rules = app.preferences.customSortRules ?? SortRule.defaults
        mutate(&rules)
        app.preferences.customSortRules = rules
        if !rules.isEmpty && app.preferences.customSortEnabled != true {
            app.preferences.customSortEnabled = true
        }
    }
    private var currentGrouping: GroupMode {
        app.preferences.defaultGrouping ?? app.activePane.tab.grouping ?? .none
    }
    var pathSettings: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = home.appendingPathComponent("Desktop").path
        let currentDefault = app.preferences.defaultNewTabPath ?? desktop
        let grouping = currentGrouping
        let customEnabled = app.preferences.customSortEnabled == true
        let rules = customSortRules
        let usedFields = Set(rules.map(\.field))
        let availableFields = SortField.allCases.filter { !usedFields.contains($0) }
        return Form {
            Section("新标签页路径") {
                Toggle("沿用当前视图路径", isOn: Binding(get: { app.preferences.newTabUsesCurrentPath == true }, set: { app.preferences.newTabUsesCurrentPath = $0 }))
                LabeledContent("默认路径") {
                    Text(currentDefault).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 8) {
                    Button("桌面") { app.preferences.defaultNewTabPath = desktop }
                    Button("个人") { app.preferences.defaultNewTabPath = home.path }
                    Button("下载") { app.preferences.defaultNewTabPath = home.appendingPathComponent("Downloads").path }
                    Button("文稿") { app.preferences.defaultNewTabPath = home.appendingPathComponent("Documents").path }
                    Button("应用程序") { app.preferences.defaultNewTabPath = "/Applications" }
                    Button("选择文件夹…") { chooseFolder { app.preferences.defaultNewTabPath = $0.path } }
                }
                .disabled(app.preferences.newTabUsesCurrentPath == true)
            }
            Section("排序与分组") {
                Toggle("文件夹优先排列", isOn: Binding(get: { app.preferences.foldersFirst }, set: { app.preferences.foldersFirst = $0 }))
                Picker("分组方式", selection: Binding(get: { grouping }, set: { app.applyDefaultGrouping($0) })) {
                    ForEach(GroupMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if grouping != .none {
                    Picker("分组顺序", selection: Binding(get: { app.preferences.groupingDescending ?? false }, set: { app.preferences.groupingDescending = $0 })) {
                        Text(grouping.directionLabel(descending: false)).tag(false)
                        Text(grouping.directionLabel(descending: true)).tag(true)
                    }
                }
                Toggle("启用自定义多级排序", isOn: Binding(
                    get: { customEnabled },
                    set: { enabled in
                        if enabled && (app.preferences.customSortRules == nil || app.preferences.customSortRules?.isEmpty == true) {
                            app.preferences.customSortRules = SortRule.defaults
                        }
                        app.preferences.customSortEnabled = enabled
                    }
                ))
                VStack(alignment: .leading, spacing: 8) {
                    Text("按优先级从上到下依次排序；上一字段相同时，按下一字段继续排。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if rules.isEmpty {
                        Text("尚未添加排序字段，请从下方选择可用字段。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                                HStack(spacing: 8) {
                                    Text("\(index + 1)")
                                        .font(.system(size: 11, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(index == 0 && rule.enabled && customEnabled ? .white : .secondary)
                                        .frame(width: 24, height: 20)
                                        .background(
                                            index == 0 && rule.enabled && customEnabled ? app.accent : Color.secondary.opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                    Toggle("", isOn: Binding(
                                        get: { rule.enabled },
                                        set: { value in updateCustomSortRules { if $0.indices.contains(index) { $0[index].enabled = value } } }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .labelsHidden()
                                    .help(rule.enabled ? "停用此字段" : "启用此字段")
                                    Picker("", selection: Binding(
                                        get: { rule.field },
                                        set: { newField in
                                            updateCustomSortRules {
                                                guard $0.indices.contains(index) else { return }
                                                $0[index].field = newField
                                                $0[index].ascending = newField.defaultAscending
                                            }
                                        }
                                    )) {
                                        ForEach(SortField.allCases) { field in
                                            Text(field.title).tag(field)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 112, alignment: .leading)
                                    Picker("", selection: Binding(
                                        get: { rule.ascending },
                                        set: { newAsc in updateCustomSortRules { if $0.indices.contains(index) { $0[index].ascending = newAsc } } }
                                    )) {
                                        if rule.field.defaultAscending {
                                            Text(rule.field.directionLabel(ascending: true)).tag(true)
                                            Text(rule.field.directionLabel(ascending: false)).tag(false)
                                        } else {
                                            Text(rule.field.directionLabel(ascending: false)).tag(false)
                                            Text(rule.field.directionLabel(ascending: true)).tag(true)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 190, alignment: .leading)
                                    Spacer(minLength: 4)
                                    HStack(spacing: 2) {
                                        Button {
                                            updateCustomSortRules {
                                                guard index > 0, index < $0.count else { return }
                                                $0.swapAt(index, index - 1)
                                            }
                                        } label: { Image(systemName: "arrow.up") }
                                        .buttonStyle(.borderless)
                                        .disabled(index == 0)
                                        .help("提高优先级")
                                        Button {
                                            updateCustomSortRules {
                                                guard index >= 0, index + 1 < $0.count else { return }
                                                $0.swapAt(index, index + 1)
                                            }
                                        } label: { Image(systemName: "arrow.down") }
                                        .buttonStyle(.borderless)
                                        .disabled(index == rules.count - 1)
                                        .help("降低优先级")
                                        Button {
                                            updateCustomSortRules {
                                                guard $0.indices.contains(index) else { return }
                                                $0.remove(at: index)
                                            }
                                        } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.secondary)
                                        .help("移除此条件")
                                    }
                                }
                                .opacity(rule.enabled ? 1 : 0.5)
                            }
                        }
                    }
                    HStack(alignment: .top, spacing: 8) {
                        if !availableFields.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(availableFields) { field in
                                    Button {
                                        updateCustomSortRules { $0.append(SortRule(field: field)) }
                                    } label: {
                                        Label(field.title, systemImage: "plus")
                                            .font(.system(size: 11))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .controlSize(.small)
                                    .help("添加「\(field.title)」（默认：\(field.defaultBadge)）")
                                }
                            }
                        }
                        Spacer(minLength: 4)
                        Button("重置规则") {
                            app.preferences.customSortRules = SortRule.defaults
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 2)
                }
                .opacity(customEnabled ? 1 : 0.65)
            }
            Section("列表视图") {
                Toggle("列表视图显示详细信息列（修改日期／大小／种类）", isOn: Binding(get: { app.preferences.showListColumns == true }, set: { app.preferences.showListColumns = $0 }))
            }
            Section("路径导航按键") {
                Toggle("键盘左右箭头后退／进入路径或前进", isOn: Binding(get: { app.preferences.arrowKeyNavigation != false }, set: { app.preferences.arrowKeyNavigation = $0 }))
            }
            Section {
                Button("恢复默认路径设置") {
                    app.preferences.defaultNewTabPath = nil
                    app.preferences.newTabUsesCurrentPath = nil
                    app.preferences.foldersFirst = true
                    app.preferences.customSortEnabled = nil
                    app.preferences.customSortRules = nil
                    app.preferences.defaultGrouping = nil
                    app.preferences.groupingDescending = nil
                    for pane in app.panes { pane.setGrouping(.none) }
                    app.preferences.showListColumns = nil
                    app.preferences.arrowKeyNavigation = nil
                }
            }
        }.formStyle(.grouped)
    }
    var bottomBarSettings: some View {
        Form {
            Section("面包屑") {
                Toggle("显示路径面包屑", isOn: Binding(get: { app.preferences.showPathBar == true }, set: { app.preferences.showPathBar = $0 }))
            }
            Section("状态栏") {
                Picker("文件数量和大小", selection: Binding(get: { app.preferences.statusBarMode ?? "active" }, set: { app.preferences.statusBarMode = $0 })) {
                    Text("仅当前窗格").tag("active")
                    Text("所有窗格").tag("all")
                    Text("隐藏").tag("hidden")
                }
            }
            Section("暂存栏") {
                Toggle("显示暂存架", isOn: Binding(get: { app.preferences.showShelf }, set: { app.preferences.showShelf = $0 }))
                Toggle("从其他应用拖动文件时，晃动鼠标唤起浮动暂存架", isOn: Binding(get: { app.preferences.externalDragShelf ?? true }, set: { app.preferences.externalDragShelf = $0 }))
            }
            Section {
                Button("恢复默认底部栏") {
                    let defaults = Preferences()
                    var preferences = app.preferences
                    preferences.showPathBar = defaults.showPathBar
                    preferences.statusBarMode = defaults.statusBarMode
                    preferences.showShelf = defaults.showShelf
                    preferences.externalDragShelf = defaults.externalDragShelf
                    app.preferences = preferences
                }
            }
        }.formStyle(.grouped)
    }

    var appearance: some View { Form {
        Section("界面") {
            Picker("外观", selection: Binding(get: { app.preferences.appearance }, set: { app.preferences.appearance = $0 })) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }
            Picker("工作区强调色", selection: Binding(get: { app.workspace.color }, set: { app.workspace.color = $0 })) { ForEach(Palette.names, id: \.self) { Text($0.capitalized).tag($0) } }
            Toggle("显示文件预览边栏", isOn: Binding(get: { app.preferences.showInspector }, set: { app.preferences.showInspector = $0 }))
        }
    }.formStyle(.grouped) }
    var browsing: some View { Form {
        Toggle("文件夹优先排列", isOn: Binding(get: { app.preferences.foldersFirst }, set: { app.preferences.foldersFirst = $0 }))
        Toggle("自动保存工作区", isOn: Binding(get: { app.preferences.autoSave }, set: { app.preferences.autoSave = $0 }))
        LabeledContent("终端应用") { Text(URL(fileURLWithPath: app.preferences.terminal).deletingPathExtension().lastPathComponent); Button("选择…") { chooseApp { app.preferences.terminal = $0.path } } }
        LabeledContent("编辑器应用") { Text(URL(fileURLWithPath: app.preferences.editor).deletingPathExtension().lastPathComponent); Button("选择…") { chooseApp { app.preferences.editor = $0.path } } }
        Button(SMAppService.mainApp.status == .enabled ? "关闭登录时启动" : "登录时启动 Findx") { do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } } catch { app.notice = error.localizedDescription } }
    }.formStyle(.grouped) }
    var desktopManagement: some View { Form {
        Section("Findx 桌面接管层") {
            Toggle("启用 Findx 桌面管理", isOn: Binding(get: { app.preferences.desktopEnabled ?? false }, set: { app.preferences.desktopEnabled = $0 }))
            Toggle("显示桌面图标", isOn: Binding(get: { app.preferences.desktopShowIcons ?? true }, set: { app.preferences.desktopShowIcons = $0 }))
            Picker("桌面排序", selection: Binding(get: { app.preferences.desktopSort ?? .name }, set: { app.preferences.desktopSort = $0 })) {
                ForEach(SortMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            Toggle("升序排列", isOn: Binding(get: { app.preferences.desktopAscending ?? true }, set: { app.preferences.desktopAscending = $0 }))
            Toggle("文件夹优先", isOn: Binding(get: { app.preferences.desktopFoldersFirst ?? true }, set: { app.preferences.desktopFoldersFirst = $0 }))

        }
        Section("系统 Finder 桌面图标") {
            LabeledContent("Finder 桌面状态", value: finderDesktopHidden ? "已隐藏系统桌面图标" : "正在显示系统桌面图标")
            Button(finderDesktopHidden ? "恢复系统 Finder 桌面图标" : "隐藏系统 Finder 桌面图标（仅保留 Findx 桌面）") {
                do {
                    let targetHidden = !finderDesktopHidden
                    try FinderDesktopControl.setHidden(targetHidden)
                    finderDesktopHidden = FinderDesktopControl.isHidden()
                } catch { app.notice = error.localizedDescription }
            }
            Text("仅在主动点击上方按钮时调整系统偏好 `CreateDesktop` 并重启 Finder，可随时一键恢复。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }.formStyle(.grouped).onAppear { finderDesktopHidden = FinderDesktopControl.isHidden() } }
    var templates: some View { VStack(alignment: .leading) {
        ScrollView { VStack(spacing: 15) { ForEach($app.session.templates) { $t in
            GroupBox { VStack(alignment: .leading, spacing: 8) {
                HStack { TextField("名称", text: $t.name); Button(role: .destructive) { app.session.templates.removeAll { $0.id == t.id }; app.changed() } label: { Image(systemName: "minus.circle") } }
                TextField("文件名，例如 日志-$date(yyyyMMdd).md", text: $t.filename)
                Text("预定义内容").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $t.content).font(.system(.caption, design: .monospaced)).frame(height: 85)
            }.padding(5) }
        } } }
        Button("添加模板") { app.session.templates.append(FileTemplate(name: "新模板", filename: "未命名.txt", content: "")); app.changed() }
    }.padding(20).onDisappear { app.changed() } }
    var colors: some View { VStack(alignment: .leading, spacing: 12) {
        Toggle("按规则为文件着色", isOn: Binding(get: { app.preferences.colorRules }, set: {
            app.preferences.colorRules = $0
            app.preferences.colorRulesUserConfigured = true
        }))
        ScrollView { ForEach($app.session.colorRules) { $r in GroupBox {
            VStack(spacing: 8) {
                HStack { TextField("名称", text: $r.name); Picker("颜色", selection: $r.color) { ForEach(Palette.names, id: \.self) { Text($0).tag($0) } }.frame(width: 160); Button { app.session.colorRules.removeAll { $0.id == r.id }; app.changed() } label: { Image(systemName: "minus.circle") } }
                TextField("扩展名，逗号分隔", text: $r.extensions)
                TextField("名称正则（可选）", text: $r.pattern)
                TextField("最小字节数", value: $r.minimumSize, format: .number)
                HStack {
                    TextField("最小宽度 (px)", value: Binding(get:{r.minWidth ?? 0},set:{r.minWidth = max(0,$0)}),format:.number)
                    TextField("最小高度 (px)", value: Binding(get:{r.minHeight ?? 0},set:{r.minHeight = max(0,$0)}),format:.number)
                    TextField("最短时长 (秒)", value: Binding(get:{r.minSeconds ?? 0},set:{r.minSeconds = max(0,$0)}),format:.number)
                }
            }.padding(5)
        } } }
        Button("添加规则") { app.session.colorRules.append(ColorRule(name: "新规则", extensions: "")); app.changed() }
    }.padding(20).onDisappear { app.changed() } }
    var quickActions: some View { VStack(alignment: .leading, spacing: 12) {
        ScrollView { ForEach($app.session.quickActions) { $a in GroupBox { VStack(alignment: .leading, spacing: 7) {
            HStack { TextField("名称", text: $a.name); Button { app.session.quickActions.removeAll { $0.id == a.id }; app.changed() } label: { Image(systemName: "minus.circle") } }
            TextField("可执行文件绝对路径", text: $a.executable)
            TextEditor(text: $a.arguments).font(.system(.caption, design: .monospaced)).frame(height: 95)
        }.padding(5) } } }
        HStack { Button("添加命令") { app.session.quickActions.append(QuickAction(name: "新命令", executable: "/usr/bin/open", arguments: "$folder")); app.changed() }; Button("添加快捷指令") { app.session.quickActions.append(QuickAction(name: "运行快捷指令", executable: "/usr/bin/shortcuts", arguments: "run\n快捷指令名称\n--input-path\n$items")); app.changed() } }
    }.padding(20).onDisappear { app.changed() } }
    var hotkeys: some View {
        let conflicts = CommandHotkeyCatalog.conflicts(in: app.preferences)
        let categories = Array(NSOrderedSet(array: CommandHotkeyCatalog.specs.map(\.category))) as? [String] ?? []
        return VStack(spacing: 0) {
            Form {
                Section("全局热键（任意应用前台可用）") {
                    ForEach(GlobalHotkeyAction.allCases) { action in
                        LabeledContent(action.title) {
                            ShortcutRecorderButton(binding: app.preferences.globalHotkey(for: action), placeholder: "未设置") { next in
                                app.preferences.setGlobalHotkey(next, for: action)
                                GlobalHotkeyManager.shared.apply(preferences: app.preferences)
                            }
                        }
                    }
                }
                if !conflicts.isEmpty {
                    Section {
                        Label("检测到 \(conflicts.count) 组快捷键冲突，请调整重复项。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    }
                }
                ForEach(categories, id: \.self) { category in
                    Section(category) {
                        ForEach(CommandHotkeyCatalog.specs.filter { $0.category == category }) { spec in
                            let current = app.preferences.binding(for: spec.id)
                            let hasConflict = current.flatMap { conflicts[$0]?.count } ?? 0 > 1
                            LabeledContent {
                                HStack(spacing: 8) {
                                    if hasConflict {
                                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("与其他命令快捷键冲突")
                                    }
                                    ShortcutRecorderButton(binding: current) { next in
                                        app.preferences.setBinding(next, for: spec.id)
                                    }
                                    if current != spec.fallback {
                                        Button("默认") { app.preferences.setBinding(spec.fallback, for: spec.id) }.controlSize(.small)
                                    }
                                }
                            } label: {
                                Text(spec.title)
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("全部恢复默认") {
                    app.preferences.keyBindings = nil
                    app.preferences.shortcuts = [:]
                    app.preferences.globalHotkeys = nil
                    GlobalHotkeyManager.shared.apply(preferences: app.preferences)
                }
            }.padding(.horizontal, 16).padding(.bottom, 12)
        }
    }
    private var aboutSettings: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        return Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56)
                    Text("Findx").font(.system(size: 20, weight: .semibold))
                }
                LabeledContent("版本号", value: info["CFBundleShortVersionString"] as? String ?? "开发版")
                LabeledContent("作者", value: "Levy Qian")
                LabeledContent("GitHub") {
                    let address = "https://github.com/ql17826861179/Findx"
                    if let url = URL(string: address) {
                        Link(address, destination: url)
                    }
                }
                LabeledContent("支持方式", value: "捐赠待接入")
            }
        }.formStyle(.grouped)
    }

    var configuration: some View { Form {
        Section("工作区与设置") {
            Button("立即保存") { app.capture(); app.save() }
            Button("导出配置…") {
                app.capture(); let panel = NSSavePanel(); panel.nameFieldStringValue = "Findx-configuration.json"
                if panel.runModal() == .OK, let url = panel.url {
                    let snapshot = app.session; configurationBusy = true
                    Task { defer { configurationBusy = false }; do { try await Task.detached { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic) }.value } catch { app.notice = error.localizedDescription } }
                }
            }
            Button("导入配置…") {
                let panel = NSOpenPanel(); panel.canChooseDirectories = false
                if panel.runModal() == .OK, let url = panel.url {
                    configurationBusy = true
                    Task { defer { configurationBusy = false }; do {
                        let s = try await Task.detached {
                            let data = try Data(contentsOf: url, options: .mappedIfSafe)
                            guard data.count <= 16 * 1024 * 1024 else { throw FindxError.message("配置文件超过 16 MB。") }
                            let s = try JSONDecoder().decode(SessionState.self, from: data); try s.validate(); return s
                        }.value
                        try app.importSession(s)
                    } catch { app.notice = error.localizedDescription } }
                }
            }
            Button("打开配置目录") { NSWorkspace.shared.open(Persistence.root) }
        }
    }.formStyle(.grouped).disabled(configurationBusy) }
    func chooseApp(_ completion: (URL) -> Void) { let panel = NSOpenPanel(); panel.directoryURL = URL(fileURLWithPath: "/Applications"); panel.allowedContentTypes = [.application]; if panel.runModal() == .OK, let url = panel.url { completion(url) } }
    func chooseFolder(_ completion: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { completion(url) }
    }
}
