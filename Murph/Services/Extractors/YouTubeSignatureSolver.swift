import Foundation
import JavaScriptCore

/// Decodes YouTube `signatureCipher` signatures and `n`-parameter throttling tokens
/// using Apple's built-in JavaScriptCore in interpreter mode (zero JIT required).
final class YouTubeSignatureSolver {
    static let shared = YouTubeSignatureSolver()

    private var cachedPlayerURL: String?
    private var cachedPlayerJS: String?
    private let cacheLock = NSLock()

    private init() {}

    func fetchPlayerJS(watchHTML: String?) async -> String? {
        guard let html = watchHTML,
              let relPath = ExtractorHTTP.firstRegexMatch(
                in: html,
                pattern: #"(/s/player/[a-zA-Z0-9_-]+/player_ias\.vflset/[^"]+/base\.js)"#
              ) ?? ExtractorHTTP.firstRegexMatch(
                in: html,
                pattern: #"(/s/player/[a-zA-Z0-9_-]+/[^"]+/base\.js)"#
              ) else {
            return cachedJS()
        }

        let fullURLString = "https://www.youtube.com\(relPath)"
        if let existing = cachedJS(for: fullURLString) {
            return existing
        }

        guard let url = URL(string: fullURLString),
              let (data, response) = try? await ExtractorHTTP.get(url: url, userAgent: ExtractorHTTP.desktopUserAgent),
              (200..<300).contains(response.statusCode),
              let js = String(data: data, encoding: .utf8),
              !js.isEmpty else {
            return nil
        }

        cacheLock.lock()
        cachedPlayerURL = fullURLString
        cachedPlayerJS = js
        cacheLock.unlock()
        return js
    }

    func resolveCipheredURL(cipherQuery: String, playerJS: String?) -> URL? {
        guard let params = parseQueryString(cipherQuery),
              let rawURLString = params["url"],
              var components = URLComponents(string: rawURLString) else {
            return nil
        }

        if let s = params["s"] {
            let sp = params["sp"] ?? "signature"
            if let playerJS, let deciphered = decipherSignature(s, playerJS: playerJS) {
                var items = components.queryItems ?? []
                items.removeAll { $0.name == sp }
                items.append(URLQueryItem(name: sp, value: deciphered))
                components.queryItems = items
            } else {
                // Without playerJS deciphering, signature-protected URLs return 403.
                return nil
            }
        }

        guard let intermediateURL = components.url else { return nil }
        return unthrottleNParam(in: intermediateURL, playerJS: playerJS)
    }

    func unthrottleNParam(in url: URL, playerJS: String?) -> URL {
        guard let playerJS,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var items = components.queryItems,
              let nIndex = items.firstIndex(where: { $0.name == "n" }),
              let nValue = items[nIndex].value,
              !nValue.isEmpty,
              let transformed = transformNParam(nValue, playerJS: playerJS),
              !transformed.isEmpty else {
            return url
        }

        items[nIndex] = URLQueryItem(name: "n", value: transformed)
        components.queryItems = items
        return components.url ?? url
    }

    private func decipherSignature(_ signature: String, playerJS: String) -> String? {
        guard let funcName = extractDecipherFunctionName(from: playerJS),
              let helperObj = extractDecipherBody(funcName: funcName, from: playerJS) else {
            return nil
        }

        guard let ctx = JSContext(virtualMachine: JSVirtualMachine()) else { return nil }
        ctx.evaluateScript(helperObj.helperJS)
        ctx.evaluateScript(helperObj.funcJS)
        guard let fn = ctx.objectForKeyedSubscript(funcName),
              let result = fn.call(withArguments: [signature]),
              result.isString else {
            return nil
        }
        return result.toString()
    }

    private func transformNParam(_ n: String, playerJS: String) -> String? {
        guard let funcName = extractNFunctionName(from: playerJS),
              let funcBody = extractNamedFunction(named: funcName, from: playerJS) else {
            return nil
        }
        guard let ctx = JSContext(virtualMachine: JSVirtualMachine()) else { return nil }
        ctx.evaluateScript("var _murphN = \(funcBody);")
        guard let fn = ctx.objectForKeyedSubscript("_murphN"),
              let result = fn.call(withArguments: [n]),
              result.isString else {
            return nil
        }
        let value = result.toString()
        if let value, !value.isEmpty, !value.hasPrefix("enhanced_except_") {
            return value
        }
        return nil
    }

