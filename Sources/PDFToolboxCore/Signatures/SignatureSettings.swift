import Foundation

/// A timestamp server (T-A6.32, T-A6.33).
/// A named set of signing choices (T-A6.56).
public struct SigningProfile: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var idKey = ""
    public var reason = "", location = "", contact = ""
    public var layout: SignatureLook.Layout = .standard
    public var showName = true, showDate = true, showReason = true, showLocation = true, showDN = false
    public var format: CMS.Format = .cades
    public var timestampURL = ""
    public var id: String { name }
    public init(name: String) { self.name = name }
}

public struct TimestampServer: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var url: String
    public var user = ""
    public var id: String { url }
    public init(name: String, url: String, user: String = "") { self.name = name; self.url = url; self.user = user }
    /// Public servers that answer without an account.
    public static let presets: [TimestampServer] = [
        TimestampServer(name: "DigiCert", url: "http://timestamp.digicert.com"),
        TimestampServer(name: "Sectigo", url: "http://timestamp.sectigo.com"),
        TimestampServer(name: "SSL.com", url: "http://ts.ssl.com"),
        TimestampServer(name: "GlobalSign", url: "http://timestamp.globalsign.com/tsa/r6advanced1"),
        TimestampServer(name: "FreeTSA", url: "https://freetsa.org/tsr"),
    ]
}

/// A digital ID file the user added: where it is and its certificate (kept so the list shows it without the password).
public struct IDFileRecord: Codable, Equatable, Sendable {
    public var path: String
    public var certificate: Data
    public init(path: String, certificate: Data) { self.path = path; self.certificate = certificate }
}

/// Settings › Signatures (T-A6.44, T-A6.60, T-A6.67, T-A16.31).
public struct SignatureSettings: Codable, Equatable, Sendable {
    /// Check signatures when a document opens (T-A6.36).
    public var verifyOnOpen = true
    /// Trust the roots this Mac trusts (T-A6.69).
    public var useSystemRoots = true
    public var idFiles: [IDFileRecord] = []
    /// The ID offered first: "file:<path>" or "keychain:<SHA-256 fingerprint>".
    public var defaultID = ""
    /// Seconds an ID file's password is remembered: 0 = ask every time, -1 = until the app quits (T-A16.31).
    public var passwordSeconds = 0
    /// The choices offered, as Acrobat offers them: 30 seconds to 24 hours.
    public static let passwordChoices: [Int] = [0, 30, 60, 300, 1800, 3600, 7200, 14400, 28800, 86400, -1]
    public var reasons: [String] = [L("I am the author of this document"), L("I have reviewed this document"),
                                    L("I am approving this document"), L("I attest to the accuracy and integrity of this document"),
                                    L("I agree to the terms defined by the placement of my signature on this document")]
    public var requireReason = false
    /// Location and contact boxes when signing; off by default as in Acrobat (the reason box is always there).
    public var showLocationAndContact = false
    /// Warn before signing in a very small box (under 50 pt on both sides and 3 % of the page).
    public var warnSmallBox = true
    public var lastReason = "", lastLocation = "", contact = ""
    public var format: CMS.Format = .cades
    /// Name of the timestamp server URL used when signing; "" = no timestamp.
    public var timestampURL = ""
    public var timestampServers: [TimestampServer] = TimestampServer.presets
    /// Servers the user allowed the app to contact (T-A6.63).
    public var allowedTimestampHosts: [String] = []
    /// Add revocation data (OCSP/CRL) so the signature can be checked later (T-A6.34).
    public var embedRevocation = true
    /// Look of visible signatures.
    public var layout: SignatureLook.Layout = .standard
    public var showName = true, showDate = true, showReason = true, showLocation = true, showDN = false
    public var dateFormat = "yyyy.MM.dd HH:mm:ss ZZZZZ"
    /// Name of the saved hand signature drawn in the picture place ("" = the name in large type).
    public var appearanceSignature = ""
    /// Signing writes a new file instead of replacing this one (T-A6.58).
    public var saveSignedAsCopy = true
    /// Check signatures at the time they were signed (timestamp, else the signer's clock), or at the present time (T-A6.67).
    public var verifyAtSigningTime = true
    /// Show the review list of risky content before signing (always before certifying) (T-A6.59).
    public var reviewBeforeSigning = true
    /// Saved sets of signing choices (T-A6.56).
    public var profiles: [SigningProfile] = []

    public init() {}
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        get(.verifyOnOpen, &verifyOnOpen); get(.useSystemRoots, &useSystemRoots); get(.idFiles, &idFiles); get(.defaultID, &defaultID)
        get(.passwordSeconds, &passwordSeconds); get(.warnSmallBox, &warnSmallBox); get(.reasons, &reasons); get(.requireReason, &requireReason)
        get(.showLocationAndContact, &showLocationAndContact); get(.lastReason, &lastReason); get(.lastLocation, &lastLocation)
        get(.contact, &contact); get(.format, &format); get(.timestampURL, &timestampURL); get(.timestampServers, &timestampServers)
        get(.allowedTimestampHosts, &allowedTimestampHosts); get(.embedRevocation, &embedRevocation); get(.layout, &layout)
        get(.showName, &showName); get(.showDate, &showDate); get(.showReason, &showReason); get(.showLocation, &showLocation)
        get(.showDN, &showDN); get(.dateFormat, &dateFormat); get(.appearanceSignature, &appearanceSignature)
        get(.saveSignedAsCopy, &saveSignedAsCopy); get(.verifyAtSigningTime, &verifyAtSigningTime)
        get(.reviewBeforeSigning, &reviewBeforeSigning); get(.profiles, &profiles)
    }
}
