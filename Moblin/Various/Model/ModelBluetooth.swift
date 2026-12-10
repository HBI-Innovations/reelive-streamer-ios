import CoreBluetooth

let bluetoothNotAllowedMessage = "⚠️ REELIVE darf Bluetooth nicht verwenden"

extension Model: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_: CBCentralManager) {
        bluetoothAllowed = CBCentralManager.authorization == .allowedAlways
    }
}