    private func extractDecipherFunctionName(from js: String) -> String? {
        let patterns = [
            #"\b[cs]\s*&&\s*[adf]\.set\([^,]+\s*,\s*encodeURIComponent\(([a-zA-Z0-9$]+)\("#,
            #"\b[a-zA-Z0-9]+\s*&&\s*[a-zA-Z0-9]+\.set\([^,]+\s*,\s*encodeURIComponent\(([a-zA-Z0-9$]+)\("#,
            #"\bm=([a-zA-Z0-9$]{2,})\(decodeURIComponent\(h\.s\)\)"#,
            #"\b([a-zA-Z0-9$]{2,})\s*=\s*function\(\s*a\s*\)\s*\{\s*a\s*=\s*a\.split\(\s*""\s*\)"#,
            #"(["'])signature\1\s*,\s*([a-zA-Z0-9$]+)\("#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)) {
                let groupIndex = match.numberOfRanges > 2 ? 2 : 1
                if let range = Range(match.range(at: groupIndex), in: js) {
                    return String(js[range])
                }
            }
        }
        return nil
    }

    private func extractDecipherBody(funcName: String, from js: String) -> (funcJS: String, helperJS: String)? {
        let escaped = NSRegularExpression.escapedPattern(for: funcName)
        let funcPatterns = [
            #"(?:\bvar\s+|\b)#(escaped)\s*=\s*function\(([a-zA-Z0-9_,]+)\)\{(.*?)\};"#.replacingOccurrences(of: "#(escaped)", with: escaped),
            #"function\s+#(escaped)\(([a-zA-Z0-9_,]+)\)\{(.*?)\}"#.replacingOccurrences(of: "#(escaped)", with: escaped)
        ]

        var matchedArgs: String?
        var matchedBody: String?
        for pattern in funcPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
               let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
               match.numberOfRanges > 2,
               let aRange = Range(match.range(at: 1), in: js),
               let bRange = Range(match.range(at: 2), in: js) {
                matchedArgs = String(js[aRange])
                matchedBody = String(js[bRange])
                break
            }
        }
        guard let args = matchedArgs, let body = matchedBody else { return nil }

        // Extract helper object referenced inside the decipher function body (e.g. `ab.cd(a,3)`).
        guard let helperName = ExtractorHTTP.firstRegexMatch(in: body, pattern: #"([a-zA-Z0-9$]{2})\.[a-zA-Z0-9$]{2}\("#) else {
            return (funcJS: "function \(funcName)(\(args)){\(body)}", helperJS: "")
        }
        let escapedHelper = NSRegularExpression.escapedPattern(for: helperName)
        let helperPattern = #"var\s+\#(escapedHelper)\s*=\s*\{.*?\};"#
        let helperJS: String
        if let regex = try? NSRegularExpression(pattern: helperPattern, options: [.dotMatchesLineSeparators]),
           let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
           let range = Range(match.range(at: 0), in: js) {
            helperJS = String(js[range])
        } else if let obj = ExtractorHTTP.extractJSONObject(after: "var \(helperName)=", in: js) {
            helperJS = "var \(helperName)=\(obj);"
        } else {
            helperJS = ""
        }

        return (funcJS: "function \(funcName)(\(args)){\(body)}", helperJS: helperJS)
    }

    private func extractNFunctionName(from js: String) -> String? {
        let patterns = [
            #"\.get\("n"\)\)&&\(b=([a-zA-Z0-9$]+)(?:\[(\d+)\])?\([a-zA-Z0-9]\)"#,
            #"\.get\("n"\)\)\s*&&\s*\([a-zA-Z0-9]+\s*=\s*([a-zA-Z0-9$]+)(?:\[(\d+)\])?\("#,
            #"b=([a-zA-Z0-9$]+)\(b\);a\.set\("n",b\)"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
               let nameRange = Range(match.range(at: 1), in: js) {
                let rawName = String(js[nameRange])
                if match.numberOfRanges > 2,
                   match.range(at: 2).location != NSNotFound,
                   let idxRange = Range(match.range(at: 2), in: js),
                   let idx = Int(js[idxRange]) {
                    let escaped = NSRegularExpression.escapedPattern(for: rawName)
                    if let arrContent = ExtractorHTTP.firstRegexMatch(in: js, pattern: #"var\s+\#(escaped)\s*=\s*\[([^\]]+)\]"#) {
                        let parts = arrContent.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                        if idx < parts.count {
                            return parts[idx]
                        }
                    }
                }
                return rawName
            }
        }
        return nil
    }

    private func extractNamedFunction(named name: String, from js: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let markerRange = js.range(of: #"(?:var\s+)?\#(escaped)\s*=\s*function\("#, options: .regularExpression) else {
            return nil
        }
        guard let fnStart = js[markerRange].range(of: "function(")?.lowerBound else { return nil }
        guard let bodyStart = js[fnStart...].firstIndex(of: "{") else { return nil }

        var depth = 0
        var inString: Character?
        var escape = false
        var idx = bodyStart
        while idx < js.endIndex {
            let ch = js[idx]
            if let quote = inString {
                if escape {
                    escape = false
                } else if ch == "\\" {
                    escape = true
                } else if ch == quote {
                    inString = nil
                }
            } else {
                if ch == "\"" || ch == "'" {
                    inString = ch
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(js[fnStart...idx])
                    }
                }
            }
            idx = js.index(after: idx)
        }
        return nil
    }

    private func parseQueryString(_ query: String) -> [String: String]? {
        var components = URLComponents()
        components.query = query
        guard let items = components.queryItems, !items.isEmpty else { return nil }
        var map: [String: String] = [:]
        for item in items {
            map[item.name] = item.value ?? ""
        }
        return map
    }

    private func cachedJS(for url: String? = nil) -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let url {
            return cachedPlayerURL == url ? cachedPlayerJS : nil
        }
        return cachedPlayerJS
    }
}
