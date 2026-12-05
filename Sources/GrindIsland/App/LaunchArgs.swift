import Foundation

/// The launch arguments the app acts on. The switches for checking it (`--test-*` fakes a state or records, `--simulate-*`)
/// exist only in debug builds: in a release build any process could otherwise start the binary (from the .app, or a link
/// to it elsewhere) with, say, `--test-record=<folder>` and borrow its Screen Recording and microphone permission.
/// Decided at compile time, since where the binary runs from is up to whoever starts it.
enum LaunchArgs {
    #if DEBUG
    static let all = CommandLine.arguments
    #else
    static let all = withoutCheckSwitches(CommandLine.arguments)
    #endif

    static func withoutCheckSwitches(_ args: [String]) -> [String] {
        args.filter { !$0.hasPrefix("--test-") && !$0.hasPrefix("--simulate-") }
    }
}
