// ChargePeek: battery levels for Logitech and Bluetooth peripherals in the macOS menu bar.
// Copyright (C) 2026 Warpgate LLC
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import IOKit.hid
import os

private let log = Logger(subsystem: "com.warp-gate.chargepeek", category: "hidpp")

private func hex(_ b: [UInt8]) -> String {
    b.prefix(8).map { String(format: "%02x", $0) }.joined(separator: " ")
}

enum DeviceKind: Int { case mouse = 0, keyboard = 1, other = 2 }

struct DeviceStatus {
    var name: String
    var kind: DeviceKind
    var percent: Int?
    var estimated = false          // percent derived from voltage
    var level: String? = nil       // coarse level: full / good / low / critical
    var charging = false
    var full = false
    var pluggedIn = false
    var via: String
    var updated = Date()
    var stale = false              // did not answer on the latest poll
    var systemName: String? = nil  // IOKit product name, to match the same device seen over Bluetooth
}

/// Reads battery status from Logitech HID++ 2.0 devices through IOKit.
/// Call `readAll` from a background thread: it spins that thread's run loop.
final class HIDPPReader {
    private enum Reply { case ok([UInt8]), err(UInt8) }
    private var pending: (idx: UInt8, feat: UInt8, fnsw: UInt8)?
    private var reply: Reply?
    private var longReports = false
    private var device: IOHIDDevice?
    private let swID: UInt8 = 0x0B

    private static let inputCallback: IOHIDReportCallback = { ctx, _, _, _, _, report, length in
        guard let ctx else { return }
        let me = Unmanaged<HIDPPReader>.fromOpaque(ctx).takeUnretainedValue()
        me.handle(Array(UnsafeBufferPointer(start: report, count: length)))
    }

    private func handle(_ b: [UInt8]) {
        guard b.count >= 5, b[0] == 0x10 || b[0] == 0x11, let p = pending, b[1] == p.idx else { return }
        if b[2] == p.feat && b[3] == p.fnsw {
            reply = .ok(Array(b[4...]))
        } else if (b[2] == 0xFF || b[2] == 0x8F) && b[3] == p.feat && b[4] == p.fnsw {
            reply = .err(b.count > 5 ? b[5] : 0)
        }
    }

