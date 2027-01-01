import Foundation

/// OCR languages and which engine reads each best: Vision where Apple supports the language,
/// Tesseract for the rest, with Tesseract's language data downloaded on demand (item 2).
public struct OCRLanguage: Equatable, Hashable, Sendable, Identifiable {
    /// Tesseract's code (e.g. "eng", "urd"); also our id.
    public var id: String
    public var name: String
    /// Vision's code when Vision reads it (e.g. "en-US").
    public var vision: String?
    /// Written right to left.
    public var rightToLeft = false

    public init(_ id: String, _ name: String, vision: String? = nil, rtl: Bool = false) {
        self.id = id; self.name = name; self.vision = vision; self.rightToLeft = rtl
    }
}

public enum OCRLanguages {
    /// The languages offered. Vision codes are the ones macOS 14 lists; `availableVision` trims to what this Mac has.
    public static let all: [OCRLanguage] = [
        .init("eng", "English", vision: "en-US"), .init("fra", "French", vision: "fr-FR"), .init("deu", "German", vision: "de-DE"),
        .init("spa", "Spanish", vision: "es-ES"), .init("ita", "Italian", vision: "it-IT"), .init("por", "Portuguese", vision: "pt-BR"),
        .init("nld", "Dutch", vision: "nl-NL"), .init("swe", "Swedish", vision: "sv-SE"), .init("dan", "Danish", vision: "da-DK"),
        .init("nor", "Norwegian", vision: "no-NO"), .init("pol", "Polish", vision: "pl-PL"), .init("ces", "Czech", vision: "cs-CZ"),
        .init("ron", "Romanian", vision: "ro-RO"), .init("tur", "Turkish", vision: "tr-TR"), .init("ind", "Indonesian", vision: "id-ID"),
        .init("msa", "Malay", vision: "ms-MY"), .init("vie", "Vietnamese", vision: "vi-VT"), .init("tha", "Thai", vision: "th-TH"),
        .init("rus", "Russian", vision: "ru-RU"), .init("ukr", "Ukrainian", vision: "uk-UA"),
        .init("ara", "Arabic", vision: "ar-SA", rtl: true),
        .init("chi_sim", "Chinese (Simplified)", vision: "zh-Hans"), .init("chi_tra", "Chinese (Traditional)", vision: "zh-Hant"),
        .init("jpn", "Japanese", vision: "ja-JP"), .init("kor", "Korean", vision: "ko-KR"),
        // Tesseract only.
        .init("urd", "Urdu", rtl: true), .init("fas", "Persian", rtl: true), .init("heb", "Hebrew", rtl: true),
        .init("yid", "Yiddish", rtl: true), .init("pus", "Pashto", rtl: true), .init("snd", "Sindhi", rtl: true),
        .init("uig", "Uyghur", rtl: true), .init("div", "Dhivehi", rtl: true), .init("syr", "Syriac", rtl: true),
        .init("ell", "Greek"), .init("hin", "Hindi"), .init("mar", "Marathi"), .init("nep", "Nepali"), .init("san", "Sanskrit"),
        .init("ben", "Bengali"), .init("pan", "Punjabi (Gurmukhi)"), .init("guj", "Gujarati"), .init("ori", "Odia"),
        .init("tam", "Tamil"), .init("tel", "Telugu"), .init("kan", "Kannada"), .init("mal", "Malayalam"), .init("sin", "Sinhala"),
        .init("mya", "Burmese"), .init("khm", "Khmer"), .init("lao", "Lao"), .init("bod", "Tibetan"), .init("amh", "Amharic"),
        .init("tir", "Tigrinya"), .init("kat", "Georgian"), .init("hye", "Armenian"), .init("aze", "Azerbaijani"),
        .init("kaz", "Kazakh"), .init("uzb", "Uzbek"), .init("kir", "Kyrgyz"), .init("tgk", "Tajik"), .init("mon", "Mongolian"),
        .init("bul", "Bulgarian"), .init("srp", "Serbian (Cyrillic)"), .init("srp_latn", "Serbian (Latin)"), .init("hrv", "Croatian"),
        .init("bos", "Bosnian"), .init("slv", "Slovenian"), .init("slk", "Slovak"), .init("hun", "Hungarian"), .init("fin", "Finnish"),
        .init("est", "Estonian"), .init("lav", "Latvian"), .init("lit", "Lithuanian"), .init("isl", "Icelandic"), .init("gle", "Irish"),
        .init("cym", "Welsh"), .init("eus", "Basque"), .init("cat", "Catalan"), .init("glg", "Galician"), .init("mlt", "Maltese"),
        .init("sqi", "Albanian"), .init("mkd", "Macedonian"), .init("bel", "Belarusian"), .init("afr", "Afrikaans"),
        .init("swa", "Swahili"), .init("yor", "Yoruba"), .init("tgl", "Tagalog"), .init("ceb", "Cebuano"), .init("jav", "Javanese"),
        .init("lat", "Latin"), .init("epo", "Esperanto"), .init("chr", "Cherokee"), .init("iku", "Inuktitut"),
        .init("frk", "German (Fraktur)"), .init("grc", "Ancient Greek"),
    ]

