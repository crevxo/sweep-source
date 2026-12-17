import Foundation
import Darwin

@main
enum SweepLauncher {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--finish-update" {
            do {
                let request = try UpdateInstaller.readHandoff(URL(fileURLWithPath: arguments[2]))
                try UpdateInstaller.finish(request)
            } catch { fputs("Update stopped: \(error.localizedDescription)\n", stderr) }
            return
        }
        if arguments.count == 2, ["--benchmark-cleanup", "--benchmark-junk"].contains(arguments[1]) {
            Task {
                let result = await CleanupBenchmark.measure(includeOrphans: arguments[1] == "--benchmark-cleanup")
                guard let data = try? JSONEncoder().encode(result) else { exit(1) }
                FileHandle.standardOutput.write(data + Data([10]))
                exit(0)
            }
            dispatchMain()
        }
        SweepApp.main()
    }
}
