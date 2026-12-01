import Foundation

/// 漫画柜章节解析后的图片清单与签名参数
public struct ManhuaguiChapterData: Sendable {
    public let files: [String]
    public let path: String
    public let expires: Int?
    public let signature: String?

    public static let defaultImageHost = "us1.hamreus.com"

    public static let candidateImageHosts: [String] = [
        "us1.hamreus.com",
        "i.hamreus.com",
        "us2.hamreus.com",
        "us3.hamreus.com",
        "eu.hamreus.com",
        "eu1.hamreus.com",
        "eu2.hamreus.com",
    ]

    public func buildImageURLs(preferredHost: String = defaultImageHost) -> [String] {
        guard !files.isEmpty, !path.isEmpty else { return [] }
        var queryParts: [String] = []
        if let expires {
            queryParts.append("e=\(expires)")
        }
        if let signature, !signature.isEmpty {
            let encodedSig = Self.encodeQueryComponent(signature)
            queryParts.append("m=\(encodedSig)")
        }
        let querySuffix = queryParts.isEmpty ? "" : "?\(queryParts.joined(separator: "&"))"
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let baseURL = "https://\(preferredHost)\(normalizedPath)"
        return files.map { file in
            let cleanFile = file.hasPrefix("/") ? String(file.dropFirst()) : file
            return "\(baseURL)\(cleanFile)\(querySuffix)"
        }
    }

    private static func encodeQueryComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// 漫画柜 JS Packer + LZString Base64 解码器（同时支持章节图片脚本还原与详情页 __VIEWSTATE 隐藏目录解锁）
public enum ManhuaguiDecoder {
    private static let base62Alphabet: [Character] = Array(
        "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    )

    private static let base64ReverseTable: [UInt16: Int] = {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".utf16)
        var map: [UInt16: Int] = [:]
        for (idx, code) in chars.enumerated() {
            map[code] = idx
        }
        return map
    }()

    private static let dimensionsRegex = try! NSRegularExpression(
        pattern: #"'\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*'"#,
        options: []
    )

    private static let identifierTokenRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9_]+"#,
        options: []
    )

