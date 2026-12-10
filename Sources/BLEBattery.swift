// ChargePeek: battery levels for Logitech and Bluetooth peripherals in the macOS menu bar.
// Copyright (C) 2026 Warpgate LLC
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreBluetooth
import Foundation
import os

private let log = Logger(subsystem: "com.warp-gate.chargepeek", category: "ble")

/// Reads the standard GATT Battery Service (0x180F) from Bluetooth LE devices the
/// system is already connected to, such as an MX Keys. Runs on the main queue.
final class BLEBatteryReader: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Reading { var name: String; var percent: Int; var updated: Date }

    private let batteryService = CBUUID(string: "180F")
    private let batteryLevel = CBUUID(string: "2A19")
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private(set) var readings: [UUID: Reading] = [:]
    var onUpdate: (() -> Void)?

    var authorization: CBManagerAuthorization { CBManager.authorization }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func refresh() {
        guard central.state == .poweredOn else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [batteryService])
        let ids = Set(connected.map(\.identifier))
        readings = readings.filter { ids.contains($0.key) }          // drop disconnected devices
        for p in connected {
            if peripherals[p.identifier] == nil {
                peripherals[p.identifier] = p
                p.delegate = self
            }
            if p.state == .connected, let c = levelCharacteristic(p) {
                p.readValue(for: c)
            } else if p.state == .disconnected {
                central.connect(p)
            } else if p.state == .connected {
                p.discoverServices([batteryService])
            }
        }
        onUpdate?()
    }

    private func levelCharacteristic(_ p: CBPeripheral) -> CBCharacteristic? {
        p.services?.first { $0.uuid == batteryService }?
            .characteristics?.first { $0.uuid == batteryLevel }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { refresh() } else { onUpdate?() }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([batteryService])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        readings[p.identifier] = nil
        onUpdate?()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        log.notice("\(p.name ?? "?", privacy: .public): services \((p.services ?? []).map(\.uuid.uuidString), privacy: .public)")
        for s in p.services ?? [] where s.uuid == batteryService {
            p.discoverCharacteristics([batteryLevel], for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] where c.uuid == batteryLevel {
            p.readValue(for: c)
            if c.properties.contains(.notify) { p.setNotifyValue(true, for: c) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        log.notice("\(p.name ?? "?", privacy: .public): \(c.service?.uuid.uuidString ?? "?", privacy: .public)/\(c.uuid.uuidString, privacy: .public) = \(c.value.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") } ?? "nil", privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        guard c.uuid == batteryLevel, let v = c.value?.first else { return }
        readings[p.identifier] = Reading(name: p.name ?? "Bluetooth device", percent: Int(v), updated: Date())
        onUpdate?()
    }
}
