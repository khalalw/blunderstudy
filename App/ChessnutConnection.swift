import CoreBluetooth
import Foundation
import Observation
import TrainerCore

/// One user-initiated BLE session. The owner handles perspective and decides
/// when a physical placement is stable enough to use on the visible board.
@MainActor @Observable
final class ChessnutConnection: NSObject {
    enum State: Equatable {
        case idle, searching, choosing, connecting, connected, failed(String)
    }

    struct Device: Identifiable {
        let id: UUID
        let name: String
    }

    private(set) var state: State = .idle
    private(set) var devices: [Device] = []
    private(set) var placement: ChessnutPlacement?
    private(set) var revision = UUID()
    private let sparring: Bool
    var sound = ChessnutSound()
    var checkAlertsEnabled: Bool { state == .connected && sound.state == .enabled }
    // A single notification can contain a copied reply and the next move.
    // Deliver both at receipt time, before SwiftUI coalesces view updates.
    @ObservationIgnored var immediateInput: ((ChessnutPlacement?, Duration) -> Void)?

    // https://github.com/chessnutech/Chessnut_eBoards
    private static let positions = CBUUID(string: "1b7e8261-2877-41c3-b46e-cf057c562023")
    private static let reports = CBUUID(string: "1b7e8262-2877-41c3-b46e-cf057c562023")
    private static let operations = CBUUID(string: "1b7e8271-2877-41c3-b46e-cf057c562023")
    private static let commands = CBUUID(string: "1b7e8272-2877-41c3-b46e-cf057c562023")
    private static let services = [positions, operations]

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var candidates: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var board: CBPeripheral?
    @ObservationIgnored private var selectedName: String?
    @ObservationIgnored private var input: CBCharacteristic?
    @ObservationIgnored private var output: CBCharacteristic?
    @ObservationIgnored private var decoder = ChessnutDecoder()
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var pending: Data?
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var lit: Set<Int>?

    init(sparring: Bool = false) {
        self.sparring = sparring
        super.init()
    }

