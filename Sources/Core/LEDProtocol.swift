import Foundation

/// Clean Production Protocol for ELK-BLEDDM / Lotus Lantern
/// Mandatory Split: 9-byte (Long) for Static, Legacy (Short) for Effects
struct LEDProtocol {
    
    enum ProtocolPath {
        case long   // 9-byte 7E ... EF (Static controls ONLY)
        case short  // Legacy Vendor-specific (Effects / Music ONLY)
    }

    enum ProtocolVariant: Int, CaseIterable {
        case a = 0 // Standard (F0)
        case b = 1 // BLEDOM (01 FF)
        case c = 2 // ELK (04 04)
        case d = 3 // Simple
    }

    // MARK: - 9-Byte Static Controls (7E)

    static func power(on: Bool, variant: ProtocolVariant) -> [UInt8] {
        switch variant {
        case .a: return on ? [0x7E, 0x00, 0x04, 0xF0, 0x00, 0x01, 0xFF, 0x00, 0xEF] : [0x7E, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF]
        case .b: return on ? [0x7E, 0x00, 0x04, 0x01, 0xFF, 0x00, 0x00, 0x00, 0xEF] : [0x7E, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF]
        case .c: return on ? [0x7E, 0x04, 0x04, 0x01, 0x00, 0x00, 0xFF, 0x00, 0xEF] : [0x7E, 0x00, 0x04, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xEF]
        case .d: return on ? [0x7E, 0x00, 0x01, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xEF] : [0x7E, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0xEF]
        }
    }

    static func color(r: Int, g: Int, b: Int, variant: ProtocolVariant) -> [UInt8] {
        let rVal = UInt8(clamping: r)
        let gVal = UInt8(clamping: g)
        let bVal = UInt8(clamping: b)
        // 7E 00 05 03 R G B 00 EF
        return [0x7E, 0x00, 0x05, 0x03, rVal, gVal, bVal, 0x00, 0xEF]
    }

    static func brightness(_ value: Int, variant: ProtocolVariant) -> [UInt8] {
        let val = UInt8(clamping: value)
        switch variant {
        case .b: return [0x7E, 0x00, 0x01, val, 0xFF, 0x00, 0x00, 0x00, 0xEF]
        default: return [0x7E, 0x00, 0x01, val, 0x00, 0x00, 0x00, 0x00, 0xEF]
        }
    }

    // MARK: - Legacy Short Packets (Dynamic Engine)

    struct LegacyEffect {
        static func select(_ id: UInt8) -> [UInt8] {
            return [0xCC, 0x23, id]
        }
        
        static func music() -> [UInt8] {
            return [0x56, 0xFF, 0x01]
        }
        
        static func mic() -> [UInt8] {
            return [0x56, 0xFF, 0x02]
        }
    }
}
