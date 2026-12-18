import AppKit
import Carbon.HIToolbox
import SwiftUI

struct KeyBinding: Codable, Equatable, Hashable {
    var key: String
    var command: Bool = false
    var shift: Bool = false
    var option: Bool = false
    var control: Bool = false

    init(key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key.lowercased()
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let control = flags.contains(.control)
        guard let token = Self.keyToken(for: event) else { return nil }
        // Require at least one modifier unless it's a function key.
        let isFunction = token.hasPrefix("f") && token.count > 1 && Int(token.dropFirst()) != nil
        guard command || option || control || isFunction else { return nil }
        self.init(key: token, command: command, shift: shift, option: option, control: control)
    }

    var eventModifiers: SwiftUI.EventModifiers {
        var result: SwiftUI.EventModifiers = []
        if command { result.insert(.command) }
        if shift { result.insert(.shift) }
        if option { result.insert(.option) }
        if control { result.insert(.control) }
        return result
    }

    var keyboardShortcut: KeyboardShortcut? {
        guard let equivalent = keyEquivalent else { return nil }
        return KeyboardShortcut(equivalent, modifiers: eventModifiers)
    }

    var keyEquivalent: KeyEquivalent? {
        switch key {
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "delete": return .delete
        case "return": return .return
        case "space": return .space
        case "tab": return .tab
        case "escape": return .escape
        default:
            guard key.count == 1, let ch = key.first else { return nil }
            return KeyEquivalent(ch)
        }
    }

    var displayString: String {
        var prefix = ""
        if control { prefix += "⌃" }
        if option { prefix += "⌥" }
        if shift { prefix += "⇧" }
        if command { prefix += "⌘" }
        let label: String
        switch key {
        case "up": label = "↑"
        case "down": label = "↓"
        case "left": label = "←"
        case "right": label = "→"
        case "delete": label = "⌫"
        case "return": label = "↩"
        case "space": label = "Space"
        case "tab": label = "⇥"
        case "escape": label = "⎋"
        default: label = key.uppercased()
        }
        return prefix + label
    }

