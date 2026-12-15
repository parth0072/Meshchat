import Foundation
import CryptoKit

/// BIP-340 Schnorr signatures on secp256k1: the signature scheme Nostr
/// events use. Apple's CryptoKit has no secp256k1, and this is the only
/// place the app needs it, so it is a small self-contained signer rather
/// than another package.
///
/// It is used only with single-use throwaway keys (a fresh key per Nostr
/// event, see NostrEvent.signed), purely to satisfy the relays' format
/// check. Nothing is protected by these signatures: every payload is
/// separately sealed with the pair's end-to-end key. For that reason this
/// is not constant-time and must not be used for long-lived keys.
///
/// Checked against the official BIP-340 test vectors.
enum BIP340 {
    /// 32-byte x-only public key for a 32-byte secret key, or nil if the
    /// secret key is out of range.
    static func publicKey(secretKey: Data) -> Data? {
        guard secretKey.count == 32 else { return nil }
        let d = U256(bigEndian: secretKey)
        guard !d.isZero, d < Curve.n, let point = Curve.multiplyBase(d) else { return nil }
        return point.x.bigEndian
    }

    /// 64-byte signature of a 32-byte message. `aux` is 32 bytes of fresh
    /// randomness (the spec's auxiliary data).
    static func sign(message: Data, secretKey: Data, aux: Data) -> Data? {
        guard message.count == 32, secretKey.count == 32, aux.count == 32 else { return nil }
        let d0 = U256(bigEndian: secretKey)
        guard !d0.isZero, d0 < Curve.n, let p = Curve.multiplyBase(d0) else { return nil }
        let d = p.y.isEven ? d0 : Curve.negateScalar(d0)

        let t = xor(d.bigEndian, taggedHash("BIP0340/aux", aux))
        let rand = taggedHash("BIP0340/nonce", t + p.x.bigEndian + message)
        let k0 = Curve.reduceScalar(U256(bigEndian: rand))
        guard !k0.isZero, let r = Curve.multiplyBase(k0) else { return nil }
        let k = r.y.isEven ? k0 : Curve.negateScalar(k0)

        let e = Curve.reduceScalar(U256(bigEndian: taggedHash("BIP0340/challenge", r.x.bigEndian + p.x.bigEndian + message)))
        let s = Curve.addScalars(k, Curve.multiplyScalars(e, d))
        return r.x.bigEndian + s.bigEndian
    }

    /// A random valid secret key.
    static func randomSecretKey() -> Data {
        while true {
            let candidate = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            let value = U256(bigEndian: candidate)
            if !value.isZero, value < Curve.n { return candidate }
        }
    }

    static func taggedHash(_ tag: String, _ message: Data) -> Data {
        let tagHash = Data(SHA256.hash(data: Data(tag.utf8)))
        return Data(SHA256.hash(data: tagHash + tagHash + message))
    }

    private static func xor(_ a: Data, _ b: Data) -> Data {
        Data(zip(a, b).map { $0 ^ $1 })
    }
}

// MARK: - 256-bit integers

/// Unsigned 256-bit integer, four little-endian 64-bit limbs.
struct U256: Equatable, Comparable {
    var l: [UInt64]

    static let zero = U256(l: [0, 0, 0, 0])
    static let one = U256(l: [1, 0, 0, 0])

    init(l: [UInt64]) { self.l = l }

    init(bigEndian data: Data) {
        var limbs = [UInt64](repeating: 0, count: 4)
        let bytes = [UInt8](data)
        for (i, byte) in bytes.reversed().enumerated() where i < 32 {
            limbs[i / 8] |= UInt64(byte) << UInt64(8 * (i % 8))
        }
        l = limbs
    }

