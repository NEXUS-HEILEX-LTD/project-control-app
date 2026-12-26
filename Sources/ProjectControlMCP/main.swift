import Foundation
import ProjectControlCore

@main
enum ProjectControlMCP {
    static func main() async {
        let server = ReadOnlyMCPServer(snapshotProvider: FileSnapshotProvider.defaultProvider)
        await server.run()
    }
}
