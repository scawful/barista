import BaristaCore
import Foundation
import Security
import WidgetKit

public extension BaristaClient {
  convenience init() {
    self.init(configProvider: { BaristaSharedStore.loadConfig() })
  }
}

public enum BaristaSharedStore {
  public static let appGroupID = "group.com.scawful.BaristaMobile"
  public static let keychainService = "com.scawful.BaristaMobile.pocket"
  public static let keychainAccount = "bearer-token"

  private static let configKey = "BaristaMobileConnectionConfig"
  private static let widgetKey = "BaristaMobileWidgetSummary"

  private static var defaults: UserDefaults {
    UserDefaults(suiteName: appGroupID) ?? .standard
  }

  private static var isAppExtension: Bool {
    Bundle.main.bundleURL.pathExtension == "appex"
  }

  private static func cleanToken(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func keychainBaseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
    ]
  }

  private static func loadKeychainToken() -> String? {
    guard !isAppExtension else { return nil }
    var query = keychainBaseQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess,
          let data = item as? Data,
          let decoded = String(data: data, encoding: .utf8)
    else { return nil }
    return cleanToken(decoded)
  }

  @discardableResult
  private static func saveKeychainToken(_ token: String) -> Bool {
    guard !isAppExtension,
          let cleaned = cleanToken(token),
          let data = cleaned.data(using: .utf8)
    else { return false }

    let query = keychainBaseQuery()
    let updateAttributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
    ]
    let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return true
    }

    if updateStatus != errSecItemNotFound {
      SecItemDelete(query as CFDictionary)
    }
    var addQuery = query
    addQuery[kSecValueData as String] = data
    addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
  }

  @discardableResult
  private static func deleteKeychainToken() -> Bool {
    guard !isAppExtension else { return false }
    let status = SecItemDelete(keychainBaseQuery() as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }

  private static func loadDefaultsConfig() -> BaristaConnectionConfig {
    guard let data = defaults.data(forKey: configKey),
          let decoded = try? JSONDecoder().decode(BaristaConnectionConfig.self, from: data)
    else { return BaristaConnectionConfig() }
    return decoded
  }

  private static func writeDefaultsConfig(_ config: BaristaConnectionConfig) {
    if let data = try? JSONEncoder().encode(config) {
      defaults.set(data, forKey: configKey)
      defaults.synchronize()
    }
  }

  public static func loadToken() -> String? {
    if !isAppExtension, let keychainToken = loadKeychainToken() {
      return keychainToken
    }
    let cfg = loadDefaultsConfig()
    guard let legacyToken = cleanToken(cfg.token) else { return nil }
    if !isAppExtension {
      saveKeychainToken(legacyToken)
    }
    return legacyToken
  }

  @discardableResult
  public static func saveToken(_ token: String) -> Bool {
    guard let cleaned = cleanToken(token) else {
      return deleteToken()
    }
    var cfg = loadDefaultsConfig()
    if cfg.token != cleaned {
      cfg.token = cleaned
      writeDefaultsConfig(cfg)
    }
    guard !isAppExtension else { return true }
    return saveKeychainToken(cleaned)
  }

  @discardableResult
  public static func deleteToken() -> Bool {
    var cfg = loadDefaultsConfig()
    if !cfg.token.isEmpty {
      cfg.token = ""
      writeDefaultsConfig(cfg)
    }
    guard !isAppExtension else { return true }
    return deleteKeychainToken()
  }

  public static func loadConfig() -> BaristaConnectionConfig {
    var cfg = loadDefaultsConfig()
    if !isAppExtension {
      if let keychainToken = loadKeychainToken() {
        if cfg.token != keychainToken {
          cfg.token = keychainToken
          writeDefaultsConfig(cfg)
        }
      } else if let legacyToken = cleanToken(cfg.token) {
        cfg.token = legacyToken
        saveKeychainToken(legacyToken)
      }
    }
    return cfg
  }

  public static func saveConfig(_ config: BaristaConnectionConfig) {
    var stored = config
    stored.token = cleanToken(config.token) ?? ""
    if !isAppExtension {
      if stored.token.isEmpty {
        deleteKeychainToken()
      } else {
        saveKeychainToken(stored.token)
      }
    }
    writeDefaultsConfig(stored)
    WidgetCenter.shared.reloadAllTimelines()
  }

  public static func applyPairing(_ parsed: BaristaPairing.Parsed) -> BaristaConnectionConfig {
    var cfg = loadConfig()
    cfg.host = parsed.host
    if !parsed.lanHost.isEmpty { cfg.lanHost = parsed.lanHost }
    if !parsed.fallbackIP.isEmpty { cfg.fallbackIP = parsed.fallbackIP }
    cfg.port = parsed.port
    cfg.token = parsed.token
    saveConfig(cfg)
    return cfg
  }

  public static func loadWidgetSummary() -> WidgetSummary? {
    guard let data = defaults.data(forKey: widgetKey),
          let decoded = try? JSONDecoder().decode(WidgetSummary.self, from: data)
    else { return nil }
    return decoded
  }

  public static func saveWidgetSummary(_ summary: WidgetSummary) {
    if let data = try? JSONEncoder().encode(summary) {
      defaults.set(data, forKey: widgetKey)
      defaults.synchronize()
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}
