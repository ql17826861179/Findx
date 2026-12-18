import SwiftUI

struct FileGroupHeader: View {
    @EnvironmentObject var app: AppModel
    let group: FileGroup
    @ObservedObject var pane: PaneModel
    var body: some View {
        let collapsed = pane.tab.collapsedGroups?.contains(group.id) == true
        Button { app.focus(pane); pane.toggleGroup(group.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                Text(group.title)
                Text("\(group.items.count)").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }.font(FinderMetrics.groupTitle).frame(height: 27).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct PaneDisplayMenu: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    var body: some View {
        ForEach(ViewMode.allCases) { view in
            Button { pane.setView(view) } label: { Label(view.title, systemImage: pane.tab.view == view ? "checkmark" : view.symbol) }
        }
        Divider()
        Menu("排序") {
            let usingCustom = app.preferences.customSortEnabled == true && !app.activeCustomSortRules.isEmpty
            if usingCustom || !(app.preferences.customSortRules ?? []).isEmpty {
                Button {
                    app.preferences.customSortEnabled = !(app.preferences.customSortEnabled == true)
                } label: {
                    Label("自定义多级排序", systemImage: usingCustom ? "checkmark" : "")
                }
                Divider()
            }
            ForEach(SortMode.allCases) { sort in
                Button {
                    app.preferences.customSortEnabled = false
                    pane.tab.sort = sort
                } label: {
                    Label(sort.title, systemImage: !usingCustom && pane.tab.sort == sort ? "checkmark" : "")
                }
            }
            if !usingCustom {
                Divider()
                Button(pane.tab.ascending ? "降序排列" : "升序排列") { pane.tab.ascending.toggle() }
            }
            Divider()
            Button("自定义排序与分组…") { app.sheet = .sortSettings }
        }
        Menu("分组") {
            ForEach(GroupMode.allCases) { mode in Button { pane.setGrouping(mode) } label: { Label(mode.title, systemImage: (pane.tab.grouping ?? .none) == mode ? "checkmark" : "") } }
            if pane.tab.grouping != nil && pane.tab.grouping != GroupMode.none {
                Divider()
                Button("展开所有分组") { pane.tab.collapsedGroups = [] }
                Button("收起所有分组") { pane.tab.collapsedGroups = Set(pane.displayedGroups.map(\.id)) }
            }
        }
        Button(pane.tab.showHidden ? "隐藏隐藏项目" : "显示隐藏项目") { pane.tab.showHidden.toggle(); pane.reload() }
        Divider()
        Menu("视图样式") {
            ForEach(app.library.profiles) { profile in Button(profile.name) { pane.applyDisplay(profile.options) } }
            if !app.library.profiles.isEmpty { Divider() }
            Button("保存当前样式…") { app.saveViewProfile(pane) }
        }
        Button("显示选项…") { app.focus(pane); app.sheet = .display }
    }
}

struct DisplayOptionsTool: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: PaneModel
    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(title: "显示选项").padding(20)
            TabView {
                current.tabItem { Text("当前窗格") }
                ViewProfilesEditor().tabItem { Text("视图样式") }
                FolderDisplayEditor().tabItem { Text("文件夹") }
                FileKindsEditor().tabItem { Text("文件种类") }
            }.padding([.horizontal, .bottom], 16)
        }.frame(width: 700, height: 610)
    }
    var current: some View {
        Form {
            DisplayOptionsFields(options: Binding(get: { DisplayOptions(pane.tab, iconSize: app.preferences.iconSize) }, set: { pane.applyDisplay($0) }))
            Section("保存") {
                Button("保存为视图样式…") { app.saveViewProfile(pane) }
                Button("保存此文件夹的显示设置") { app.saveFolderDisplay(pane) }
                Button("保存并应用于子文件夹") { app.saveFolderDisplay(pane, includeChildren: true) }
                if app.library.folders[pane.url.standardizedFileURL.path] != nil { Button("移除此文件夹的显示设置") { app.removeFolderDisplay(pane.url.standardizedFileURL.path) } }
                Button("设为默认显示设置") { app.library.defaultDisplay = DisplayOptions(pane.tab, iconSize: app.preferences.iconSize) }
                if app.library.defaultDisplay != nil { Button("清除默认显示设置") { app.library.defaultDisplay = nil } }
            }
        }.formStyle(.grouped)
    }
}

