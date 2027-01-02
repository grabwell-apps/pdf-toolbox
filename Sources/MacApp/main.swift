import AppKit
import PDFToolboxCore

if CommandLine.arguments.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}
if CompareCommandLine.wanted(CommandLine.arguments) {
    exit(CompareCLI.run(CommandLine.arguments))
}
if BatchCommandLine.wanted(CommandLine.arguments) {
    exit(BatchCLI.run(CommandLine.arguments))
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