    func connect() {
        guard central == nil else { return }
        // An unbundled SwiftPM executable has no Bluetooth privacy declaration.
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else {
            state = .failed("Open the Blunderstudy app built with run-mac.sh to use Bluetooth.")
            return
        }
        state = .searching
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func choose(_ id: UUID) {
        guard state == .choosing, let central, let peripheral = candidates[id] else { return }
        selectedName = devices.first(where: { $0.id == id })?.name
        board = peripheral
        candidates.removeAll()
        devices.removeAll()
        state = .connecting
        central.connect(peripheral)
        after(.seconds(15)) { connection in
            connection.finish(.failed("No position received. Check the board and close other Chessnut apps."))
        }
    }

    func disconnect() {
        finish(.idle)
    }

    func testBuzzer() {
        guard state == .connected else { return }
        sound.test(write: writeBeep)
    }

    /// Call once at a committed checking move, never when syncing a placement.
    func alertCheck() {
        if checkAlertsEnabled { _ = writeBeep() }
    }

    // Don't enter the startup/LED queue. An old beep delivered on a later
    // move would be misleading, so discard it if the transport is busy.
    private func writeBeep() -> Bool {
        guard state == .connected, pending == nil, !writing,
              let board, board.state == .connected, let output,
              output.properties.contains(.writeWithoutResponse),
              board.canSendWriteWithoutResponse else { return false }
        board.writeValue(ChessnutProtocol.beep, for: output, type: .withoutResponse)
        return true
    }

    func lights(_ squares: Set<Int>) {
        guard state == .connected, lit != squares else { return }
        lit = squares
        // If Bluetooth is busy, only the most recent LED pattern matters.
        pending = ChessnutProtocol.lights(squares)
        flush()
    }

    private func flush() {
        guard let board, board.state == .connected, let output, let pending, !writing else { return }
        let type: CBCharacteristicWriteType = output.properties.contains(.write) ? .withResponse : .withoutResponse
        guard type == .withResponse || board.canSendWriteWithoutResponse else { return }
        self.pending = nil
        writing = type == .withResponse
        board.writeValue(pending, for: output, type: type)
    }

    private func after(_ delay: Duration, _ action: @escaping @MainActor (ChessnutConnection) -> Void) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    private func finish(_ result: State) {
        sound = ChessnutSound()
        selectedName = nil
        if state != .idle { immediateInput?(nil, SparringClock.now) }
        timeout?.cancel()
        timeout = nil
        central?.delegate = nil
        board?.delegate = nil
        if let central, central.state == .poweredOn {
            if central.isScanning { central.stopScan() }
            if let board {
                if board.state == .connected {
                    // Best effort. Core Bluetooth can discard outstanding
                    // writes on cancellation, so clear lights on startup too.
                    lights([])
                    if let input, input.isNotifying { board.setNotifyValue(false, for: input) }
                }
                central.cancelPeripheralConnection(board)
            }
        }
        central = nil
        board = nil
        input = nil
        output = nil
        pending = nil
        writing = false
        lit = nil
        decoder = ChessnutDecoder()
        candidates.removeAll()
        devices.removeAll()
        placement = nil
        revision = UUID()
        state = result
    }
}

// All callbacks use the main queue. A fresh central per attempt lets us
// discard delayed callbacks from an earlier scan or a cancelled connection.
extension ChessnutConnection: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn:
            guard state == .searching, !central.isScanning else { return }
            after(.seconds(10)) { connection in
                connection.finish(.failed("No board found. Turn on your Chessnut Pro and check its Bluetooth light."))
            }
            // The board can already be connected to macOS and no longer
            // advertising. Others may advertise just a name, without UUIDs.
            for peripheral in central.retrieveConnectedPeripherals(withServices: Self.services) {
                consider(peripheral, advertisedName: nil)
            }
            central.scanForPeripherals(withServices: nil, options: nil)
        case .unauthorized:
            finish(.failed("Allow Blunderstudy in System Settings → Privacy & Security → Bluetooth."))
        case .poweredOff:
            finish(.failed("Turn on Bluetooth on your Mac and try again."))
        case .unsupported:
            finish(.failed("Bluetooth Low Energy is unavailable on this Mac."))
        case .unknown:
            break
        case .resetting:
            finish(.failed("Bluetooth is restarting. Try connecting again in a moment."))
        @unknown default:
            finish(.failed("Bluetooth is unavailable."))
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, state == .searching else { return }
        consider(peripheral, advertisedName: advertisementData[CBAdvertisementDataLocalNameKey] as? String)
    }

    private func consider(_ peripheral: CBPeripheral, advertisedName: String?) {
        let id = peripheral.identifier
        guard candidates[id] == nil else { return }
        // The advertisement may have a shorter name than the one macOS knows.
        // Some Pro boards identify as Air. Require an explicit choice then.
        let names = [advertisedName, peripheral.name].compactMap { $0 }
        guard let name = names.first(where: {
            let model = $0.lowercased().filter(\.isLetter)
            return model.hasPrefix("chessnutpro") || model.hasPrefix("chessnutair")
        }) else { return }
        candidates[id] = peripheral
        devices.append(Device(id: id, name: "\(name) · \(id.uuidString.prefix(4))"))
        guard candidates.count == 1 else { return }
        after(.seconds(2)) { connection in
            connection.central?.stopScan()
            connection.state = .choosing
            if connection.devices.count == 1, name.lowercased().filter(\.isLetter).hasPrefix("chessnutpro") {
                connection.choose(id)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === board, state == .connecting else { return }
        peripheral.delegate = self
        peripheral.discoverServices(Self.services)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === self.central, peripheral === board else { return }
        finish(.failed("Couldn’t connect. Move the board closer and close other Chessnut apps."))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === self.central, peripheral === board else { return }
        finish(.failed("The board disconnected. Check its power and reconnect."))
    }
}

extension ChessnutConnection: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === board, state == .connecting else { return }
        guard error == nil, let services = peripheral.services,
              let positions = services.first(where: { $0.uuid == Self.positions }),
              let operations = services.first(where: { $0.uuid == Self.operations }) else {
            return finish(.failed("Couldn’t find the Chessnut board services."))
        }
        peripheral.discoverCharacteristics([Self.reports], for: positions)
        peripheral.discoverCharacteristics([Self.commands], for: operations)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === board, state == .connecting else { return }
        guard error == nil, let characteristics = service.characteristics else {
            return finish(.failed("Couldn’t read the board’s Bluetooth capabilities."))
        }
        if service.uuid == Self.positions {
            guard let reports = characteristics.first(where: { $0.uuid == Self.reports }),
                  !reports.properties.isDisjoint(with: [.notify, .indicate]) else {
                return finish(.failed("The board can’t send position updates."))
            }
            input = reports
        } else if service.uuid == Self.operations {
            guard let commands = characteristics.first(where: { $0.uuid == Self.commands }),
                  !commands.properties.isDisjoint(with: [.write, .writeWithoutResponse]) else {
                return finish(.failed("The board can’t receive commands."))
            }
            output = commands
            if sparring {
                sound = ChessnutSound(name: selectedName, withoutResponse: commands.properties.contains(.writeWithoutResponse),
                                      boardID: peripheral.identifier)
            }
        }
        if let input, output != nil { peripheral.setNotifyValue(true, for: input) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === board, characteristic === input else { return }
        guard error == nil, characteristic.isNotifying else {
            return finish(.failed("Board updates stopped. Reconnect to try again."))
        }
        pending = ChessnutProtocol.start
        flush()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === board, characteristic === input else { return }
        let received = SparringClock.now
        guard error == nil, let bytes = characteristic.value else {
            return finish(.failed("Couldn’t read the position. Reconnect to try again."))
        }
        let readings = decoder.receive(bytes)
        guard !decoder.invalidReport else {
            return finish(.failed("Incomplete board reading. Check your pieces and reconnect."))
        }
        for reading in readings where placement != reading {
            placement = reading
            revision = UUID()
            if state == .connecting {
                timeout?.cancel()
                state = .connected
                lights([])
            }
            immediateInput?(reading, received)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === board, characteristic === output else { return }
        guard error == nil else { return finish(.failed("The board didn’t accept a command. Try reconnecting.")) }
        writing = false
        flush()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral === board else { return }
        flush()
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === board, invalidatedServices.contains(where: { Self.services.contains($0.uuid) }) else { return }
        input = nil
        output = nil
        finish(.failed("The board’s Bluetooth services changed. Reconnect to continue."))
    }
}