    var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if command { mask |= UInt32(cmdKey) }
        if shift { mask |= UInt32(shiftKey) }
        if option { mask |= UInt32(optionKey) }
        if control { mask |= UInt32(controlKey) }
        return mask
    }

    var carbonKeyCode: UInt32? {
        Self.keyCodeMap[key]
    }

    static func keyToken(for event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case kVK_UpArrow: return "up"
        case kVK_DownArrow: return "down"
        case kVK_LeftArrow: return "left"
        case kVK_RightArrow: return "right"
        case kVK_Delete, kVK_ForwardDelete: return "delete"
        case kVK_Return, kVK_ANSI_KeypadEnter: return "return"
        case kVK_Space: return "space"
        case kVK_Tab: return "tab"
        case kVK_Escape: return nil
        case kVK_F1: return "f1"
        case kVK_F2: return "f2"
        case kVK_F3: return "f3"
        case kVK_F4: return "f4"
        case kVK_F5: return "f5"
        case kVK_F6: return "f6"
        case kVK_F7: return "f7"
        case kVK_F8: return "f8"
        case kVK_F9: return "f9"
        case kVK_F10: return "f10"
        case kVK_F11: return "f11"
        case kVK_F12: return "f12"
        default:
            let chars = event.charactersIgnoringModifiers?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard chars.count == 1 else { return nil }
            return chars
        }
    }

    private static let keyCodeMap: [String: UInt32] = [
        "a": UInt32(kVK_ANSI_A), "b": UInt32(kVK_ANSI_B), "c": UInt32(kVK_ANSI_C), "d": UInt32(kVK_ANSI_D),
        "e": UInt32(kVK_ANSI_E), "f": UInt32(kVK_ANSI_F), "g": UInt32(kVK_ANSI_G), "h": UInt32(kVK_ANSI_H),
        "i": UInt32(kVK_ANSI_I), "j": UInt32(kVK_ANSI_J), "k": UInt32(kVK_ANSI_K), "l": UInt32(kVK_ANSI_L),
        "m": UInt32(kVK_ANSI_M), "n": UInt32(kVK_ANSI_N), "o": UInt32(kVK_ANSI_O), "p": UInt32(kVK_ANSI_P),
        "q": UInt32(kVK_ANSI_Q), "r": UInt32(kVK_ANSI_R), "s": UInt32(kVK_ANSI_S), "t": UInt32(kVK_ANSI_T),
        "u": UInt32(kVK_ANSI_U), "v": UInt32(kVK_ANSI_V), "w": UInt32(kVK_ANSI_W), "x": UInt32(kVK_ANSI_X),
        "y": UInt32(kVK_ANSI_Y), "z": UInt32(kVK_ANSI_Z),
        "0": UInt32(kVK_ANSI_0), "1": UInt32(kVK_ANSI_1), "2": UInt32(kVK_ANSI_2), "3": UInt32(kVK_ANSI_3),
        "4": UInt32(kVK_ANSI_4), "5": UInt32(kVK_ANSI_5), "6": UInt32(kVK_ANSI_6), "7": UInt32(kVK_ANSI_7),
        "8": UInt32(kVK_ANSI_8), "9": UInt32(kVK_ANSI_9),
        "[": UInt32(kVK_ANSI_LeftBracket), "]": UInt32(kVK_ANSI_RightBracket), "\\": UInt32(kVK_ANSI_Backslash),
        ".": UInt32(kVK_ANSI_Period), ",": UInt32(kVK_ANSI_Comma), "/": UInt32(kVK_ANSI_Slash),
        "-": UInt32(kVK_ANSI_Minus), "=": UInt32(kVK_ANSI_Equal), "`": UInt32(kVK_ANSI_Grave),
        "space": UInt32(kVK_Space), "return": UInt32(kVK_Return), "tab": UInt32(kVK_Tab),
        "delete": UInt32(kVK_Delete), "up": UInt32(kVK_UpArrow), "down": UInt32(kVK_DownArrow),
        "left": UInt32(kVK_LeftArrow), "right": UInt32(kVK_RightArrow),
        "f1": UInt32(kVK_F1), "f2": UInt32(kVK_F2), "f3": UInt32(kVK_F3), "f4": UInt32(kVK_F4),
        "f5": UInt32(kVK_F5), "f6": UInt32(kVK_F6), "f7": UInt32(kVK_F7), "f8": UInt32(kVK_F8),
        "f9": UInt32(kVK_F9), "f10": UInt32(kVK_F10), "f11": UInt32(kVK_F11), "f12": UInt32(kVK_F12)
    ]
}

struct CommandHotkeySpec: Identifiable {
    let id: String
    let title: String
    let category: String
    let fallback: KeyBinding
}

enum GlobalHotkeyAction: String, CaseIterable, Identifiable {
    case summonApp
    case globalSpotlight
    case globalShelf
    case toggleDesktop

    var id: String { rawValue }
    var title: String {
        switch self {
        case .summonApp: "呼出 / 隐藏 Findx"
        case .globalSpotlight: "全局呼出 Spotlight 搜索"
        case .globalShelf: "全局切换浮动暂存架"
        case .toggleDesktop: "显示 / 隐藏 Findx 桌面图标"
        }
    }
}

