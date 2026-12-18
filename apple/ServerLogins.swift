import Foundation
import Security
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// One device-local, non-synchronizing generic password per server. On macOS
/// use the user's login Keychain (also available in ad-hoc signed builds).
func registerServerLogins(_ messenger: FlutterBinaryMessenger) {
  let channel = FlutterMethodChannel(name: "app.openm/server-logins", binaryMessenger: messenger)
  let queue = DispatchQueue(label: "app.openm.server-logins")
  channel.setMethodCallHandler { call, result in
    guard let args = call.arguments as? [String: String], let key = args["key"] else {
      return result(FlutterMethodNotImplemented)
    }
    queue.async {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "app.openm") + ".server-logins",
        kSecAttrAccount as String: key,
      ]
      var status: OSStatus
      var value: String?
      switch call.method {
      case "read":
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        status = SecItemCopyMatching(request as CFDictionary, &item)
        if let data = item as? Data { value = String(data: data, encoding: .utf8) }
        if status == errSecItemNotFound { status = errSecSuccess }
      case "write":
        guard let input = args["value"] else {
          return DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
        }
        var attrs: [String: Any] = [kSecValueData as String: Data(input.utf8)]
        #if os(iOS)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
          status = SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
      case "delete":
        status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { status = errSecSuccess }
      default:
        return DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
      }
      let response: Any? = status == errSecSuccess
        ? value
        : FlutterError(code: "KEYCHAIN", message: nil, details: nil)
      DispatchQueue.main.async { result(response) }
    }
  }
}
