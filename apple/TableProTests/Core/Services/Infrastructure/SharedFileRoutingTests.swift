import Foundation
@testable import TablePro
import Testing

@MainActor
struct SharedFileRoutingTests {
    @Test("Opening a shared document by name or from Finder keeps its file URL", arguments: [
        "query.lightdbshare", "Results.LIGHTDBSHARE",
    ])
    func sharedFileRoutesToViewer(name: String) {
        let url = URL(fileURLWithPath: "/tmp").appendingPathComponent(name)
        for outcome in [URLClassifier.classifyByName(url), URLClassifier.classify(url)] {
            guard case .some(.success(let intent)) = outcome, case .openSharedFile(let routed) = intent else {
                Issue.record("Expected a shared document")
                continue
            }
            #expect(routed == url)
            #expect(intent.impliesUserInterface)
            #expect(intent.targetConnectionId == nil)
        }
    }
}
