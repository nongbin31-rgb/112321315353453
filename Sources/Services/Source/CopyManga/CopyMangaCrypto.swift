import CommonCrypto
import Foundation

/// 拷贝漫画 AES-CBC 加密载荷解码器（兼容移动端明文 JSON 与加密字符串 results）
public enum CopyMangaCrypto {
    /// 常见网页/接口回退密钥列表
    public static let fallbackKeys: [String] = [
        "xxxmanga.woo.key",
        "mangacopy.woo.key",
    ]

    /// 从脚本中提取动态密钥变量（如 `var dio = "..."`）
    public static func extractScriptString(html: String, variableName: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: variableName)
        let pattern = #"(?:var|let|const)\s+"# + escaped + #"\s*=\s*(['"])(.*?)\1"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: nsRange),
              match.numberOfRanges >= 3,
              let valRange = Range(match.range(at: 2), in: html) else {
            return nil
        }
        let trimmed = html[valRange].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 解开外层接口 JSON 的 `results` 字段（若为加密字符串则自动尝试解密）
    public static func unwrapResults(from envelope: [String: Any], customKey: String? = nil) throws -> Any {
        guard let rawResults = envelope["results"] else {
            throw MangaSourceError.decodingFailed("拷贝漫画响应缺少 results 字段")
        }
        if let encrypted = rawResults as? String {
            var candidateKeys: [String] = []
            if let customKey, !customKey.isEmpty {
                candidateKeys.append(customKey)
            }
            for k in fallbackKeys where !candidateKeys.contains(k) {
                candidateKeys.append(k)
            }
            var lastError: Error?
            for key in candidateKeys {
                do {
                    return try decodeEncryptedValue(encrypted, keyText: key)
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? MangaSourceError.decodingFailed("拷贝漫画加密响应解密失败")
        }
        return rawResults
    }

    /// 解码前 16 字节 UTF-8 IV + 十六进制 AES-CBC 密文（PKCS#7 Padding）
    public static func decodeEncryptedValue(_ encryptedValue: String, keyText: String) throws -> Any {
        let trimmed = encryptedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 32 else {
            throw MangaSourceError.decodingFailed("拷贝漫画密文长度不足")
        }

        let keyData = Data(keyText.utf8)
        guard keyData.count == kCCKeySizeAES128
            || keyData.count == kCCKeySizeAES192
            || keyData.count == kCCKeySizeAES256 else {
            throw MangaSourceError.decodingFailed("拷贝漫画 AES 密钥长度无效")
        }

        let splitIdx = trimmed.index(trimmed.startIndex, offsetBy: 16)
        let ivText = String(trimmed[..<splitIdx])
        let hexCipher = String(trimmed[splitIdx...])

        let ivData = Data(ivText.utf8)
        guard ivData.count == kCCBlockSizeAES128 else {
            throw MangaSourceError.decodingFailed("拷贝漫画 AES IV 长度必须为 16 字节")
        }

        let cipherData = try decodeHex(hexCipher)
        guard !cipherData.isEmpty, cipherData.count % kCCBlockSizeAES128 == 0 else {
            throw MangaSourceError.decodingFailed("拷贝漫画 AES 密文块长度无效")
        }

        let outCapacity = cipherData.count + kCCBlockSizeAES128
        var outBuffer = Data(count: outCapacity)
        var numBytesDecrypted: size_t = 0

        let status = outBuffer.withUnsafeMutableBytes { outPtr in
            cipherData.withUnsafeBytes { cipherPtr in
                ivData.withUnsafeBytes { ivPtr in
                    keyData.withUnsafeBytes { keyPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            keyData.count,
                            ivPtr.baseAddress,
                            cipherPtr.baseAddress,
                            cipherData.count,
                            outPtr.baseAddress,
                            outCapacity,
                            &numBytesDecrypted
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else {
            throw MangaSourceError.decodingFailed("拷贝漫画 AES-CBC 解密失败 (\(status))")
        }

        let plainData = outBuffer.prefix(numBytesDecrypted)
        return try JSONSerialization.jsonObject(with: plainData, options: [.fragmentsAllowed])
    }

    private static func decodeHex(_ hex: String) throws -> Data {
        let chars = Array(hex.utf8)
        guard !chars.isEmpty, chars.count % 2 == 0 else {
            throw MangaSourceError.decodingFailed("拷贝漫画密文非有效十六进制串")
        }
        var bytes = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = hexNibble(chars[i]), let lo = hexNibble(chars[i + 1]) else {
                throw MangaSourceError.decodingFailed("拷贝漫画密文含非法十六进制字符")
            }
            bytes.append((hi << 4) | lo)
            i += 2
        }
        return bytes
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 48...57:
            return ascii - 48
        case 65...70:
            return ascii - 55
        case 97...102:
            return ascii - 87
        default:
            return nil
        }
    }
}