    private func request(_ idx: UInt8, _ feat: UInt8, _ fn: UInt8, _ params: [UInt8] = [],
                         timeout: TimeInterval = 1.5) -> Reply? {
        guard let device else { return nil }
        let fnsw = (fn << 4) | swID
        var msg: [UInt8] = [longReports ? 0x11 : 0x10, idx, feat, fnsw] + params
        msg += Array(repeating: 0, count: max(0, (longReports ? 20 : 7) - msg.count))
        pending = (idx, feat, fnsw); reply = nil
        defer { pending = nil }
        guard IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(msg[0]), msg, msg.count)
                == kIOReturnSuccess else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while reply == nil && Date() < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.05, true)
        }
        return reply
    }

    private func featureIndex(_ idx: UInt8, _ id: UInt16) -> UInt8? {
        if case .ok(let r)? = request(idx, 0x00, 0, [UInt8(id >> 8), UInt8(id & 0xFF)]), r[0] != 0 {
            return r[0]
        }
        return nil
    }

    private func deviceName(_ idx: UInt8) -> String? {
        guard let f = featureIndex(idx, 0x0005), case .ok(let c)? = request(idx, f, 0) else { return nil }
        let len = Int(c[0]); var name = [UInt8]()
        while name.count < len {
            guard case .ok(let chunk)? = request(idx, f, 1, [UInt8(name.count)]) else { break }
            let part = chunk.prefix(len - name.count)
            if part.isEmpty { break }
            name += part
        }
        return String(bytes: name.filter { $0 != 0 }, encoding: .utf8)
    }

    private func deviceKind(_ idx: UInt8) -> DeviceKind {
        guard let f = featureIndex(idx, 0x0005), case .ok(let r)? = request(idx, f, 2) else { return .other }
        switch r[0] {
        case 0, 2: return .keyboard          // keyboard, numpad
        case 3, 4, 5: return .mouse          // mouse, trackpad, trackball
        default: return .other
        }
    }

    /// Rough state of charge for a single Li-ion cell from its voltage, interpolated
    /// along a typical resting-voltage curve. Readings under load come out a bit low.
    private func percent(millivolts mv: Int) -> Int {
        let t = [(4200, 100), (4100, 90), (4000, 80), (3920, 70), (3860, 60), (3820, 50),
                 (3790, 40), (3760, 30), (3730, 20), (3690, 10), (3610, 5), (3300, 0)]
        if mv >= t[0].0 { return 100 }
        for i in 1..<t.count where mv >= t[i].0 {
            let (v1, p1) = t[i - 1], (v0, p0) = t[i]
            return p0 + (p1 - p0) * (mv - v0) / (v1 - v0)
        }
        return 0
    }

    private func status(_ idx: UInt8, via: String) -> DeviceStatus? {
        var st = DeviceStatus(name: deviceName(idx) ?? "Logitech device", kind: deviceKind(idx),
                              percent: nil, via: via)
        if let f = featureIndex(idx, 0x1004) {                       // UNIFIED_BATTERY
            guard case .ok(let s)? = request(idx, f, 1) else { return nil }
            var socSupported = true
            if case .ok(let cap)? = request(idx, f, 0) { socSupported = cap[1] & 0x02 != 0 }
            log.notice("\(st.name, privacy: .public): 0x1004 status \(hex(s), privacy: .public) socSupported=\(socSupported)")
            st.percent = socSupported ? Int(s[0]) : nil
            st.level = [(0x08, "full"), (0x04, "good"), (0x02, "low"), (0x01, "critical")]
                .first { Int(s[1]) & $0.0 != 0 }?.1
            st.charging = s[2] == 1 || s[2] == 2
            st.full = s[2] == 3
            st.pluggedIn = s[3] != 0
            return st
        }
        if let f = featureIndex(idx, 0x1001) {                       // BATTERY_VOLTAGE
            guard case .ok(let r)? = request(idx, f, 0) else { return nil }
            log.notice("\(st.name, privacy: .public): 0x1001 voltage \(hex(r), privacy: .public)")
            st.percent = percent(millivolts: Int(r[0]) << 8 | Int(r[1]))
            st.estimated = true
            if r[2] & 0x80 != 0 {
                st.pluggedIn = true
                st.charging = r[2] & 0x07 == 0
                st.full = r[2] & 0x07 == 1
            }
            return st
        }
        if let f = featureIndex(idx, 0x1000) {                       // BATTERY_STATUS
            guard case .ok(let r)? = request(idx, f, 0) else { return nil }
            log.notice("\(st.name, privacy: .public): 0x1000 status \(hex(r), privacy: .public)")
            st.percent = r[0] == 0 ? nil : Int(r[0])     // 0 = unknown (e.g. while charging)
            st.charging = [1, 2, 4].contains(r[2])
            st.full = r[2] == 3
            st.pluggedIn = st.charging || st.full
            return st
        }
        return nil
    }

    /// Bluetooth HID++ shares an IOHIDDevice with the keyboard or mouse itself, so opening
    /// it needs Input Monitoring: only pass `includeBluetooth` when that is already granted.
    func readAll(includeBluetooth: Bool) -> [DeviceStatus] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(mgr, [
            [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF00],   // USB
            [kIOHIDVendorIDKey: 0x046D, kIOHIDDeviceUsagePageKey: 0xFF43],   // Bluetooth LE
        ] as CFArray)
        let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
        var results: [DeviceStatus] = []
        let ctx = Unmanaged.passUnretained(self).toOpaque()

        for dev in devices {
            let transport = IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String ?? ""
            let product = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? ""
            let isBluetooth = transport == "Bluetooth Low Energy" || transport == "Bluetooth"
            guard transport == "USB" || (isBluetooth && includeBluetooth) else { continue }
            guard IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }

            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
            IOHIDDeviceRegisterInputReportCallback(dev, buf, 64, Self.inputCallback, ctx)
            IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            device = dev
            longReports = isBluetooth

            // 0xFF addresses a directly connected device; 1...6 are receiver slots.
            let indices: [UInt8] = isBluetooth ? [0xFF] : [0xFF, 1, 2, 3, 4, 5, 6]
            for idx in indices {
                if idx == 0xFF && product.contains("Receiver") { continue }
                guard case .ok? = request(idx, 0x00, 1, timeout: 0.4) else { continue }   // ping
                let via = isBluetooth ? "Bluetooth" : (idx == 0xFF ? "USB" : "receiver")
                if var st = status(idx, via: via) {
                    st.systemName = product
                    results.append(st)
                }
            }

            device = nil
            IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
            buf.deallocate()
        }
        return results
    }
}