    var bigEndian: Data {
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            out[31 - i] = UInt8((l[i / 8] >> UInt64(8 * (i % 8))) & 0xFF)
        }
        return Data(out)
    }

    var isZero: Bool { l[0] | l[1] | l[2] | l[3] == 0 }
    var isEven: Bool { l[0] & 1 == 0 }

    func bit(_ i: Int) -> Bool { (l[i / 64] >> UInt64(i % 64)) & 1 == 1 }

    static func < (a: U256, b: U256) -> Bool {
        for i in (0..<4).reversed() where a.l[i] != b.l[i] {
            return a.l[i] < b.l[i]
        }
        return false
    }

    /// a + b mod 2^256, and whether it carried out.
    static func add(_ a: U256, _ b: U256) -> (U256, Bool) {
        var out = [UInt64](repeating: 0, count: 4)
        var carry = false
        for i in 0..<4 {
            let (s1, o1) = a.l[i].addingReportingOverflow(b.l[i])
            let (s2, o2) = s1.addingReportingOverflow(carry ? 1 : 0)
            out[i] = s2
            carry = o1 || o2
        }
        return (U256(l: out), carry)
    }

    /// a - b mod 2^256, and whether it borrowed.
    static func sub(_ a: U256, _ b: U256) -> (U256, Bool) {
        var out = [UInt64](repeating: 0, count: 4)
        var borrow = false
        for i in 0..<4 {
            let (s1, o1) = a.l[i].subtractingReportingOverflow(b.l[i])
            let (s2, o2) = s1.subtractingReportingOverflow(borrow ? 1 : 0)
            out[i] = s2
            borrow = o1 || o2
        }
        return (U256(l: out), borrow)
    }
}

// MARK: - The curve

/// y^2 = x^3 + 7 over the prime field, with group order n.
private enum Curve {
    static let p = U256(l: [0xFFFF_FFFE_FFFF_FC2F, .max, .max, .max])
    static let n = U256(l: [0xBFD2_5E8C_D036_4141, 0xBAAE_DCE6_AF48_A03B, 0xFFFF_FFFF_FFFF_FFFE, .max])
    /// 2^256 mod p.
    static let foldConstant: UInt64 = 0x1_0000_03D1

    static let gx = U256(l: [0x59F2_815B_16F8_1798, 0x029B_FCDB_2DCE_28D9, 0x55A0_6295_CE87_0B07, 0x79BE_667E_F9DC_BBAC])
    static let gy = U256(l: [0x9C47_D08F_FB10_D4B8, 0xFD17_B448_A685_5419, 0x5DA4_FBFC_0E11_08A8, 0x483A_DA77_26A3_C465])

    // MARK: Field arithmetic (mod p)

    static func fadd(_ a: U256, _ b: U256) -> U256 {
        let (s, carry) = U256.add(a, b)
        return (carry || !(s < p)) ? U256.sub(s, p).0 : s
    }

    static func fsub(_ a: U256, _ b: U256) -> U256 {
        let (d, borrow) = U256.sub(a, b)
        return borrow ? U256.add(d, p).0 : d
    }

    static func fmul(_ a: U256, _ b: U256) -> U256 {
        var t = [UInt64](repeating: 0, count: 8)
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let (hi, lo) = a.l[i].multipliedFullWidth(by: b.l[j])
                let (s1, o1) = t[i + j].addingReportingOverflow(lo)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                t[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            t[i + 4] = carry
        }
        return reduce(t)
    }

    static func fsqr(_ a: U256) -> U256 { fmul(a, a) }

    /// Folds a 512-bit product back under p using 2^256 = foldConstant.
    private static func reduce(_ t: [UInt64]) -> U256 {
        var r = [UInt64](t[0..<4])
        var carry: UInt64 = 0
        for i in 0..<4 {
            let (hi, lo) = t[4 + i].multipliedFullWidth(by: foldConstant)
            let (s1, o1) = r[i].addingReportingOverflow(lo)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            r[i] = s2
            carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
        }
        // value = r + carry * 2^256, carry < 2^34: fold once more.
        var value = U256(l: r)
        var extra = carry
        while extra != 0 {
            let (hi, lo) = extra.multipliedFullWidth(by: foldConstant)
            let (sum, overflow) = U256.add(value, U256(l: [lo, hi, 0, 0]))
            value = sum
            extra = overflow ? 1 : 0
        }
        return value < p ? value : U256.sub(value, p).0
    }

