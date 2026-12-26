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
        do { if try FileCredentialStore.isAbsent(url) { return nil } } catch { throw CredentialStoreError.write }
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
            try? FileCredentialStore.sweepTemporaries(in: directory) { try FileManager.default.removeItem(at: $0) }
            try PrivateFile.replace(url, with: blob, temporaryName: "\(FileCredentialStore.tempFilePrefix)\(UUID().uuidString)\(FileCredentialStore.tempFileSuffix)")
        } catch { throw CredentialStoreError.write }
    }

    /// The blob and every leftover temporary file, attempting all; throws the first failure.
    public func delete() throws {
        try FileCredentialStore.delete(file: url, in: directory) { try FileManager.default.removeItem(at: $0) }
    }

    static func protect(_ data: Data) -> Data? {
        run(data, zeroInput: true, zeroOutput: false) { input, output in CryptProtectData(input, nil, nil, nil, nil, uiForbidden, output) }
    }

    static func unprotect(_ data: Data) -> Data? {
        run(data, zeroInput: false, zeroOutput: true) { input, output in CryptUnprotectData(input, nil, nil, nil, nil, uiForbidden, output) }
    }

    private static func run(_ data: Data, zeroInput: Bool, zeroOutput: Bool, _ crypt: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) -> Data? {
        var bytes = [UInt8](data)
        return bytes.withUnsafeMutableBufferPointer { buffer -> Data? in
            var input = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var output = DATA_BLOB()
            let ok = crypt(&input, &output)
            // The plaintext token lives in `bytes` (protect) or in the output blob (unprotect): wipe it.
            if zeroInput, let base = buffer.baseAddress { memset(base, 0, buffer.count) }
            guard ok, let pointer = output.pbData else { return nil }
            defer {
                if zeroOutput { memset(pointer, 0, Int(output.cbData)) }
                _ = LocalFree(pointer)
            }
            return Data(bytes: pointer, count: Int(output.cbData))
        }
    }
}
#endif
