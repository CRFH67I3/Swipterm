#if DEBUG || SIDELOAD
    import Foundation

    nonisolated struct DERReader {
        enum Tag: UInt8 {
            case boolean = 0x01
            case integer = 0x02
            case octetString = 0x04
            case objectIdentifier = 0x06
            case utcTime = 0x17
            case sequence = 0x30
            case set = 0x31
            case subjectKeyIdentifier = 0x80
            case context0 = 0xA0
            case crls = 0xA1
            case extensions = 0xA3

            static let version = Tag.context0
        }

        struct Element {
            let tag: UInt8
            let encoding: ArraySlice<UInt8>
            let content: DERReader
        }

        private(set) var bytes: ArraySlice<UInt8>

        var string: String {
            String(decoding: bytes, as: UTF8.self)
        }

        init(_ data: Data) {
            bytes = [UInt8](data)[...]
        }

        private init(bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
        }

        mutating func next(_ tag: Tag? = nil) -> DERReader? {
            nextElement(tag)?.content
        }

        mutating func nextElement(_ expected: Tag? = nil) -> Element? {
            if let expected, bytes.first != expected.rawValue { return nil }
            var remaining = bytes
            guard let header = Self.readHeader(from: &remaining) else { return nil }
            let content: ArraySlice<UInt8>
            if let length = header.length {
                content = remaining.prefix(length)
                remaining = remaining.dropFirst(length)
            } else {
                let start = remaining.startIndex
                var depth = 1
                while depth > 0 {
                    if remaining.starts(with: [0, 0]) {
                        remaining = remaining.dropFirst(2)
                        depth -= 1
                        continue
                    }
                    guard let child = Self.readHeader(from: &remaining) else { return nil }
                    if let length = child.length {
                        remaining = remaining.dropFirst(length)
                    } else {
                        depth += 1
                    }
                }
                content = bytes[start ..< remaining.startIndex - 2]
            }
            let encoding = bytes[..<remaining.startIndex]
            bytes = remaining
            return Element(tag: header.tag, encoding: encoding, content: DERReader(bytes: content))
        }

        private static func readHeader(from bytes: inout ArraySlice<UInt8>) -> (tag: UInt8, length: Int?)? {
            guard let tag = bytes.popFirst(), tag != 0, tag & 0x1F != 0x1F,
                  var length = bytes.popFirst().map(Int.init)
            else { return nil }
            if length == 0x80 {
                guard tag & 0x20 != 0 else { return nil }
                return (tag, nil)
            }
            if length > 0x80 {
                let count = length & 0x7F
                guard count <= 4, bytes.count >= count else { return nil }
                length = bytes.prefix(count).reduce(0) { $0 << 8 | Int($1) }
                bytes = bytes.dropFirst(count)
            }
            guard bytes.count >= length else { return nil }
            return (tag, length)
        }
    }
#endif