enum CommandHotkeyCatalog {
    static let specs: [CommandHotkeySpec] = [
        .init(id: "newTab", title: "新建标签页", category: "文件与窗口", fallback: KeyBinding(key: "t", command: true)),
        .init(id: "newWorkspace", title: "新建工作区", category: "文件与窗口", fallback: KeyBinding(key: "n", command: true)),
        .init(id: "newWindow", title: "新建窗口", category: "文件与窗口", fallback: KeyBinding(key: "n", command: true, option: true)),
        .init(id: "openFolder", title: "打开文件夹", category: "文件与窗口", fallback: KeyBinding(key: "o", command: true, shift: true)),
        .init(id: "newFolder", title: "新建文件夹", category: "文件与窗口", fallback: KeyBinding(key: "n", command: true, shift: true)),
        .init(id: "save", title: "保存", category: "文件与窗口", fallback: KeyBinding(key: "s", command: true)),
        .init(id: "closeTab", title: "关闭标签页", category: "文件与窗口", fallback: KeyBinding(key: "w", command: true)),
        .init(id: "reopenClosed", title: "恢复关闭的标签／窗格", category: "文件与窗口", fallback: KeyBinding(key: "t", command: true, shift: true)),
        .init(id: "copyOpposite", title: "复制到另一窗格", category: "文件操作", fallback: KeyBinding(key: "c", command: true, shift: true)),
        .init(id: "moveOpposite", title: "移动到另一窗格", category: "文件操作", fallback: KeyBinding(key: "m", command: true, shift: true)),
        .init(id: "duplicate", title: "制作副本", category: "文件操作", fallback: KeyBinding(key: "d", command: true)),
        .init(id: "rename", title: "批量重命名", category: "文件操作", fallback: KeyBinding(key: "r", command: true, shift: true)),
        .init(id: "stash", title: "添加到暂存架", category: "文件操作", fallback: KeyBinding(key: "j", command: true)),
        .init(id: "trash", title: "移到废纸篓", category: "文件操作", fallback: KeyBinding(key: "delete", command: true)),
        .init(id: "viewList", title: "列表视图", category: "显示与窗格", fallback: KeyBinding(key: "1", command: true)),
        .init(id: "viewIcons", title: "图标视图", category: "显示与窗格", fallback: KeyBinding(key: "2", command: true)),
        .init(id: "viewColumns", title: "分栏视图", category: "显示与窗格", fallback: KeyBinding(key: "3", command: true)),
        .init(id: "viewGallery", title: "画廊视图", category: "显示与窗格", fallback: KeyBinding(key: "4", command: true)),
        .init(id: "toggleGrouping", title: "使用／取消分组", category: "显示与窗格", fallback: KeyBinding(key: "0", command: true, control: true)),
        .init(id: "displayOptions", title: "显示选项", category: "显示与窗格", fallback: KeyBinding(key: "j", command: true, shift: true)),
        .init(id: "toggleSidebar", title: "显示／隐藏边栏", category: "显示与窗格", fallback: KeyBinding(key: "s", command: true, option: true)),
        .init(id: "toggleInspector", title: "显示／隐藏预览", category: "显示与窗格", fallback: KeyBinding(key: "p", command: true, option: true)),
        .init(id: "toggleShelf", title: "显示／隐藏暂存架", category: "显示与窗格", fallback: KeyBinding(key: "j", command: true, option: true)),
        .init(id: "toggleHidden", title: "显示／隐藏隐藏项目", category: "显示与窗格", fallback: KeyBinding(key: ".", command: true, shift: true)),
        .init(id: "floatingShelf", title: "显示／隐藏浮动暂存架", category: "显示与窗格", fallback: KeyBinding(key: "j", command: true, control: true)),
        .init(id: "refresh", title: "刷新", category: "显示与窗格", fallback: KeyBinding(key: "r", command: true)),
        .init(id: "splitHorizontal", title: "左右拆分窗格", category: "显示与窗格", fallback: KeyBinding(key: "\\", command: true)),
        .init(id: "splitVertical", title: "上下拆分窗格", category: "显示与窗格", fallback: KeyBinding(key: "\\", command: true, shift: true)),
        .init(id: "nextTab", title: "下一个标签", category: "显示与窗格", fallback: KeyBinding(key: "tab", control: true)),
        .init(id: "prevTab", title: "上一个标签", category: "显示与窗格", fallback: KeyBinding(key: "tab", shift: true, control: true)),
        .init(id: "back", title: "返回", category: "前往与工具", fallback: KeyBinding(key: "[", command: true)),
        .init(id: "forward", title: "前进", category: "前往与工具", fallback: KeyBinding(key: "]", command: true)),
        .init(id: "parentFolder", title: "上层文件夹", category: "前往与工具", fallback: KeyBinding(key: "up", command: true)),
        .init(id: "goToFolder", title: "前往文件夹", category: "前往与工具", fallback: KeyBinding(key: "l", command: true)),
        .init(id: "homeFolder", title: "主目录", category: "前往与工具", fallback: KeyBinding(key: "h", command: true, shift: true)),
        .init(id: "servers", title: "连接服务器", category: "前往与工具", fallback: KeyBinding(key: "k", command: true)),
        .init(id: "find", title: "过滤查找", category: "前往与工具", fallback: KeyBinding(key: "f", command: true)),
        .init(id: "spotlight", title: "Spotlight 搜索", category: "前往与工具", fallback: KeyBinding(key: "f", command: true, option: true)),
        .init(id: "terminal", title: "在终端打开", category: "前往与工具", fallback: KeyBinding(key: "t", command: true, option: true))
    ]

