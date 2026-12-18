#if os(Windows)
import BeepbarCore
import Foundation
import WinSDK

/// The token encrypted with DPAPI for the current user (no `CRYPTPROTECT_LOCAL_MACHINE`, never a
/// prompt) in `credential.dpapi`, written through `PrivateFile`.
public struct DPAPICredentialStore: CredentialStore {
    public static let fileName = "credential.dpapi"
    private static let uiForbidden = DWORD(0x1)  // CRYPTPROTECT_UI_FORBIDDEN

    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private var url: URL { directory.appendingPathComponent(Self.fileName) }

    public func load() throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let blob = try? Data(contentsOf: url) else { throw CredentialStoreError.write }
        guard let plain = Self.unprotect(blob), let token = String(data: plain, encoding: .utf8), !token.isEmpty else {
            throw CredentialStoreError.corrupt
        }
        return token
    }

    public func save(_ token: String) throws {
        guard let blob = Self.protect(Data(token.utf8)) else { throw CredentialStoreError.write }
        do {
            try PrivateFile.ensureDirectory(directory)
            try PrivateFile.replace(url, with: blob, temporaryName: ".credential-\(UUID().uuidString).tmp")
        } catch { throw CredentialStoreError.write }
    }

    public func delete() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private static func protect(_ data: Data) -> Data? {
        run(data) { input, output in CryptProtectData(input, nil, nil, nil, nil, uiForbidden, output) }
    }

    private static func unprotect(_ data: Data) -> Data? {
        run(data) { input, output in CryptUnprotectData(input, nil, nil, nil, nil, uiForbidden, output) }
    }

    private static func run(_ data: Data, _ crypt: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) -> Data? {
        var bytes = [UInt8](data)
        return bytes.withUnsafeMutableBufferPointer { buffer -> Data? in
            var input = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var output = DATA_BLOB()
            guard crypt(&input, &output), let pointer = output.pbData else { return nil }
            defer { _ = LocalFree(pointer) }
            return Data(bytes: pointer, count: Int(output.cbData))
        }
    }
}
#endif
