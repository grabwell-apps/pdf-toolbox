import Foundation

/// Content that could make a document look different from what the signer saw (T-A6.59): checked before signing or
/// certifying, so the signer knows what they are vouching for.
public enum SigningReview {
    public struct Item: Equatable, Sendable {
        public var title: String
        public var count: Int
    }

    public static func items(_ f: PDFFile) -> [Item] {
        var js = 0, launch = 0, web = 0, media = 0, external = 0
        let cat = f.catalog
        if let names = f.dict(cat["Names"]), f.dict(names["JavaScript"]) != nil { js += 1 }
        func action(_ o: PDFObject?) {
            guard let a = f.dict(o) else { return }
            switch a.name("S") {
            case "JavaScript": js += 1
            case "Launch": launch += 1
            case "URI", "SubmitForm": web += 1
            case "GoToR", "GoToE", "ImportData": external += 1
            case "Rendition", "Movie", "Sound", "RichMediaExecute": media += 1
            default: break
            }
            if let n = a["Next"] { if let arr = f.array(n) { arr.forEach { action($0) } } else { action(n) } }
        }
        action(cat["OpenAction"])
        if let aa = f.dict(cat["AA"]) { aa.pairs.forEach { action($0.1) } }
        for p in f.pages {
            if let aa = f.dict(p.dict["AA"]) { aa.pairs.forEach { action($0.1) } }
            for o in f.array(p.dict["Annots"]) ?? [] {
                guard let a = f.dict(o) else { continue }
                if ["RichMedia", "Movie", "Sound", "Screen", "3D"].contains(a.name("Subtype") ?? "") { media += 1 }
                action(a["A"])
                if let aa = f.dict(a["AA"]) { aa.pairs.forEach { action($0.1) } }
            }
        }
        var out: [Item] = []
        if js > 0 { out.append(Item(title: L("Scripts, which can change what the document shows"), count: js)) }
        if launch > 0 { out.append(Item(title: L("Actions that open other files or programs"), count: launch)) }
        if external > 0 { out.append(Item(title: L("Links to other documents, whose content isn’t signed"), count: external)) }
        if web > 0 { out.append(Item(title: L("Links to web addresses or form submissions"), count: web)) }
        if media > 0 { out.append(Item(title: L("Sound, video or 3D content"), count: media)) }
        if f.dict(cat["OCProperties"]) != nil { out.append(Item(title: L("Layers that can be shown or hidden"), count: 1)) }
        if f.dict(cat["AcroForm"])?["XFA"] != nil { out.append(Item(title: L("XFA form data"), count: 1)) }
        return out
    }
}
