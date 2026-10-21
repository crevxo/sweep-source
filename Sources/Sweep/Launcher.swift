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
        SweepApp.main()
    }
}
