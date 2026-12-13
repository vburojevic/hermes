#!/usr/bin/env python3
"""Build-time voice overlays for HermesNext (keeps upstream Git tree untouched)."""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def warning(message):
    print(f"::warning::HermesNext voice overlay: {message}", file=sys.stderr)


def apply_chinese_voice_barge_in(root):
    """Fix TalkEars Chinese voice barge-in (CJK filler false positive, CJK content weight, Chinese stop & backchannel words)."""
    target = root / "Packages/HermesKit/Sources/HermesKit/Voice/TalkEars.swift"
    if not target.is_file():
        warning("chinese voice barge-in: TalkEars.swift missing; keeping upstream")
        return False
    original = target.read_text()
    patches = [
        (
            "        if content.count >= 2, voice >= (untimed ? tuning.voiceForUntimedWords : tuning.voiceForWords) {",
            "        if Self.contentUnits(content) >= 2, voice >= (untimed ? tuning.voiceForUntimedWords : tuning.voiceForWords) {",
        ),
        (
            "    public static func isStopPhrase(_ words: String) -> Bool {\n"
            "        let said = Self.words(words)\n"
            "        guard !said.isEmpty, said.count <= 4 else { return false }\n"
            "        return stops.contains { stop in\n"
            "            guard said.count >= stop.count else { return false }\n"
            "            return (0...(said.count - stop.count)).contains { Array(said[$0..<$0 + stop.count]) == stop }\n"
            "        }\n"
            "    }",
            "    public static func isStopPhrase(_ words: String) -> Bool {\n"
            "        let said = Self.words(words)\n"
            "        if !said.isEmpty, said.count <= 4, stops.contains(where: { stop in\n"
            "            guard said.count >= stop.count else { return false }\n"
            "            return (0...(said.count - stop.count)).contains { Array(said[$0..<$0 + stop.count]) == stop }\n"
            "        }) {\n"
            "            return true\n"
            "        }\n"
            "        return isChineseStopPhrase(words)\n"
            "    }\n\n"
            "    private static func containsCJK(_ text: String) -> Bool {\n"
            "        text.unicodeScalars.contains { scalar in\n"
            "            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)\n"
            "        }\n"
            "    }\n\n"
            "    private static func contentUnits(_ words: [String]) -> Int {\n"
            "        words.reduce(0) { total, word in\n"
            "            let cjkCount = word.unicodeScalars.filter {\n"
            "                (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)\n"
            "            }.count\n"
            "            return total + (cjkCount > 0 ? cjkCount : 1)\n"
            "        }\n"
            "    }\n\n"
            "    private static let zhStops: [String] = [\n"
            '        "打断一下", "先停一下", "停一下", "等一下", "等一等", "别说了", "先别说",\n'
            '        "停下", "停止", "暂停", "等等", "稍等", "打断", "闭嘴", "安静", "够了", "停",\n'
            "    ]\n\n"
            "    private static func isChineseStopPhrase(_ words: String) -> Bool {\n"
            '        guard containsCJK(words), !words.contains("?"), !words.contains("？") else { return false }\n'
            '        let compact = SpokenAnswers.normalized(words).replacingOccurrences(of: " ", with: "")\n'
            "        guard !compact.isEmpty, compact.count <= 6 else { return false }\n"
            "        return zhStops.contains(compact)\n"
            "    }",
        ),
        (
            "    static func isFiller(_ word: String) -> Bool {\n"
            '        !word.contains { "aeiou".contains($0) || $0.isNumber }\n'
            "    }\n\n"
            "    /// Said to show you're listening, not to take a turn.\n"
            "    static let backchannels: Set<String> = [\n"
            '        "mm", "mmm", "mhm", "mmhm", "mmhmm", "hm", "hmm", "uh", "um", "uhhuh", "uhuh", "huh", "yeah", "yep", "yes", "ya", "ok",\n'
            '        "okay", "right", "sure", "cool", "nice", "great", "wow", "oh", "ah", "aha", "i", "see", "got", "it", "alright", "true",\n'
            '        "exactly", "totally", "really", "yup", "fine", "good", "mmh", "mh", "hmhm", "mhmm", "hmm", "mmmm",\n'
            "    ]",
            "    static func isFiller(_ word: String) -> Bool {\n"
            "        if containsCJK(word) { return false }\n"
            '        return !word.contains { "aeiou".contains($0) || $0.isNumber }\n'
            "    }\n\n"
            "    /// Said to show you're listening, not to take a turn.\n"
            "    static let backchannels: Set<String> = [\n"
            '        "mm", "mmm", "mhm", "mmhm", "mmhmm", "hm", "hmm", "uh", "um", "uhhuh", "uhuh", "huh", "yeah", "yep", "yes", "ya", "ok",\n'
            '        "okay", "right", "sure", "cool", "nice", "great", "wow", "oh", "ah", "aha", "i", "see", "got", "it", "alright", "true",\n'
            '        "exactly", "totally", "really", "yup", "fine", "good", "mmh", "mh", "hmhm", "mhmm", "hmm", "mmmm",\n'
            '        "嗯", "嗯嗯", "哦", "哦哦", "啊", "好", "好的", "行", "对", "对对", "是的", "明白", "了解", "知道了", "收到",\n'
            "    ]",
        ),
    ]
    updated = original
    for expected, replacement in patches:
        if updated.count(expected) != 1:
            warning("chinese voice barge-in: anchor changed; keeping upstream")
            return False
        updated = updated.replace(expected, replacement, 1)
    target.write_text(updated)
    return True


def apply(root):
    return {
        "chinese_voice_barge_in": apply_chinese_voice_barge_in(root),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()
    result = apply(ROOT)
    print(json.dumps(result))
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
