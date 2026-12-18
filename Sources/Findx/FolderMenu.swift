import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct FolderMenu {
    let app: AppModel
    let pane: PaneModel
    let folder: URL

    struct Entry {
        var title: String
        var checked: Bool = false
        var children: [Entry] = []
        var action: () -> Void = {}
        static var divider: Entry { Entry(title: "") }
    }

    var entries: [Entry] {
        let mode = pane.tab.grouping ?? .none
        var items = [Entry(title: "新建文件夹") { app.create(directory: true, in: folder) }]
        if app.hub.remoteClipboard != nil || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            items.append(Entry(title: "粘贴项目") { app.paste(into: folder) })
        }
        if folder.isFileURL {
            items += [.divider, Entry(title: "显示简介") { app.showItemInfo([folder]) }]
        }
        items += [
            .divider,
            Entry(title: "显示方式", children: ViewMode.allCases.map { view in
                Entry(title: view.title, checked: pane.tab.view == view) { pane.setView(view) }
            }),
            Entry(title: "使用群组", checked: mode != .none) { pane.setGrouping(mode == .none ? .kind : .none) },
            Entry(title: "分组方式", children: GroupMode.allCases.map { group in
                Entry(title: group.title, checked: group == mode) { pane.setGrouping(group) }
            }),
            Entry(title: "排序方式", children: {
                let usingCustom = app.preferences.customSortEnabled == true && !app.activeCustomSortRules.isEmpty
                var list: [Entry] = []
                if usingCustom || !(app.preferences.customSortRules ?? []).isEmpty {
                    list.append(Entry(title: "自定义多级排序", checked: usingCustom) { app.preferences.customSortEnabled = !(app.preferences.customSortEnabled == true) })
                    list.append(.divider)
                }
                list += SortMode.allCases.map { sort in
                    Entry(title: sort.title, checked: !usingCustom && pane.tab.sort == sort) {
                        app.preferences.customSortEnabled = false
                        pane.tab.sort = sort
                    }
                }
                if !usingCustom {
                    list += [.divider, Entry(title: "升序", checked: pane.tab.ascending) { pane.tab.ascending = true },
                             Entry(title: "降序", checked: !pane.tab.ascending) { pane.tab.ascending = false }]
                }
                list += [.divider, Entry(title: "自定义排序与分组…") { app.sheet = .sortSettings }]
                return list
            }()),
            Entry(title: "查看显示选项") { app.sheet = .display },
            .divider
        ]
        if folder.isFileURL {
            let templates = FileTemplate.visible(app.session.templates)
            if templates.isEmpty {
                items.append(Entry(title: "新建文件") { app.create(directory: false, in: folder) })
            } else {
                items.append(Entry(title: "新建文件", children: templates.map { template in
                    Entry(title: template.name) { app.create(directory: false, template: template, in: folder) }
                }))
            }
        }
        items.append(Entry(title: "复制路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(folder.isFileURL ? folder.path : folder.absoluteString, forType: .string)
        })
        items.append(Entry(title: "刷新") { pane.reload() })
        return items
    }

    func perform(_ entry: Entry) {
        app.focus(pane)
        if !pane.selection.isEmpty { pane.selection = [] }
        entry.action()
    }

    func populate(_ menu: NSMenu) {
        func append(_ entries: [Entry], to menu: NSMenu) {
            for entry in entries {
                if entry.title.isEmpty { menu.addItem(.separator()); continue }
                if entry.children.isEmpty {
                    let item = FileMenuItem(title: entry.title) { perform(entry) }
                    item.state = entry.checked ? .on : .off
                    menu.addItem(item)
                } else {
                    let child = NSMenu(title: entry.title)
                    append(entry.children, to: child)
                    menu.addItem(withTitle: entry.title, action: nil, keyEquivalent: "").submenu = child
                }
            }
        }
        append(entries, to: menu)
    }
}

struct FolderMenuContents: View {
    @EnvironmentObject var app: AppModel
    let pane: PaneModel
    let folder: URL
    var body: some View {
        let menu = FolderMenu(app: app, pane: pane, folder: folder)
        ForEach(Array(menu.entries.enumerated()), id: \.offset) { _, item in
            if item.children.isEmpty { row(item, menu) }
            else {
                Menu(item.title) {
                    ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in row(child, menu) }
                }
            }
        }
    }
    @ViewBuilder private func row(_ entry: FolderMenu.Entry, _ menu: FolderMenu) -> some View {
        if entry.title.isEmpty { Divider() }
        else if entry.checked { Button { menu.perform(entry) } label: { Label(entry.title, systemImage: "checkmark") } }
        else { Button(entry.title) { menu.perform(entry) } }
    }
}

extension AppModel {
    func showItemInfo(_ urls: [URL]) {
        guard let url = urls.first else { return }
        detailTitle = urls.count == 1 ? url.lastPathComponent + " 的简介" : "\(urls.count) 个项目的简介"
        Task {
            detailText = await Task.detached {
                urls.map { url in
                    let item = FileItem(url, rich: true)
                    var lines = [item.name, item.kind, url.path]
                    if !item.isDirectory { lines.append(item.sizeText) }
                    if item.created != .distantPast { lines.append("创建日期  " + item.created.formatted()) }
                    if item.modified != .distantPast { lines.append("修改日期  " + item.modified.formatted()) }
                    if !item.tags.isEmpty { lines.append("标签  " + item.tags.joined(separator: "、")) }
                    return lines.joined(separator: "\n")
                }.joined(separator: "\n\n")
            }.value
        }
    }
}

extension AppModel {
    func openItem(_ url: URL, with application: URL?) {
        let target: URL
        if let application { target = application }
        else {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            panel.allowedContentTypes = [.application]
            panel.prompt = "打开"
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            target = chosen
        }
        NSWorkspace.shared.open([url], withApplicationAt: target, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.notice = error.localizedDescription } }
        }
    }

    func duplicateItems(_ urls: [URL]) {
        for (parent, items) in Dictionary(grouping: urls, by: { $0.deletingLastPathComponent() }) {
            transfer(items, to: parent, move: false)
        }
    }
}
