import Cocoa
import ApplicationServices
import ServiceManagement

// Hold hotkey + move mouse = move window under cursor. Hotkey + Shift = resize (right/bottom edges).
let mods: [(String, CGEventFlags)] = [("Control", .maskControl), ("Option", .maskAlternate),
                                      ("Command", .maskCommand), ("Fn", .maskSecondaryFn)]
let relevant: UInt64 = CGEventFlags([.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]).rawValue
let shift = CGEventFlags.maskShift.rawValue
let defaultMask = CGEventFlags([.maskControl, .maskCommand]).rawValue

var hotkeyMask: UInt64 = (UserDefaults.standard.object(forKey: "hotkey") as? NSNumber)?.uint64Value ?? defaultMask
var tap: CFMachPort?

enum Mode { case none, move, resize }
var mode = Mode.none
var win: AXUIElement?
var pos = CGPoint.zero, size = CGSize.zero, last = CGPoint.zero

// Window writes happen off the event-tap thread so the mouse never stalls on a slow app.
let lock = NSLock()
var pending: (AXUIElement, CGPoint, CGSize?)?
let axQueue = DispatchQueue(label: "ax", qos: .userInteractive)

func axVal<T>(_ w: AXUIElement, _ a: String, _ t: AXValueType, _ zero: T) -> T {
    var v: CFTypeRef?, r = zero
    if AXUIElementCopyAttributeValue(w, a as CFString, &v) == .success { _ = withUnsafeMutablePointer(to: &r) { AXValueGetValue(v as! AXValue, t, $0) } }
    return r
}

func topWindowAt(_ p: CGPoint) -> AXUIElement? {
    let me = ProcessInfo.processInfo.processIdentifier
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    for d in list {
        guard d[kCGWindowLayer as String] as? Int == 0,
              (d[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let pid = d[kCGWindowOwnerPID as String] as? Int32, pid != me,
              let b = d[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
        var ws: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &ws) == .success,
              let wins = ws as? [AXUIElement] else { return nil }
        // pick the AX window whose frame best matches the server's frame
        return wins.min { a, b in
            func off(_ w: AXUIElement) -> CGFloat {
                let q = axVal(w, kAXPositionAttribute, .cgPoint, CGPoint.zero), z = axVal(w, kAXSizeAttribute, .cgSize, CGSize.zero)
                return abs(q.x - r.minX) + abs(q.y - r.minY) + abs(z.width - r.width) + abs(z.height - r.height)
            }
            return off(a) < off(b)
        }
    }
    return nil
}

func raise(_ w: AXUIElement) {
    AXUIElementPerformAction(w, kAXRaiseAction as CFString)
    var pid: pid_t = 0
    AXUIElementGetPid(w, &pid)
    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
}

func windowAt(_ p: CGPoint) -> AXUIElement? {
    var el: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success,
          var e = el else { return nil }
    for _ in 0..<12 {
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
        if role as? String == kAXWindowRole { return e }
        var parent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success else { return nil }
        e = parent as! AXUIElement
    }
    return nil
}

func focusedWindow() -> AXUIElement? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    var w: CFTypeRef?
    guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                        kAXFocusedWindowAttribute as CFString, &w) == .success else { return nil }
    return (w as! AXUIElement)
}

func push(_ w: AXUIElement, _ p: CGPoint, _ s: CGSize?) {
    lock.lock(); pending = (w, p, s); lock.unlock()
    axQueue.async {
        lock.lock(); let job = pending; pending = nil; lock.unlock()
        guard let (w, p, s) = job else { return }   // already applied by an earlier (coalesced) block
        if var s = s {
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
        } else {
            var p = p
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        }
    }
}

func handle(_ type: CGEventType, _ e: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
        return
    }
    let f = e.flags.rawValue & relevant
    let want: Mode = hotkeyMask == 0 ? .none : f == hotkeyMask ? .move : f == hotkeyMask | shift ? .resize : .none
    let loc = e.location
    if want != mode {
        mode = want; win = nil; last = loc
        if want != .none, let w = topWindowAt(loc) ?? windowAt(loc) ?? focusedWindow() {
            win = w
            raise(w)
            pos = axVal(w, kAXPositionAttribute, .cgPoint, CGPoint.zero)
            size = axVal(w, kAXSizeAttribute, .cgSize, CGSize.zero)
        }
    }
    guard type == .mouseMoved, let w = win else { return }
    let dx = loc.x - last.x, dy = loc.y - last.y
    last = loc
    if mode == .move {
        pos.x += dx; pos.y += dy
        push(w, pos, nil)
    } else {
        let ax = abs(dx), ay = abs(dy)
        if ay >= ax * 0.4 { size.height = max(100, size.height + dy) }  // not purely horizontal
        if ax >= ay * 0.4 { size.width = max(100, size.width + dx) }    // not purely vertical
        push(w, pos, size)
    }
}

func startTap() {
    let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue | 1 << CGEventType.flagsChanged.rawValue)
    guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                    eventsOfInterest: mask, callback: { _, type, e, _ in
        handle(type, e); return Unmanaged.passUnretained(e)
    }, userInfo: nil) else { return }
    tap = t
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
}

final class MenuController: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    func name(_ m: UInt64) -> String {
        let s = mods.filter { m & $0.1.rawValue != 0 }.map { $0.0 }.joined(separator: "+")
        return s.isEmpty ? "(none)" : s
    }
    func rebuild() {
        let img = Bundle.main.image(forResource: "move-button")
        img?.size = NSSize(width: 18, height: 18)
        item.button?.image = img
        let m = NSMenu()
        if tap == nil {
            let w = NSMenuItem(title: "⚠️ Accessibility permission needed – click to open", action: #selector(openPrivacy), keyEquivalent: "")
            w.target = self; m.addItem(w); m.addItem(.separator())
        }
        m.addItem(withTitle: "Move: hold \(name(hotkeyMask)) + move mouse", action: nil, keyEquivalent: "")
        m.addItem(withTitle: "Resize: add Shift, move mouse", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Hotkey modifiers", action: nil, keyEquivalent: "")
        for (n, f) in mods {
            let i = NSMenuItem(title: n, action: #selector(toggle(_:)), keyEquivalent: "")
            i.target = self; i.tag = Int(f.rawValue)
            i.state = hotkeyMask & f.rawValue != 0 ? .on : .off
            i.indentationLevel = 1
            m.addItem(i)
        }
        m.addItem(.separator())
        let l = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        l.target = self; l.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(l)
        m.addItem(.separator())
        m.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = m
    }
    @objc func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func toggleLogin() {
        let a = SMAppService.mainApp
        do { if a.status == .enabled { try a.unregister() } else { try a.register() } } catch { NSSound.beep() }
        rebuild()
    }
    @objc func toggle(_ s: NSMenuItem) {
        let n = hotkeyMask ^ UInt64(s.tag)
        guard n != 0 else { return NSSound.beep() }
        hotkeyMask = n
        UserDefaults.standard.set(NSNumber(value: n), forKey: "hotkey")
        rebuild()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let menu = MenuController()
menu.rebuild()
if !AXIsProcessTrusted() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) }
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
    if tap == nil, AXIsProcessTrusted() { startTap(); menu.rebuild() }
    if tap != nil { t.invalidate() }
}
app.run()
