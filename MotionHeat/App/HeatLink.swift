import Foundation
import CoreBluetooth

enum LinkState: Equatable { case bluetoothOff, notAllowed, searching, connecting, connected }

/// Finds the MotionHeat board by its Bluetooth service, listens to its heat frames and reconnects by itself.
final class HeatLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onState: ((LinkState) -> Void)?
    var onFrame: ((HeatFrame, Double) -> Void)?

    private let service = CBUUID(string: "4D480001-5C5E-4B0A-9B7E-6D6F74696F6E")
    private let heat = CBUUID(string: "4D480002-5C5E-4B0A-9B7E-6D6F74696F6E")
    private var central: CBCentralManager?
    private var board: CBPeripheral?

    func start() { if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { look() } }

    private func look() {
        guard let c = central, c.state == .poweredOn else { return }
        if let b = board, b.state == .connected || b.state == .connecting { return }
        if let b = c.retrieveConnectedPeripherals(withServices: [service]).first { connect(b); return }
        c.scanForPeripherals(withServices: [service]); onState?(.searching)
    }
    private func connect(_ p: CBPeripheral) {
        board = p; p.delegate = self; central?.stopScan(); central?.connect(p); onState?(.connecting)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: look()
        case .unauthorized: onState?(.notAllowed)
        case .poweredOff, .unsupported: onState?(.bluetoothOff)
        default: break
        }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) { connect(p) }
    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { p.discoverServices([service]) }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { board = nil; look() }
    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) { board = nil; look() }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == service }) else { central?.cancelPeripheralConnection(p); return }
        p.discoverCharacteristics([heat], for: s)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let c = s.characteristics?.first(where: { $0.uuid == heat }) else { return }
        p.setNotifyValue(true, for: c); onState?(.connected)
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let d = c.value, let f = HeatFrame.decode(d) else { return }
        onFrame?(f, ProcessInfo.processInfo.systemUptime)
    }
}
