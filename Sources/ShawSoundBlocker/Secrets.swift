import Foundation

/// Ships the OpenRouter key with the app so a non-technical user never sees a
/// settings screen.
///
/// This is OBFUSCATION, NOT SECURITY. The key is XOR'd against a runtime-derived
/// keystream and split across three arrays purely so `strings` on the binary turns
/// up nothing that looks like a key. Anyone with the .app and ten minutes can
/// recover it. The real mitigation is that the key is spend-limited at OpenRouter —
/// treat it as public and cap it there.
///
/// The ciphertext lives in `SecretsGenerated.swift`, which is gitignored and written
/// by `build.sh` on every build (empty payload when no key is available).
enum Secrets {
    /// nil when the app was built without a key.
    static var openRouterKey: String? {
        let cipher = SecretsPayload.head + SecretsPayload.body + SecretsPayload.tail
        guard !cipher.isEmpty else { return nil }

        var x = seed
        var plain = [UInt8]()
        plain.reserveCapacity(cipher.count)
        for byte in cipher {
            x ^= x << 13
            x ^= x >> 17
            x ^= x << 5
            plain.append(byte ^ UInt8(truncatingIfNeeded: x))
        }
        guard let key = String(bytes: plain, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    private static var seed: UInt32 {
        let packed = (UInt32(pilotByte) << 24)
            | (UInt32(rowStride) << 16)
            | (UInt32(bandFloor) << 8)
            | UInt32(frameNudge)
        let value = packed ^ SecretsPayload.salt
        return value == 0 ? 0x1 : value
    }
}

// Deliberately scattered so no single contiguous literal is the key material.
private let pilotByte: UInt8 = 0x3B
private let rowStride: UInt8 = 0xA7
private let bandFloor: UInt8 = 0x11
private let frameNudge: UInt8 = 0xD4
