// ChargePeek: battery levels for Logitech and Bluetooth peripherals in the macOS menu bar.
// Copyright (C) 2026 Warpgate LLC
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import IOKit.hid
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let ble = BLEBatteryReader()
    private let hidQueue = DispatchQueue(label: "chargepeek.hidpp")
    private var hidDevices: [String: DeviceStatus] = [:]     // by name; keeps the last known reading
    private var lastRefresh: Date?
    private var refreshing = false
    private var timer: Timer?
    private let timeFormat: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f
    }()

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.imagePosition = .imageOnly
        ble.onUpdate = { [weak self] in self?.render() }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refresh() }
        }
        render()
        refresh()
    }

    // MARK: Data

    @objc private func refresh() {
        ble.refresh()
        guard !refreshing else { return }
        refreshing = true
        let includeBluetooth = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        hidQueue.async { [weak self] in
            let found = HIDPPReader().readAll(includeBluetooth: includeBluetooth)
            DispatchQueue.main.async {
                guard let self else { return }
                for key in self.hidDevices.keys { self.hidDevices[key]?.stale = true }
                for d in found { self.hidDevices[d.name] = d }
                self.lastRefresh = Date()
                self.refreshing = false
                self.render()
            }
        }
    }

    private var devices: [DeviceStatus] {
        var list = Array(hidDevices.values)
        // HID++ may report charging state without a level; fill the level from the battery service.
        for i in list.indices where list[i].percent == nil {
            if let r = ble.readings.values.first(where: { $0.name == list[i].name || $0.name == list[i].systemName }) {
                list[i].percent = r.percent
                list[i].estimated = true
            }
        }
        // Skip Bluetooth battery-service readings for devices HID++ already reports on.
        for r in ble.readings.values where !list.contains(where: { $0.name == r.name || $0.systemName == r.name }) {
            list.append(DeviceStatus(name: r.name, kind: Self.bluetoothKind(named: r.name),
                                     percent: r.percent, estimated: true,
                                     via: "Bluetooth battery service", updated: r.updated))
        }
        return list.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
    }

    /// Classifies a Bluetooth device by the HID usages it declares across all of its
    /// interfaces (reading properties needs no permission). Keyboards often also
    /// declare a pointer collection, so keyboard wins.
    static func bluetoothKind(named name: String) -> DeviceKind {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, [kIOHIDProductKey: name] as CFDictionary)
        var usages = Set<Int>()
        for dev in (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? [] {
            let pairs = IOHIDDeviceGetProperty(dev, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
            for pair in pairs where pair[kIOHIDDeviceUsagePageKey] == 1 {
                if let u = pair[kIOHIDDeviceUsageKey] { usages.insert(u) }
            }
        }
        if usages.contains(6) || usages.contains(7) { return .keyboard }
        if usages.contains(2) { return .mouse }
        return .other
    }

    // MARK: Menu bar

    private func symbol(_ name: String, size: CGFloat = 13) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }

    private func icon(for kind: DeviceKind) -> NSImage? {
        switch kind {
        case .mouse: return symbol("computermouse")
        case .keyboard: return symbol("keyboard")
        case .other: return symbol("dot.radiowaves.left.and.right")
        }
    }

    private func shortText(_ d: DeviceStatus) -> String {
        if let p = d.percent { return "\(p)%" }
        return d.level ?? "?"
    }

    private func render() {
        let list = devices
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        struct Piece { var image: NSImage?; var text: String; var bolt: Bool; var alpha: CGFloat }
        let pieces = list.isEmpty
            ? [Piece(image: symbol("battery.0"), text: "", bolt: false, alpha: 1)]
            : list.map { Piece(image: icon(for: $0.kind), text: shortText($0),
                               bolt: $0.charging, alpha: $0.stale ? 0.45 : 1) }
        let bolt = symbol("bolt.fill", size: 9)
        let height: CGFloat = 18, gap: CGFloat = 3, spacing: CGFloat = 9

        func width(_ p: Piece) -> CGFloat {
            var w = p.image?.size.width ?? 0
            if !p.text.isEmpty { w += gap + (p.text as NSString).size(withAttributes: attrs).width }
            if p.bolt, let b = bolt { w += 1 + b.size.width }
            return ceil(w)
        }
        let total = pieces.map(width).reduce(0, +) + spacing * CGFloat(max(0, pieces.count - 1))

        let image = NSImage(size: NSSize(width: max(total, 1), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for p in pieces {
                if let img = p.image {
                    img.draw(in: NSRect(x: x, y: (height - img.size.height) / 2,
                                        width: img.size.width, height: img.size.height),
                             from: .zero, operation: .sourceOver, fraction: p.alpha)
                    x += img.size.width
                }
                if !p.text.isEmpty {
                    x += gap
                    let s = p.text as NSString, size = s.size(withAttributes: attrs)
                    var a = attrs
                    a[.foregroundColor] = NSColor.black.withAlphaComponent(p.alpha)
                    s.draw(at: NSPoint(x: x, y: (height - size.height) / 2), withAttributes: a)
                    x += size.width
                }
                if p.bolt, let b = bolt {
                    x += 1
                    b.draw(in: NSRect(x: x, y: (height - b.size.height) / 2,
                                      width: b.size.width, height: b.size.height),
                           from: .zero, operation: .sourceOver, fraction: p.alpha)
                    x += b.size.width
                }
                x += spacing
            }
            return true
        }
        image.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = list.map { "\($0.name): \(detailText($0))" }.joined(separator: "\n")
    }

    private func detailText(_ d: DeviceStatus) -> String {
        var parts: [String] = []
        if let p = d.percent { parts.append(d.estimated ? "about \(p)%" : "\(p)%") }
        else if let l = d.level { parts.append(l) }
        if d.full { parts.append("fully charged") }
        else if d.charging { parts.append("charging") }
        else if d.pluggedIn { parts.append("plugged in") }
        if d.stale { parts.append("not responding, last seen \(timeFormat.string(from: d.updated))") }
        return parts.joined(separator: ", ")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let list = devices
        if list.isEmpty {
            menu.addItem(NSMenuItem(title: "No devices found", action: nil, keyEquivalent: ""))
        }
        for d in list {
            let item = NSMenuItem(title: "\(d.name): \(detailText(d))", action: nil, keyEquivalent: "")
            item.image = icon(for: d.kind)
            item.toolTip = "Read over \(d.via)"
            menu.addItem(item)
        }
        if list.contains(where: { $0.via == "Bluetooth battery service" })
            && IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Get Exact Keyboard Battery (needs Input Monitoring)…",
                                  action: #selector(requestInputMonitoring), keyEquivalent: "")
            item.target = self
            item.toolTip = "The Bluetooth battery service can be inaccurate. Logitech's own protocol "
                + "is exact and includes charging state, but macOS gates it behind Input Monitoring."
            menu.addItem(item)
        }
        if ble.authorization == .denied || ble.authorization == .restricted {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Allow Bluetooth access to see keyboard battery…",
                                  action: #selector(openBluetoothSettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if let t = lastRefresh {
            menu.addItem(NSMenuItem(title: "Updated \(timeFormat.string(from: t))", action: nil, keyEquivalent: ""))
        }
        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit ChargePeek", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            NSLog("ChargePeek: login item change failed: \(error)")
            NSSound.beep()
        }
    }

    @objc private func requestInputMonitoring() {
        // Prompts only the first time; after a denial macOS just returns false.
        if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            refresh()
        } else {
            NSWorkspace.shared.open(URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
        }
    }

    @objc private func openBluetoothSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
    }
}

// `ChargePeek --list` prints what HID++ finds (USB/receiver only, so no permission prompts).
if CommandLine.arguments.contains("--list") {
    for d in HIDPPReader().readAll(includeBluetooth: false) {
        print("\(d.name) [\(d.kind), via \(d.via)]: percent=\(d.percent.map(String.init) ?? "-") "
              + "level=\(d.level ?? "-") charging=\(d.charging) full=\(d.full) pluggedIn=\(d.pluggedIn)")
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