struct DisplayOptionsFields: View {
    @Binding var options: DisplayOptions
    var body: some View {
        Section("显示") {
            Picker("视图", selection: $options.view) { ForEach(ViewMode.allCases) { Text($0.title).tag($0) } }
            Picker("排序", selection: $options.sort) { ForEach(SortMode.allCases) { Text($0.title).tag($0) } }
            Toggle("升序排列", isOn: $options.ascending)
            Picker("分组", selection: $options.grouping) { ForEach(GroupMode.allCases) { Text($0.title).tag($0) } }
            Toggle("显示隐藏项目", isOn: $options.hidden)
        }
    }
}

struct ViewProfilesEditor: View {
    @EnvironmentObject var app: AppModel
    @State private var selected: UUID?
    var profile: ViewProfile? { app.library.profiles.first { $0.id == selected } }
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selected) { ForEach(app.library.profiles) { profile in Text(profile.name).tag(profile.id) } }
                HStack {
                    Button { app.saveViewProfile(app.activePane) } label: { Image(systemName: "plus") }
                    Button { if let selected { app.library.profiles.removeAll { $0.id == selected }; self.selected = nil } } label: { Image(systemName: "minus") }.disabled(profile == nil)
                    Spacer()
                }.padding(10)
            }.frame(width: 180)
            Divider()
            if let profile {
                Form {
                    TextField("名称", text: Binding(get: { app.library.profiles.first { $0.id == profile.id }?.name ?? "" }, set: { name in update(profile.id) { $0.name = name } }))
                    DisplayOptionsFields(options: Binding(get: { app.library.profiles.first { $0.id == profile.id }?.options ?? profile.options }, set: { options in update(profile.id) { $0.options = options } }))
                    Button("应用于当前窗格") { if let updated = app.library.profiles.first(where: { $0.id == profile.id }) { app.activePane.applyDisplay(updated.options) } }
                    Button("用当前窗格设置更新") { update(profile.id) { $0.options = DisplayOptions(app.activePane.tab, iconSize: app.preferences.iconSize) } }
                }.formStyle(.grouped)
            } else { ContentUnavailableView("视图样式", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity) }
        }
    }
    func update(_ id: UUID, edit: (inout ViewProfile) -> Void) {
        var library = app.library; guard let index = library.profiles.firstIndex(where: { $0.id == id }) else { return }; edit(&library.profiles[index]); app.library = library
    }
}

struct FolderDisplayEditor: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        List {
            ForEach(app.library.folders.keys.sorted(), id: \.self) { path in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(path).lineLimit(2).textSelection(.enabled)
                        Toggle("应用于子文件夹", isOn: Binding(get: { app.library.folderSubtrees?.contains(path) == true }, set: { enabled in
                            var library = app.library, subtrees = library.folderSubtrees ?? []
                            if enabled { subtrees.insert(path) } else { subtrees.remove(path) }; library.folderSubtrees = subtrees; app.library = library
                        })).controlSize(.small)
                    }
                    Spacer()
                    Button("应用") { if let options = app.library.folders[path] { app.activePane.applyDisplay(options) } }
                    Button { app.removeFolderDisplay(path) } label: { Image(systemName: "minus.circle") }
                }.padding(.vertical, 4)
            }
        }.overlay { if app.library.folders.isEmpty { ContentUnavailableView("没有保存的文件夹", systemImage: "folder") } }
    }
}

struct FileKindsEditor: View {
    @EnvironmentObject var app: AppModel
    var rules: [FileKindRule] { app.library.fileKinds ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    HStack {
                        VStack(spacing: 7) {
                            TextField("种类名称", text: binding(rule.id, \.name))
                            TextField("扩展名，逗号分隔", text: binding(rule.id, \.extensions))
                        }
                        VStack(spacing: 3) {
                            Button { move(index, -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0)
                            Button { move(index, 1) } label: { Image(systemName: "chevron.down") }.disabled(index == rules.count - 1)
                        }.controlSize(.mini)
                        Button { app.library.fileKinds?.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                    }.padding(.vertical, 5)
                }
            }
            Button("添加种类") { var library = app.library; library.fileKinds = (library.fileKinds ?? []) + [FileKindRule(name: "新种类", extensions: "")]; app.library = library }.padding(.horizontal, 12)
        }.padding(.vertical, 12)
    }
    func binding(_ id: UUID, _ key: WritableKeyPath<FileKindRule, String>) -> Binding<String> {
        Binding(get: { rules.first { $0.id == id }?[keyPath: key] ?? "" }, set: { value in
            var library = app.library; guard let index = library.fileKinds?.firstIndex(where: { $0.id == id }) else { return }; library.fileKinds?[index][keyPath: key] = value; app.library = library
        })
    }
    func move(_ index: Int, _ offset: Int) { var library = app.library; library.fileKinds?.swapAt(index, index + offset); app.library = library }
}
