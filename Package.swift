// swift-tools-version:5.10
import PackageDescription
import Foundation

// Tesseract (Apache-2.0) is built by scripts/build-tesseract.sh; without it the app offers Vision's languages only.
let tesseractPath = "Vendor/CTesseract.xcframework"
let hasTesseract = FileManager.default.fileExists(atPath: Context.packageDirectory + "/" + tesseractPath)

let package = Package(
    name: "GrabwellPDF",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacApp", targets: ["MacApp"])],
    targets: [
        // Everything that can be tested without a screen: settings, recent files, page ranges, output names, the tool
        // catalogue, command search, update checks, link safety, reading themes, and (later milestones) each tool's logic.
        .target(name: "PDFToolboxCore", dependencies: hasTesseract ? ["CTesseract"] : [], linkerSettings: [.linkedFramework("PDFKit")]),
        .testTarget(name: "PDFToolboxCoreTests", dependencies: ["PDFToolboxCore"]),
        // The Mac app: document windows and the Tools start window.
        .executableTarget(name: "MacApp", dependencies: ["PDFToolboxCore"] + (hasTesseract ? ["CTesseract"] : [])),
    ] + (hasTesseract ? [.binaryTarget(name: "CTesseract", path: tesseractPath)] : [])
)
