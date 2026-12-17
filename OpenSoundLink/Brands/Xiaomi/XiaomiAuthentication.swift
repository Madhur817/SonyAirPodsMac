//
//  XiaomiAuthentication.swift
//  OpenSoundLink
//
//  The challenge-response both sides run when the control channel opens
//  (opcodes 0x50 / 0x51). The transform has no secret: it is the Bluetooth
//  SAFER+ round function (as in E1/Ar', 128-bit key, 8 rounds), keyed with
//  the 16-byte challenge (last byte XOR 6), encrypting a fixed block
//  `11 22 33 33 22 11 11 22 33 33 22 11 11 22 33 33`, with the input added
//  back in before round 3. Every table is computed from 45^x mod 257.
//
//  Written from the descriptions in Gadgetbridge's Authentication.java and
//  AuthData.java (AGPL-3.0, read as documentation only) and in
//  redmi-buds-linux's PROTOCOL.md (MIT), which recovered the same transform
//  from the vendor library. The tests check it against challenge/response
//  pairs recorded from real Redmi Buds 6 Play (redmi-buds-linux) and 8 Pro
//  (redmibuds-app's HCI capture) and against redmi-buds-linux's vectors.
//
//  Foundation-only.
//

import Foundation

enum XiaomiAuthentication {

    static let blockSize = 16

    /// The block that is encrypted. (The vendor library calls it an address
    /// placeholder: three copies of 11 22 33 33 22 11, cut to 16 bytes.)
    static let plaintext: [UInt8] = [0x11, 0x22, 0x33, 0x33, 0x22, 0x11, 0x11, 0x22,
                                     0x33, 0x33, 0x22, 0x11, 0x11, 0x22, 0x33, 0x33]

    /// Bytes where the mask is set are combined with XOR (first key of a
    /// round) and go through the exponent table; the others are added and
    /// go through the logarithm table. The second key of a round uses the
    /// opposite combination.
    private static let mask: UInt16 = 0x9999

    private static func masked(_ index: Int) -> Bool { mask & (1 << UInt16(index)) != 0 }

    /// The response to a 16-byte challenge.
    static func response(to challenge: [UInt8]) -> [UInt8] {
        precondition(challenge.count == blockSize, "a challenge is 16 bytes")
        return encrypt(plaintext, keys: keySchedule(challenge))
    }

    // MARK: Tables

    /// 45^i mod 257, with 256 stored as 0.
    static let expTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        var value = 1
        for index in 0..<256 {
            table[index] = UInt8(value == 256 ? 0 : value)
            value = value * 45 % 257
        }
        return table
    }()

    /// The inverse of `expTable` (log of 0 is 128).
    static let logTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for index in 0..<256 { table[Int(expTable[index])] = UInt8(index) }
        return table
    }()

    /// The 16 key biases: bias[i][j] = exp(exp(17 * (i + 2) + j + 1)), each
    /// exponent taken mod 256 since 45 has order 256 mod 257 (so an inner
    /// 256, stored as 0, indexes 0 as it should).
    static let biases: [[UInt8]] = (0..<16).map { row in
        (0..<16).map { column in
            expTable[Int(expTable[(17 * (row + 2) + column + 1) % 256])]
        }
    }

    /// The linear layer: the product of SAFER+'s Armenian shuffle and
    /// pseudo-Hadamard transforms, as a 16×16 matrix over bytes.
    static let mixing: [[UInt8]] = [
        [2, 1, 1, 1, 4, 2, 1, 1, 2, 2, 4, 2, 4, 4, 16, 8],
        [2, 1, 1, 1, 4, 2, 1, 1, 1, 1, 2, 1, 2, 2, 8, 4],
        [1, 1, 4, 2, 2, 2, 4, 2, 16, 8, 4, 4, 2, 1, 1, 1],
        [1, 1, 4, 2, 1, 1, 2, 1, 8, 4, 2, 2, 2, 1, 1, 1],
        [16, 8, 2, 2, 4, 2, 4, 4, 1, 1, 4, 2, 1, 1, 2, 1],
        [8, 4, 1, 1, 2, 1, 2, 2, 1, 1, 4, 2, 1, 1, 2, 1],
        [2, 2, 4, 2, 4, 4, 16, 8, 2, 1, 1, 1, 4, 2, 1, 1],
        [1, 1, 2, 1, 2, 2, 8, 4, 2, 1, 1, 1, 4, 2, 1, 1],
        [4, 2, 4, 4, 16, 8, 2, 2, 1, 1, 2, 1, 1, 1, 4, 2],
        [2, 1, 2, 2, 8, 4, 1, 1, 1, 1, 2, 1, 1, 1, 4, 2],
        [4, 4, 16, 8, 1, 1, 2, 1, 4, 2, 1, 1, 4, 2, 2, 2],
        [2, 2, 8, 4, 1, 1, 2, 1, 4, 2, 1, 1, 2, 1, 1, 1],
        [1, 1, 2, 1, 1, 1, 4, 2, 4, 4, 16, 8, 2, 2, 4, 2],
        [1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 8, 4, 1, 1, 2, 1],
        [4, 2, 1, 1, 2, 1, 1, 1, 4, 2, 2, 2, 16, 8, 4, 4],
        [4, 2, 1, 1, 2, 1, 1, 1, 2, 1, 1, 1, 8, 4, 2, 2]
    ]

    // MARK: Key schedule

    /// 17 round keys: the challenge with its last byte XOR 6, then 16 more
    /// from a 17-byte register (the key plus the XOR of its bytes), each
    /// byte rotated left by 3 per key, read from an offset that moves by
    /// one, plus that key's bias.
    static func keySchedule(_ challenge: [UInt8]) -> [[UInt8]] {
        var key = challenge
        key[15] ^= 0x06
        var register = key + [key.reduce(0, ^)]
        var keys = [key]
        for index in 1...16 {
            register = register.map { $0 << 3 | $0 >> 5 }
            keys.append((0..<16).map { register[(index + $0) % 17] &+ biases[index - 1][$0] })
        }
        return keys
    }

    // MARK: Rounds

    static func encrypt(_ input: [UInt8], keys: [[UInt8]]) -> [UInt8] {
        var block = input
        for round in 0..<8 {
            if round == 2 {
                for i in 0..<blockSize { block[i] = masked(i) ? block[i] ^ input[i] : block[i] &+ input[i] }
            }
            let first = keys[2 * round]
            let second = keys[2 * round + 1]
            for i in 0..<blockSize {
                var byte = masked(i) ? block[i] ^ first[i] : block[i] &+ first[i]
                byte = masked(i) ? expTable[Int(byte)] : logTable[Int(byte)]
                block[i] = masked(i) ? byte &+ second[i] : byte ^ second[i]
            }
            let mixed: [UInt8] = mixing.map { row in
                zip(row, block).reduce(UInt8(0)) { $0 &+ $1.0 &* $1.1 }
            }
            block = mixed
        }
        let last = keys[16]
        return (0..<blockSize).map { masked($0) ? block[$0] ^ last[$0] : block[$0] &+ last[$0] }
    }
}