    /// 从漫画柜章节 HTML 解出图片列表与签名
    public static func decodeChapterHTML(_ html: String) -> ManhuaguiChapterData? {
        guard let unpacked = unpackChapterScript(html) else {
            return nil
        }

        // 定位 SMH.imgData({...}) 中的 JSON 对象边界
        let searchBase: Substring
        if let imgDataRange = unpacked.range(of: "SMH.imgData(") ?? unpacked.range(of: "imgData(") {
            searchBase = unpacked[imgDataRange.upperBound...]
        } else {
            searchBase = unpacked[...]
        }

        guard let objStart = searchBase.firstIndex(of: "{"),
              let closeCall = searchBase.range(of: "})", range: objStart..<searchBase.endIndex) else {
            return nil
        }
        let jsonEnd = searchBase.index(after: closeCall.lowerBound)
        let jsonSlice = String(searchBase[objStart..<jsonEnd])

        guard let jsonData = jsonSlice.data(using: .utf8),
              let rawConfig = (try? JSONSerialization.jsonObject(with: jsonData, options: [])) as? [String: Any],
              let rawFiles = rawConfig["files"] as? [Any] else {
            return nil
        }

        let files = rawFiles.compactMap { item -> String? in
            guard let str = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else {
                return nil
            }
            return str
        }
        let path = (rawConfig["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !files.isEmpty, !path.isEmpty else {
            return nil
        }

        var expires: Int?
        var signature: String?
        if let sl = rawConfig["sl"] as? [String: Any] {
            if let eNum = sl["e"] as? NSNumber {
                expires = eNum.intValue
            } else if let eStr = sl["e"] as? String {
                expires = Int(eStr)
            }
            signature = (sl["m"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return ManhuaguiChapterData(
            files: files,
            path: path,
            expires: expires,
            signature: signature
        )
    }

    /// 还原 Dean Edwards `function(p,a,c,k,e,d)` 压缩脚本
    public static func unpackChapterScript(_ html: String) -> String? {
        guard let funcRange = html.range(of: "function(p,a,c,k,e,d)")
                ?? html.range(of: "function(p,a,c,k,e,r)") else {
            return nil
        }

        let payloadPrefix = "}('"
        guard let prefixRange = html.range(of: payloadPrefix, range: funcRange.upperBound..<html.endIndex) else {
            return nil
        }
        let payloadStart = prefixRange.upperBound
        let tailString = String(html[payloadStart...])
        let tailNSRange = NSRange(tailString.startIndex..<tailString.endIndex, in: tailString)

        guard let dimMatch = dimensionsRegex.firstMatch(in: tailString, options: [], range: tailNSRange),
              dimMatch.numberOfRanges >= 3,
              let fullMatchRange = Range(dimMatch.range(at: 0), in: tailString),
              let baseRange = Range(dimMatch.range(at: 1), in: tailString),
              let countRange = Range(dimMatch.range(at: 2), in: tailString),
              let radix = Int(tailString[baseRange]),
              radix >= 2, radix <= 62,
              let count = Int(tailString[countRange]),
              count > 0 else {
            return nil
        }

        let packed = String(tailString[..<fullMatchRange.lowerBound])
        let afterDimensions = tailString[fullMatchRange.upperBound...]

        let lzEndRange = afterDimensions.range(of: "'['")
        let sglcEndRange = afterDimensions.range(of: "']['\\x73\\x70\\x6c\\x69\\x63']")
        let plainEndRange = afterDimensions.range(of: "'.split('|')")

        var chosenEnd: String.Index?
        var useLZ = false

        for candidate in [lzEndRange?.lowerBound, sglcEndRange?.lowerBound] {
            if let c = candidate {
                if chosenEnd == nil || c < chosenEnd! {
                    chosenEnd = c
                    useLZ = true
                }
            }
        }
        if let p = plainEndRange?.lowerBound {
            if chosenEnd == nil || p < chosenEnd! {
                chosenEnd = p
                useLZ = false
            }
        }

        guard let keysEnd = chosenEnd else { return nil }
        let rawKeysText = String(afterDimensions[..<keysEnd])

        let keys: [String]
        if useLZ, let decompressed = decompressFromBase64(rawKeysText), !decompressed.isEmpty {
            keys = decompressed.components(separatedBy: "|")
        } else if let decompressed = decompressFromBase64(rawKeysText), decompressed.contains("|") {
            keys = decompressed.components(separatedBy: "|")
        } else {
            keys = rawKeysText.components(separatedBy: "|")
        }

        var dictionary: [String: String] = [:]
        dictionary.reserveCapacity(count)
        for idx in 0..<count {
            let token = encodeBaseN(idx, radix: radix)
            let replacement = idx < keys.count ? keys[idx] : ""
            dictionary[token] = replacement.isEmpty ? token : replacement
        }

        let nsPacked = packed as NSString
        let fullRange = NSRange(location: 0, length: nsPacked.length)
        let matches = identifierTokenRegex.matches(in: packed, options: [], range: fullRange)
        if matches.isEmpty { return packed }

        let output = NSMutableString(capacity: nsPacked.length * 2)
        var cursor = 0
        for m in matches {
            let r = m.range
            if r.location > cursor {
                output.append(nsPacked.substring(with: NSRange(location: cursor, length: r.location - cursor)))
            }
            let word = nsPacked.substring(with: r)
            output.append(dictionary[word] ?? word)
            cursor = r.location + r.length
        }
        if cursor < nsPacked.length {
            output.append(nsPacked.substring(from: cursor))
        }
        return output as String
    }

    private static func encodeBaseN(_ value: Int, radix: Int) -> String {
        if value == 0 { return "0" }
        var cur = value
        var chars: [Character] = []
        while cur > 0 {
            chars.append(base62Alphabet[cur % radix])
            cur /= radix
        }
        return String(chars.reversed())
    }

    /// 纯原生 UTF-16 等价 LZString Base64 解压（与 JavaScript `LZString.decompressFromBase64` 100% 一致）
    public static func decompressFromBase64(_ input: String) -> String? {
        let units = Array(input.utf16)
        guard !units.isEmpty else { return nil }

        return decompress(length: units.count, resetValue: 32) { idx in
            guard idx >= 0, idx < units.count else { return 0 }
            return base64ReverseTable[units[idx]] ?? 0
        }
    }

    private static func decompress(
        length: Int,
        resetValue: Int,
        getNextValue: (Int) -> Int
    ) -> String? {
        var dataVal = getNextValue(0)
        var dataPosition = resetValue
        var dataIndex = 1

        func readBits(_ bitCount: Int) -> Int {
            var bits = 0
            var power = 1
            let maxPower = 1 << bitCount
            while power != maxPower {
                let resb = dataVal & dataPosition
                dataPosition >>= 1
                if dataPosition == 0 {
                    dataPosition = resetValue
                    dataVal = getNextValue(dataIndex)
                    dataIndex += 1
                }
                if resb > 0 {
                    bits |= power
                }
                power <<= 1
            }
            return bits
        }

        let next = readBits(2)
        let firstUnit: UInt16
        switch next {
        case 0:
            firstUnit = UInt16(truncatingIfNeeded: readBits(8))
        case 1:
            firstUnit = UInt16(truncatingIfNeeded: readBits(16))
        case 2:
            return ""
        default:
            return nil
        }

        var dictionary: [[UInt16]] = [[0], [1], [2], [firstUnit]]
        var enlargeIn = 4
        var numBits = 3
        var w: [UInt16] = [firstUnit]
        var result: [UInt16] = [firstUnit]
        result.reserveCapacity(max(256, length))

        while true {
            if dataIndex > length + 1 {
                return ""
            }
            var c = readBits(numBits)
            switch c {
            case 0:
                dictionary.append([UInt16(truncatingIfNeeded: readBits(8))])
                c = dictionary.count - 1
                enlargeIn -= 1
            case 1:
                dictionary.append([UInt16(truncatingIfNeeded: readBits(16))])
                c = dictionary.count - 1
                enlargeIn -= 1
            case 2:
                return String(utf16CodeUnits: result, count: result.count)
            default:
                break
            }

            if enlargeIn == 0 {
                enlargeIn = 1 << numBits
                numBits += 1
            }

            let entry: [UInt16]
            if c < dictionary.count {
                entry = dictionary[c]
            } else if c == dictionary.count, let wFirst = w.first {
                var constructed = w
                constructed.append(wFirst)
                entry = constructed
            } else {
                return nil
            }

            result.append(contentsOf: entry)
            if let entryFirst = entry.first {
                var newDictEntry = w
                newDictEntry.append(entryFirst)
                dictionary.append(newDictEntry)
            }
            enlargeIn -= 1
            w = entry

            if enlargeIn == 0 {
                enlargeIn = 1 << numBits
                numBits += 1
            }
        }
    }
}
