import Cocoa
import FlutterMacOS
import IOUSBHost
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib
import Foundation
import CoreFoundation
import AppKit
import ApplicationServices
import IOBluetooth

public class FlutterThermalPrinterPlugin: NSObject, FlutterPlugin  , FlutterStreamHandler{
    private let bluetoothTransport = MacOSBluetoothClassicPrinterTransport()
    private let usbTransport = MacOSUsbPrinterTransport()

    private var eventSink: FlutterEventSink?
    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events;
        return nil
    }
    
    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }
    
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "flutter_thermal_printer", binaryMessenger: registrar.messenger)
        let instance = FlutterThermalPrinterPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
        let eventChannel =  FlutterEventChannel(name: "flutter_thermal_printer/events", binaryMessenger: registrar.messenger)
        eventChannel.setStreamHandler(instance)
    }
    
    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getPlatformVersion":
            result("macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
        case "getUsbDevicesList":
            result(usbTransport.discover())
        case "connect":
            let args = call.arguments as? [String: Any]
            if isBluetoothClassic(args) {
                connectBluetoothClassic(args: args, result: result)
                return
            }
            if isDirectUsb(args) {
                connectDirectUsb(args: args, result: result)
                return
            }
            result(FlutterError(
                code: "DEVICE_UNAVAILABLE",
                message: "Unsupported macOS printer address.",
                details: nil
            ))
        case "printText":
            let args = call.arguments as? [String: Any]
            if isBluetoothClassic(args) {
                printBluetoothClassic(args: args, result: result)
                return
            }
            if isDirectUsb(args) {
                printDirectUsb(args: args, result: result)
                return
            }
            result(FlutterError(
                code: "USB_WRITE_FAILED",
                message: "Unsupported macOS printer address.",
                details: nil
            ))
        case "isConnected":
            let args = call.arguments as? [String: Any]
            if isBluetoothClassic(args) {
                result(isBluetoothClassicConnected(args: args))
                return
            }
            if isDirectUsb(args) {
                checkDirectUsbConnection(args: args, result: result)
                return
            }
            result(false)
        case "disconnect":
            let args = call.arguments as? [String: Any]
            if isBluetoothClassic(args) {
                guard let address = args?["address"] as? String, !address.isEmpty else {
                    result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "The Bluetooth printer address is missing.", details: nil))
                    return
                }
                result(disconnectBluetoothClassic(address: address))
                return
            }
            if isDirectUsb(args) {
                // Direct USB handles are opened and closed per operation.
                result(true)
                return
            }
            result(true)
        case "convertimage":
            let args = call.arguments as? [String: Any]
            let imageData = args?["path"] as? Array<Int> ?? []
            result(imageData)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func isBluetoothClassic(_ args: [String: Any]?) -> Bool {
        args?["connectionType"] as? String == "BLUETOOTH_CLASSIC"
    }

    private func isDirectUsb(_ args: [String: Any]?) -> Bool {
        guard args?["connectionType"] as? String == "USB",
              let address = args?["address"] as? String
        else { return false }
        return address.lowercased().hasPrefix("usb:")
    }

    private func connectDirectUsb(args: [String: Any]?, result: @escaping FlutterResult) {
        guard let address = args?["address"] as? String else {
            result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "The USB printer address is missing.", details: nil))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [usbTransport] in
            let connected = usbTransport.canOpen(address: address)
            DispatchQueue.main.async {
                if connected {
                    result(true)
                } else {
                    result(FlutterError(code: "USB_OPEN_FAILED", message: "Unable to open the USB printer.", details: nil))
                }
            }
        }
    }

    private func printDirectUsb(args: [String: Any]?, result: @escaping FlutterResult) {
        guard let address = args?["address"] as? String else {
            result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "The USB printer address is missing.", details: nil))
            return
        }
        let bytes = args?["data"] as? [Int] ?? []
        let data = Data(bytes.map { UInt8(truncatingIfNeeded: $0) })
        DispatchQueue.global(qos: .userInitiated).async { [usbTransport] in
            let printed = usbTransport.write(data: data, address: address)
            DispatchQueue.main.async {
                if printed {
                    result(true)
                } else {
                    result(FlutterError(code: "USB_WRITE_FAILED", message: "Unable to write to the USB printer.", details: nil))
                }
            }
        }
    }

    private func checkDirectUsbConnection(args: [String: Any]?, result: @escaping FlutterResult) {
        guard let address = args?["address"] as? String else {
            result(false)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [usbTransport] in
            let connected = usbTransport.canOpen(address: address)
            DispatchQueue.main.async { result(connected) }
        }
    }

    private func connectBluetoothClassic(args: [String: Any]?, result: @escaping FlutterResult) {
        guard let address = args?["address"] as? String, !address.isEmpty else {
            bluetoothLog("connect.failed reason=missing_address")
            result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "The Bluetooth printer address is missing.", details: nil))
            return
        }
        bluetoothLog("connect.started address=\(address)")
        bluetoothTransport.connect(address: address) { [weak self] connectionResult in
            switch connectionResult {
            case .success:
                self?.bluetoothLog("connect.success address=\(address)")
                result(true)
            case .failure(let error):
                self?.bluetoothLog("connect.failed address=\(address) error=\(error.localizedDescription)")
                result(FlutterError(code: "BLUETOOTH_CONNECT_FAILED", message: error.localizedDescription, details: nil))
            }
        }
    }

    private func printBluetoothClassic(args: [String: Any]?, result: @escaping FlutterResult) {
        guard let address = args?["address"] as? String, !address.isEmpty else {
            bluetoothLog("print.failed reason=missing_address")
            result(FlutterError(code: "DEVICE_UNAVAILABLE", message: "The Bluetooth printer address is missing.", details: nil))
            return
        }
        let bytes = args?["data"] as? [Int] ?? []
        let data = Data(bytes.map { UInt8(truncatingIfNeeded: $0) })
        guard !data.isEmpty else {
            bluetoothLog("print.skipped address=\(address) reason=empty_data")
            result(true)
            return
        }
        bluetoothTransport.write(data: data, address: address) { [weak self] writeResult in
            switch writeResult {
            case .success:
                self?.bluetoothLog("print.success address=\(address) bytes=\(data.count)")
                result(true)
            case .failure(let error):
                self?.bluetoothLog("print.failed address=\(address) bytes=\(data.count) error=\(error.localizedDescription)")
                result(FlutterError(code: "BLUETOOTH_WRITE_FAILED", message: error.localizedDescription, details: nil))
            }
        }
    }

    private func isBluetoothClassicConnected(args: [String: Any]?) -> Bool {
        guard let address = args?["address"] as? String, !address.isEmpty else { return false }
        let isConnected = bluetoothTransport.isConnected(address: address)
        bluetoothLog("connection.checked address=\(address) connected=\(isConnected)")
        return isConnected
    }

    private func disconnectBluetoothClassic(address: String) -> Bool {
        bluetoothTransport.disconnect(address: address)
        bluetoothLog("disconnect.requested address=\(address)")
        return true
    }

    private func bluetoothLog(_ message: String) {
        NSLog("[FlutterThermalPrinterNative] platform=macos transport=bluetoothClassic \(message)")
    }
    }

// USB Constants and UUIDs - Basic set for device enumeration
public let kIOUSBDeviceUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil, 0x9D, 0xA6, 0x9A, 0xAA, 0x2B, 0xD7, 0x11, 0xD4, 0xBA, 0xE8, 0x00, 0x60, 0x97, 0xB2, 0x1F, 0xF0)
public let kIOCFPlugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0xE0, 0x54, 0xE6, 0x11, 0xD3, 0xA9, 0x1D, 0x00, 0xC0, 0x4F, 0xC2, 0x91, 0x63)
public let kIOUSBDeviceInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil, 0x5c, 0x81, 0x87, 0xd0, 0x9e, 0xf3, 0x11, 0xd4, 0x8b, 0x45, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)
