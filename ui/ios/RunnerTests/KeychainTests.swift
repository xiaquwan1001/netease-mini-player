import Darwin
import Testing

/// Compiled in every hosted `apple-native` RunnerTests build, but executed only
/// by the explicit signed-host opt-in `apple-native --keychain-roundtrip`; the
/// ordinary unsigned hosted gate skips this suite and never claims system
/// Keychain (D2/C2) verification. Rust exports this C symbol exclusively for
/// the isolated AppleKeychainStore self-check (`minincm_apple_keychain_tests`).
/// It has no leading underscore; dlsym must use this exact name.
private typealias KeychainSelfTest = @convention(c) () -> Int32

private let keychainSelfTestSymbol = "minincm_apple_keychain_self_test"

struct KeychainTests {
  /// Only 0 means the isolated namespace write/read, reopened backend and
  /// cleanup succeeded. A missing symbol or any nonzero status must fail,
  /// including errSecMissingEntitlement (-34018) on unsigned hosts: that is a
  /// failure, never a pass, fake backend, or plaintext fallback.
  /// A locked/unavailable keychain reports an error and never falls back to
  /// plaintext; reopening the backend is not a process restart (CV1 remains).
  @Test func isolatedKeychainSelfTestSucceeds() throws {
    // Darwin RTLD_DEFAULT is ((void *) -2): search all loaded images,
    // including Runner.debug.dylib where the app code can live in Debug.
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)!
    let raw: UnsafeMutableRawPointer? = dlsym(rtldDefault, keychainSelfTestSymbol)
    let entry = try #require(raw, "missing \(keychainSelfTestSymbol) in test host")
    let selfTest = unsafeBitCast(entry, to: KeychainSelfTest.self)
    let status = selfTest()
    #expect(status == 0, "\(keychainSelfTestSymbol) failed with status \(status)")
  }
}