    public static func language(_ id: String) -> OCRLanguage? { all.first { $0.id == id } }

    /// Arabic-script languages Vision can help with through its Arabic model (ArabicScriptForms maps the letters).
    public static let arabicScript: Set<String> = ["urd", "fas", "pus", "snd", "uig"]

    /// Vision's codes that this Mac's Vision actually reads.
    public static func availableVision(_ supported: [String] = VisionOCREngine.supportedLanguages()) -> Set<String> { Set(supported) }

    public enum Choice: Equatable, Sendable {
        case vision([String])
        case tesseract([String])
        /// Tesseract is needed but isn't in this build, or its language data isn't downloaded yet.
        case needsTesseract(missing: [String])
    }

    /// Which engine reads `ids`: Vision when it reads every one, otherwise Tesseract with all of them (so one engine
    /// sees the whole page). An empty list lets Vision detect the language.
    public static func choose(_ ids: [String], visionSupported: Set<String>, tesseractBuilt: Bool, tesseractInstalled: Set<String>) -> Choice {
        if ids.isEmpty { return .vision([]) }
        let langs = ids.compactMap(language)
        let visionCodes = langs.compactMap { $0.vision.flatMap { visionSupported.contains($0) ? $0 : nil } }
        if visionCodes.count == ids.count { return .vision(visionCodes) }
        let missing = ids.filter { !tesseractInstalled.contains($0) }
        if !tesseractBuilt || !missing.isEmpty { return .needsTesseract(missing: tesseractBuilt ? missing : ids) }
        return .tesseract(ids)
    }
}

/// Tesseract's language data on this Mac: one ".traineddata" file per language, downloaded from Tesseract's
/// official repositories (Apache-2.0).
public struct TessdataStore: Sendable {
    public enum Pack: String, Codable, CaseIterable, Sendable {
        /// Small and quick (English about 4 MB): the default.
        case fast
        /// Larger, slower, most accurate.
        case best
    }
    public var directory: URL
    public init(directory: URL) { self.directory = directory }

    public func installed() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.filter { $0.hasSuffix(".traineddata") }.map { String($0.dropLast(".traineddata".count)) })
    }

    public func file(_ id: String) -> URL { directory.appendingPathComponent("\(id).traineddata") }

    public static func downloadURL(_ id: String, pack: Pack) -> URL {
        let repo = pack == .best ? "tessdata_best" : "tessdata_fast"
        return URL(string: "https://raw.githubusercontent.com/tesseract-ocr/\(repo)/main/\(id).traineddata")!
    }

    /// Saves downloaded data after a basic check (a Tesseract data file starts with its component count and is
    /// at least a few hundred kilobytes).
    public func install(_ id: String, data: Data) throws {
        guard data.count > 100_000, !data.starts(with: Data("<".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(id), options: .atomic)
    }

    public func remove(_ id: String) throws { try FileManager.default.removeItem(at: file(id)) }
}
