import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Cryptographic HMAC-SHA256 signer for exchange REST authentication.
/// Uses `CryptoKit` on Apple platforms and a genuine FIPS 180-4 / RFC 2104 pure-Swift
/// implementation on Linux (and compiled unconditionally so macOS CI verifies exact parity).
enum HMACSigner {
    private static let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

    private static let sha256InitialState: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]

    private static let sha256RoundConstants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    /// Computes lowercase 64-character hex HMAC-SHA256 digest.
    static func hmacSHA256Hex(key: Data, message: Data) -> String {
        #if canImport(CryptoKit)
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symmetricKey)
        return hexString(mac)
        #else
        return pureSwiftHMACSHA256Hex(key: key, message: message)
        #endif
    }

    /// UTF-8 string convenience overload returning lowercase 64-character hex HMAC-SHA256 digest.
    static func hmacSHA256Hex(key: String, message: String) -> String {
        hmacSHA256Hex(key: Data(key.utf8), message: Data(message.utf8))
    }

    /// Genuine FIPS 180-4 SHA-256 implementation compiled unconditionally across all platforms.
    static func pureSwiftSHA256(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) &* 8

        // Append single '1' bit (0x80) followed by zero bits until length ≡ 56 (mod 64).
        bytes.append(0x80)
        let remainder = bytes.count % 64
        let zeroPadCount = remainder <= 56 ? (56 - remainder) : (120 - remainder)
        if zeroPadCount > 0 {
            bytes.append(contentsOf: repeatElement(UInt8(0), count: zeroPadCount))
        }

        // Append original message bit length as a 64-bit big-endian integer.
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> shift) & 0xff))
        }

        var h0 = sha256InitialState[0]
        var h1 = sha256InitialState[1]
        var h2 = sha256InitialState[2]
        var h3 = sha256InitialState[3]
        var h4 = sha256InitialState[4]
        var h5 = sha256InitialState[5]
        var h6 = sha256InitialState[6]
        var h7 = sha256InitialState[7]

        var w = [UInt32](repeating: 0, count: 64)
        let k = sha256RoundConstants

        var chunkStart = 0
        while chunkStart < bytes.count {
            for i in 0..<16 {
                let offset = chunkStart + (i * 4)
                w[i] = (UInt32(bytes[offset]) << 24)
                    | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8)
                    | UInt32(bytes[offset + 3])
            }

            for i in 16..<64 {
                let w15 = w[i - 15]
                let w2 = w[i - 2]
                let s0 = rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >> 3)
                let s1 = rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0
            var b = h1
            var c = h2
            var d = h3
            var e = h4
            var f = h5
            var g = h6
            var h = h7

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h

            chunkStart += 64
        }

        var digest = [UInt8]()
        digest.reserveCapacity(32)
        for word in [h0, h1, h2, h3, h4, h5, h6, h7] {
            digest.append(UInt8((word >> 24) & 0xff))
            digest.append(UInt8((word >> 16) & 0xff))
            digest.append(UInt8((word >> 8) & 0xff))
            digest.append(UInt8(word & 0xff))
        }
        return Data(digest)
    }

    /// Genuine RFC 2104 HMAC-SHA256 implementation compiled unconditionally across all platforms.
    static func pureSwiftHMACSHA256Hex(key: Data, message: Data) -> String {
        let blockSize = 64
        var normalizedKey = [UInt8](key)
        if normalizedKey.count > blockSize {
            normalizedKey = [UInt8](pureSwiftSHA256(Data(normalizedKey)))
        }
        if normalizedKey.count < blockSize {
            normalizedKey.append(contentsOf: repeatElement(UInt8(0), count: blockSize - normalizedKey.count))
        }

        var innerKeyPad = [UInt8](repeating: 0, count: blockSize)
        var outerKeyPad = [UInt8](repeating: 0, count: blockSize)
        for i in 0..<blockSize {
            innerKeyPad[i] = normalizedKey[i] ^ 0x36
            outerKeyPad[i] = normalizedKey[i] ^ 0x5c
        }

        let messageBytes = [UInt8](message)
        var innerPayload = Data()
        innerPayload.reserveCapacity(blockSize + messageBytes.count)
        innerPayload.append(contentsOf: innerKeyPad)
        innerPayload.append(contentsOf: messageBytes)
        let innerDigest = pureSwiftSHA256(innerPayload)

        var outerPayload = Data()
        outerPayload.reserveCapacity(blockSize + innerDigest.count)
        outerPayload.append(contentsOf: outerKeyPad)
        outerPayload.append(innerDigest)
        let mac = pureSwiftSHA256(outerPayload)

        return hexString(mac)
    }

    @inline(__always)
    private static func rotr(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }

    private static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in bytes {
            out.append(hexAlphabet[Int(byte >> 4)])
            out.append(hexAlphabet[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