    static let byID: [String: CommandHotkeySpec] = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0) })

    static func defaultBinding(for id: String) -> KeyBinding? { byID[id]?.fallback }

    static func conflicts(in preferences: Preferences) -> [KeyBinding: [String]] {
        var buckets: [KeyBinding: [String]] = [:]
        for spec in specs {
            if let binding = preferences.binding(for: spec.id) {
                buckets[binding, default: []].append(spec.id)
            }
        }
        return buckets.filter { $0.value.count > 1 }
    }
}

extension Preferences {
    func binding(for id: String) -> KeyBinding? {
        if let explicit = keyBindings?[id] { return explicit }
        if let legacy = shortcuts[id]?.first, let fallback = CommandHotkeyCatalog.defaultBinding(for: id) {
            var copy = fallback
            copy.key = String(legacy).lowercased()
            return copy
        }
        return CommandHotkeyCatalog.defaultBinding(for: id)
    }

    mutating func setBinding(_ binding: KeyBinding?, for id: String) {
        var map = keyBindings ?? [:]
        if let binding {
            map[id] = binding
            if ["rename", "stash", "floatingShelf", "terminal"].contains(id), binding.key.count == 1 {
                shortcuts[id] = binding.key
            }
        } else {
            map.removeValue(forKey: id)
            shortcuts.removeValue(forKey: id)
        }
        keyBindings = map
    }

    func globalHotkey(for action: GlobalHotkeyAction) -> KeyBinding? {
        globalHotkeys?[action.rawValue]
    }

    mutating func setGlobalHotkey(_ binding: KeyBinding?, for action: GlobalHotkeyAction) {
        var map = globalHotkeys ?? [:]
        if let binding { map[action.rawValue] = binding }
        else { map.removeValue(forKey: action.rawValue) }
        globalHotkeys = map
    }
}

@MainActor final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()
    private static let signature: OSType = 0x464E4458 // 'FNDX'
    private var handlerRef: EventHandlerRef?
    private var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: GlobalHotkeyAction] = [:]
    var handler: ((GlobalHotkeyAction) -> Void)?

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotkeyID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotkeyID
            )
            guard err == noErr, hotkeyID.signature == GlobalHotkeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hotkeyID.id
            Task { @MainActor in manager.trigger(id: id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    private func trigger(id: UInt32) {
        guard let action = idToAction[id] else { return }
        handler?(action)
    }

    func apply(preferences: Preferences) {
        unregisterAll()
        for (index, action) in GlobalHotkeyAction.allCases.enumerated() {
            guard let binding = preferences.globalHotkey(for: action),
                  let keyCode = binding.carbonKeyCode else { continue }
            let numericID = UInt32(index + 1)
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: numericID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(keyCode, binding.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registeredRefs[numericID] = ref
                idToAction[numericID] = action
            }
        }
    }

    func unregisterAll() {
        for ref in registeredRefs.values {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        idToAction.removeAll()
    }

    var activeActions: [GlobalHotkeyAction] {
        Array(idToAction.values)
    }
}

struct ShortcutRecorderButton: View {
    let binding: KeyBinding?
    var placeholder: String = "点击录制"
    let onChange: (KeyBinding?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recording { stop() } else { start() }
            } label: {
                Text(recording ? "按下快捷键…" : (binding?.displayString ?? placeholder))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minWidth: 88)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(recording ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain)
            if binding != nil {
                Button { stop(); onChange(nil) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("清除快捷键")
            }
        }.onDisappear { stop() }
    }

    private func start() {
        stop()
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape {
                stop()
                return nil
            }
            if let captured = KeyBinding(event: event) {
                stop()
                onChange(captured)
                return nil
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
