import Foundation

public struct LRCParseResult: Sendable, Equatable {
    public let lines: [LyricLine]
    public let offsetSeconds: Double
    public let isSynced: Bool

    public init(lines: [LyricLine], offsetSeconds: Double, isSynced: Bool) {
        self.lines = lines
        self.offsetSeconds = offsetSeconds
        self.isSynced = isSynced
    }
}

public enum LRCParser {
    private static let lrcTagPattern = #"\[(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
    private static let offsetPattern = #"^\[offset:([+-]?\d+)\]$"#
    private static let enhancedWordPattern = #"<(\d{1,3}):(\d{2})(?:[\.:](\d{1,3}))?>([^<]*)"#
    private static let yrcLinePattern = #"^\[(\d+),(\d+)\](.*)$"#
    private static let yrcWordPattern = #"\((\d+),(\d+),\d+\)([^\(]*)"#

    /// Strips UTF-8 BOM characters anywhere in the text so metadata tags and first lines parse cleanly.
    public static func stripBOM(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FEFF}", with: "")
    }

    /// Parses either NetEase `yrc` word-level format or standard / enhanced LRC.
    public static func parse(
        mainContent: String,
        translationContent: String? = nil,
        romanizationContent: String? = nil,
        trackKey: String = "",
        source: LyricsSourceKind = .local,
        sourceLabel: String = "",
        trackDuration: Double? = nil
    ) -> LyricDocument {
        let cleanedMain = stripBOM(mainContent)
        let parsedMain: LRCParseResult
        if looksLikeYRC(cleanedMain) {
            parsedMain = parseYRC(cleanedMain, trackDuration: trackDuration)
        } else {
            parsedMain = parseLRC(cleanedMain, trackDuration: trackDuration)
        }

        var mergedLines = parsedMain.lines
        if parsedMain.isSynced,
           let translationContent,
           !translationContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsedTrans = parseLRC(translationContent, trackDuration: trackDuration, inheritedOffset: parsedMain.offsetSeconds)
            // Ignore unsynced plain-text translations so forged timestamps never mismatch lines
            if parsedTrans.isSynced {
                mergedLines = mergeTranslations(mainLines: mergedLines, translationLines: parsedTrans.lines)
            }
        }

        if parsedMain.isSynced, let romanizationContent {
            let romanization = parseLRC(romanizationContent, trackDuration: trackDuration, inheritedOffset: parsedMain.offsetSeconds)
            if romanization.isSynced {
                mergedLines = mergeTimedText(
                    mainLines: mergedLines, secondaryLines: romanization.lines,
                    tolerance: 0.25, destination: \.romanization
                )
            }
        }
        return LyricDocument(
            trackKey: trackKey,
            source: source,
            sourceLabel: sourceLabel.isEmpty ? source.displayName : sourceLabel,
            lines: mergedLines,
            offsetFromFile: parsedMain.offsetSeconds,
            isSynced: parsedMain.isSynced
        )
    }

    public static func looksLikeYRC(_ content: String) -> Bool {
        let lines = stripBOM(content).components(separatedBy: .newlines)
        let yrcRegex = try? NSRegularExpression(pattern: yrcLinePattern)
        var matches = 0
        for raw in lines.prefix(30) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let yrcRegex else { continue }
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if yrcRegex.firstMatch(in: trimmed, range: range) != nil, trimmed.contains("(") {
                matches += 1
                if matches >= 2 { return true }
            }
        }
        return matches >= 1
    }

    public static func parseYRC(_ content: String, trackDuration: Double? = nil) -> LRCParseResult {
        guard
            let lineRegex = try? NSRegularExpression(pattern: yrcLinePattern),
            let wordRegex = try? NSRegularExpression(pattern: yrcWordPattern)
        else {
            return LRCParseResult(lines: [], offsetSeconds: 0, isSynced: false)
        }

        let cleaned = stripBOM(content)
        var lines: [LyricLine] = []
        for rawLine in cleaned.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("{") {
                continue
            }

            let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            guard let lineMatch = lineRegex.firstMatch(in: trimmed, range: fullRange),
                  let startRange = Range(lineMatch.range(at: 1), in: trimmed),
                  let durRange = Range(lineMatch.range(at: 2), in: trimmed),
                  let bodyRange = Range(lineMatch.range(at: 3), in: trimmed),
                  let startMs = Double(trimmed[startRange]),
                  let durMs = Double(trimmed[durRange])
            else {
                continue
            }

            let lineStart = startMs / 1000.0
            let lineEnd = (startMs + max(durMs, 100)) / 1000.0
            let body = String(trimmed[bodyRange])
            let bodyNSRange = NSRange(body.startIndex..<body.endIndex, in: body)
            let wordMatches = wordRegex.matches(in: body, range: bodyNSRange)

            var words: [LyricWord] = []
            var assembledText = ""
            for wm in wordMatches {
                guard let wsRange = Range(wm.range(at: 1), in: body),
                      let wdRange = Range(wm.range(at: 2), in: body),
                      let wtRange = Range(wm.range(at: 3), in: body),
                      let wsMs = Double(body[wsRange]),
                      let wdMs = Double(body[wdRange])
                else {
                    continue
                }
                let piece = String(body[wtRange])
                assembledText += piece
                if !piece.isEmpty {
                    words.append(LyricWord(
                        startTime: wsMs / 1000.0,
                        duration: max(wdMs / 1000.0, 0.03),
                        text: piece
                    ))
                }
            }

            let finalText = assembledText.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalText.isEmpty {
                continue
            }

            lines.append(LyricLine(
                id: String(format: "yrc_%.3f_%d", lineStart, lines.count),
                startTime: lineStart,
                endTime: lineEnd,
                text: finalText,
                translation: nil,
                words: words
            ))
        }

        lines.sort { $0.startTime < $1.startTime }
        lines = finalizeEndTimes(lines, trackDuration: trackDuration)
        return LRCParseResult(lines: lines, offsetSeconds: 0, isSynced: !lines.isEmpty)
    }

    public static func parseLRC(_ content: String, trackDuration: Double? = nil) -> LRCParseResult {
        parseLRC(content, trackDuration: trackDuration, inheritedOffset: 0)
    }

    private static func parseLRC(_ content: String, trackDuration: Double?, inheritedOffset: Double) -> LRCParseResult {
        guard
            let tagRegex = try? NSRegularExpression(pattern: lrcTagPattern),
            let offsetRegex = try? NSRegularExpression(pattern: offsetPattern, options: [.caseInsensitive]),
            let enhancedRegex = try? NSRegularExpression(pattern: enhancedWordPattern)
        else {
            return LRCParseResult(lines: [], offsetSeconds: 0, isSynced: false)
        }

        let cleaned = stripBOM(content)
        let rawLines = cleaned.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let offsetSeconds = rawLines.reversed().lazy.compactMap { line -> Double? in
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = offsetRegex.firstMatch(in: line, range: range),
                  let valueRange = Range(match.range(at: 1), in: line),
                  let milliseconds = Double(line[valueRange]), milliseconds.isFinite else { return nil }
            return milliseconds / 1000
        }.first ?? inheritedOffset
        var timedLines: [LyricLine] = []
        var plainLines: [String] = []

        for trimmed in rawLines where !trimmed.isEmpty {
            let fullNSRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

            let tagMatches = tagRegex.matches(in: trimmed, range: fullNSRange)
            if tagMatches.isEmpty {
                if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                    continue
                }
                plainLines.append(trimmed)
                continue
            }

            var timestamps: [Double] = []
            for match in tagMatches {
                if let t = extractTimestamp(from: trimmed, match: match) {
                    timestamps.append(t)
                }
            }

            guard let lastTag = tagMatches.last,
                  let lastRange = Range(lastTag.range, in: trimmed)
            else {
                continue
            }

            let remainder = String(trimmed[lastRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if remainder.isEmpty {
                continue
            }

            let primaryTimestamp = timestamps.first ?? 0
            let (cleanText, parsedWords) = parseEnhancedWords(
                from: remainder,
                lineStart: primaryTimestamp,
                regex: enhancedRegex
            )
            let finalText = cleanText.trimmingCharacters(in: .whitespacesAndNewlines)
            if finalText.isEmpty { continue }

            for (index, ts) in timestamps.enumerated() {
                let shiftedStart = max(0, ts + offsetSeconds)
                let wordsForTimestamp: [LyricWord]
                if !parsedWords.isEmpty {
                    let baseDelta = shiftedStart - primaryTimestamp
                    wordsForTimestamp = parsedWords.map { word in
                        LyricWord(
                            startTime: max(0, word.startTime + baseDelta),
                            duration: word.duration,
                            text: word.text
                        )
                    }
                } else {
                    wordsForTimestamp = []
                }

                timedLines.append(LyricLine(
                    id: String(format: "lrc_%.3f_%d_%d", shiftedStart, timedLines.count, index),
                    startTime: shiftedStart,
                    endTime: shiftedStart,
                    text: finalText,
                    translation: nil,
                    words: wordsForTimestamp
                ))
            }
        }

        if !timedLines.isEmpty {
            timedLines.sort { $0.startTime < $1.startTime }
            timedLines = finalizeEndTimes(timedLines, trackDuration: trackDuration)
            return LRCParseResult(lines: timedLines, offsetSeconds: offsetSeconds, isSynced: true)
        }

        if !plainLines.isEmpty {
            // Unsynced plain-text lyrics: do not forge fake playback timestamps
            let staticLines = plainLines.enumerated().map { idx, text in
                LyricLine(
                    id: "plain_\(idx)",
                    startTime: 0,
                    endTime: 0,
                    text: text
                )
            }
            return LRCParseResult(lines: staticLines, offsetSeconds: 0, isSynced: false)
        }

        return LRCParseResult(lines: [], offsetSeconds: offsetSeconds, isSynced: false)
    }

    public static func mergeTranslations(
        mainLines: [LyricLine],
        translationLines: [LyricLine],
        tolerance: Double = 0.25
    ) -> [LyricLine] {
        mergeTimedText(mainLines: mainLines, secondaryLines: translationLines,
                       tolerance: tolerance, destination: \.translation)
    }

    private static func mergeTimedText(
        mainLines: [LyricLine], secondaryLines: [LyricLine], tolerance: Double,
        destination: WritableKeyPath<LyricLine, String?>
    ) -> [LyricLine] {
        guard !mainLines.isEmpty, !secondaryLines.isEmpty else {
            return mainLines
        }

        var result = mainLines
        var usedTransIndices = Set<Int>()

        for i in result.indices {
            let targetTime = result[i].startTime
            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude

            for (tIdx, tLine) in secondaryLines.enumerated() {
                if usedTransIndices.contains(tIdx) { continue }
                let delta = abs(tLine.startTime - targetTime)
                if delta <= tolerance && delta < bestDelta {
                    bestDelta = delta
                    bestIndex = tIdx
                }
            }

            if let matchIdx = bestIndex {
                let candidateText = secondaryLines[matchIdx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidateText.isEmpty && (destination == \.romanization || candidateText != result[i].text) {
                    result[i][keyPath: destination] = candidateText
                    usedTransIndices.insert(matchIdx)
                }
            }
        }

        return result
    }

    private static func extractTimestamp(from string: String, match: NSTextCheckingResult) -> Double? {
        guard let minRange = Range(match.range(at: 1), in: string),
              let secRange = Range(match.range(at: 2), in: string),
              let minutes = Double(string[minRange]),
              let seconds = Double(string[secRange])
        else {
            return nil
        }

        var fraction: Double = 0
        if match.range(at: 3).location != NSNotFound,
           let fracRange = Range(match.range(at: 3), in: string) {
            let fracStr = String(string[fracRange])
            if let fracVal = Double(fracStr) {
                switch fracStr.count {
                case 1: fraction = fracVal / 10.0
                case 2: fraction = fracVal / 100.0
                default: fraction = fracVal / 1000.0
                }
            }
        }

        return minutes * 60.0 + seconds + fraction
    }

    private static func parseEnhancedWords(
        from text: String,
        lineStart: Double,
        regex: NSRegularExpression
    ) -> (cleanText: String, words: [LyricWord]) {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard !matches.isEmpty else {
            return (text, [])
        }

        var rawPairs: [(start: Double, text: String)] = []

        // Preserve any leading prefix text appearing before the first `<mm:ss.xx>` tag
        if let firstMatch = matches.first,
           let firstTagRange = Range(firstMatch.range, in: text),
           firstTagRange.lowerBound > text.startIndex {
            let prefix = String(text[text.startIndex..<firstTagRange.lowerBound])
            if !prefix.trimmingCharacters(in: .whitespaces).isEmpty {
                rawPairs.append((lineStart, prefix))
            }
        }

        for match in matches {
            guard let ts = extractTimestamp(from: text, match: match),
                  let wordRange = Range(match.range(at: 4), in: text)
            else {
                continue
            }
            let chunk = String(text[wordRange])
            if !chunk.isEmpty {
                rawPairs.append((ts, chunk))
            }
        }

        guard !rawPairs.isEmpty else {
            return (text, [])
        }

        var words: [LyricWord] = []
        var clean = ""
        for idx in rawPairs.indices {
            let current = rawPairs[idx]
            let nextStart = (idx + 1 < rawPairs.count) ? rawPairs[idx + 1].start : (current.start + 0.45)
            let duration = max(0.05, nextStart - current.start)
            words.append(LyricWord(startTime: current.start, duration: duration, text: current.text))
            clean += current.text
        }
        return (clean, words)
    }

    private static func finalizeEndTimes(_ input: [LyricLine], trackDuration: Double?) -> [LyricLine] {
        guard !input.isEmpty else { return [] }
        var lines = input
        for i in lines.indices {
            let existingEnd = lines[i].endTime
            let wordEnd = lines[i].words.last?.endTime ?? 0
            let nextStart: Double? = (i + 1 < lines.count) ? lines[i + 1].startTime : nil

            if existingEnd > lines[i].startTime + 0.1 {
                if let nextStart {
                    if existingEnd > nextStart {
                        lines[i].endTime = max(lines[i].startTime + 0.2, nextStart)
                    }
                } else if let trackDuration, trackDuration > lines[i].startTime + 0.1 {
                    lines[i].endTime = min(existingEnd, trackDuration)
                }
            } else if let nextStart {
                let candidate = max(lines[i].startTime + 0.35, nextStart)
                lines[i].endTime = max(candidate, min(wordEnd, nextStart))
            } else {
                let fallbackEnd = max(wordEnd, lines[i].startTime + 4.5)
                if let trackDuration, trackDuration > lines[i].startTime + 0.1 {
                    lines[i].endTime = min(trackDuration, fallbackEnd)
                } else {
                    lines[i].endTime = fallbackEnd
                }
            }
        }
        return lines
    }
}