    /// a^(p-2) mod p.
    static func finv(_ a: U256) -> U256 {
        let exponent = U256.sub(p, U256(l: [2, 0, 0, 0])).0
        var result = U256.one
        for i in (0..<256).reversed() {
            result = fsqr(result)
            if exponent.bit(i) { result = fmul(result, a) }
        }
        return result
    }

    // MARK: Scalar arithmetic (mod n)

    static func addScalars(_ a: U256, _ b: U256) -> U256 {
        let (s, carry) = U256.add(a, b)
        return (carry || !(s < n)) ? U256.sub(s, n).0 : s
    }

    static func negateScalar(_ a: U256) -> U256 {
        a.isZero ? a : U256.sub(n, a).0
    }

    /// Reduces a 256-bit value (always < 2n) into [0, n).
    static func reduceScalar(_ a: U256) -> U256 {
        a < n ? a : U256.sub(a, n).0
    }

    /// a * b mod n by double-and-add (used once per signature).
    static func multiplyScalars(_ a: U256, _ b: U256) -> U256 {
        var result = U256.zero
        for i in (0..<256).reversed() {
            result = addScalars(result, result)
            if b.bit(i) { result = addScalars(result, a) }
        }
        return result
    }

    // MARK: Points

    struct Jacobian {
        var x: U256
        var y: U256
        var z: U256
        var isInfinity: Bool { z.isZero }
        static let infinity = Jacobian(x: .one, y: .one, z: .zero)
    }

    struct Affine {
        var x: U256
        var y: U256
    }

    static func double(_ pt: Jacobian) -> Jacobian {
        if pt.isInfinity || pt.y.isZero { return .infinity }
        let a = fsqr(pt.x)
        let b = fsqr(pt.y)
        let c = fsqr(b)
        let xb = fadd(pt.x, b)
        var d = fsub(fsub(fsqr(xb), a), c)
        d = fadd(d, d)
        let e = fadd(fadd(a, a), a)
        let f = fsqr(e)
        let x3 = fsub(f, fadd(d, d))
        var c8 = fadd(c, c)
        c8 = fadd(c8, c8)
        c8 = fadd(c8, c8)
        let y3 = fsub(fmul(e, fsub(d, x3)), c8)
        let yz = fmul(pt.y, pt.z)
        return Jacobian(x: x3, y: y3, z: fadd(yz, yz))
    }

    /// Jacobian + affine.
    static func add(_ pt: Jacobian, _ q: Affine) -> Jacobian {
        if pt.isInfinity { return Jacobian(x: q.x, y: q.y, z: .one) }
        let z1z1 = fsqr(pt.z)
        let u2 = fmul(q.x, z1z1)
        let s2 = fmul(fmul(q.y, pt.z), z1z1)
        let h = fsub(u2, pt.x)
        var r = fsub(s2, pt.y)
        r = fadd(r, r)
        if h.isZero {
            return r.isZero ? double(pt) : .infinity
        }
        let hh = fsqr(h)
        var i = fadd(hh, hh)
        i = fadd(i, i)
        let j = fmul(h, i)
        let v = fmul(pt.x, i)
        let x3 = fsub(fsub(fsqr(r), j), fadd(v, v))
        let yj = fmul(pt.y, j)
        let y3 = fsub(fmul(r, fsub(v, x3)), fadd(yj, yj))
        let z3 = fsub(fsub(fsqr(fadd(pt.z, h)), z1z1), hh)
        return Jacobian(x: x3, y: y3, z: z3)
    }

    static func toAffine(_ pt: Jacobian) -> Affine? {
        if pt.isInfinity { return nil }
        let zInverse = finv(pt.z)
        let zInverse2 = fsqr(zInverse)
        return Affine(x: fmul(pt.x, zInverse2), y: fmul(fmul(pt.y, zInverse2), zInverse))
    }

    /// k * G, or nil for the point at infinity.
    static func multiplyBase(_ k: U256) -> Affine? {
        let base = Affine(x: gx, y: gy)
        var result = Jacobian.infinity
        for i in (0..<256).reversed() {
            result = double(result)
            if k.bit(i) { result = add(result, base) }
        }
        return toAffine(result)
    }
}
