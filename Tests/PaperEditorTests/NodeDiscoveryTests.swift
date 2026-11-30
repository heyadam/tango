import Foundation
import Testing
@testable import PaperEditor

@Suite struct NodeDiscoveryTests {
    @Test func versionsAreReadAndComparedAsNumbers() throws {
        #expect(NodeVersion("v20.18.1") == NodeVersion(20, 18, 1))
        #expect(NodeVersion("22.0.0-rc.1\n") == NodeVersion(22, 0, 0))
        #expect(NodeVersion("v18") == NodeVersion(18, 0, 0))
        #expect(NodeVersion("system") == nil)
        #expect(NodeVersion("v20..1") == nil)
        #expect(NodeVersion("v1.2.3.4") == nil)
        #expect(NodeVersion("v99999999999999999999.0.0") == nil)
        #expect(try #require(NodeVersion("v9.11.2")) < NodeVersion(22, 0, 0))
        #expect(try #require(NodeVersion("v20.9.0")) < NodeVersion(20, 18, 0))
        #expect(try #require(NodeVersion("v18.13.9")) < NodeVersion.minimum)
        #expect(try #require(NodeVersion("v18.14.0")) >= NodeVersion.minimum)
    }

    @Test func nvmVersionsAreTriedNewestFirstByNumber() {
        // Sorted as text, v9 would come before v22 and v20.9 before v20.18.
        #expect(ProcessTransport.newestFirst(["v9.11.2", "v20.9.0", "v22.1.0", "v20.18.1", ".DS_Store", "system"])
            == ["v22.1.0", "v20.18.1", "v20.9.0", "v9.11.2"])
    }

    @Test func versionManagersAreAmongThePlacesLooked() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let candidates = ProcessTransport.fallbackCandidates(home: home) { folder in
            switch folder.path {
            case "/Users/someone/.nvm/versions/node": ["v9.0.0", "v20.18.0", "v20.9.0"]
            case "/Users/someone/.local/share/fnm/node-versions": ["v22.3.0"]
            default: []
            }
        }
        #expect(candidates.prefix(2) == ["/opt/homebrew/bin/node", "/usr/local/bin/node"])
        for expected in [
            "/Users/someone/.volta/bin/node",
            "/Users/someone/.local/share/mise/shims/node",
            "/Users/someone/.asdf/shims/node",
            "/Users/someone/.nodenv/shims/node",
            "/Users/someone/.local/share/fnm/aliases/default/bin/node",
            "/Users/someone/Library/Application Support/fnm/aliases/default/bin/node",
            "/Users/someone/.local/share/fnm/node-versions/v22.3.0/installation/bin/node",
        ] {
            #expect(candidates.contains(expected), "\(expected)")
        }
        let nvm = candidates.filter { $0.contains(".nvm") }
        #expect(nvm == [
            "/Users/someone/.nvm/versions/node/v20.18.0/bin/node",
            "/Users/someone/.nvm/versions/node/v20.9.0/bin/node",
            "/Users/someone/.nvm/versions/node/v9.0.0/bin/node",
        ])
        #expect(Set(candidates).count == candidates.count)
    }

    @Test func theLoginShellIsThePersonsOwnThenZshAndBash() {
        #expect(ProcessTransport.loginShells("/bin/bash") == ["/bin/bash", "/bin/zsh"])
        #expect(ProcessTransport.loginShells(nil) == ["/bin/zsh", "/bin/bash"])
        #expect(ProcessTransport.loginShells("/no/such/shell") == ["/bin/zsh", "/bin/bash"])
        #expect(ProcessTransport.loginShells("fish") == ["/bin/zsh", "/bin/bash"])
        // A profile may print before the answer; the answer is last.
        #expect(ProcessTransport.shellCandidates("Welcome!\n/opt/homebrew/bin/node\n") == ["/opt/homebrew/bin/node"])
        #expect(ProcessTransport.pathCandidates("/usr/bin::relative:/opt/bin") == ["/usr/bin/node", "/opt/bin/node"])
    }

    @Test func anOldNodeIsPassedOverAndNamedWhenItIsAllThereIs() async {
        let versions = ["/old/node": NodeVersion(16, 20, 2), "/older/node": NodeVersion(14, 0, 0), "/new/node": NodeVersion(22, 1, 0)]
        var search = ProcessTransport.NodeSearch()
        search.isExecutable = { versions[$0] != nil || $0 == "/broken/node" }
        search.version = { versions[$0] }
        #expect(await search.first(in: ["/missing/node", "/broken/node", "/old/node"]) == nil)
        #expect(await search.first(in: ["/old/node", "/older/node", "/new/node"]) == "/new/node")

        var onlyOld = ProcessTransport.NodeSearch()
        onlyOld.isExecutable = { versions[$0] != nil }
        onlyOld.version = { versions[$0] }
        #expect(await onlyOld.first(in: ["/older/node", "/old/node"]) == nil)
        #expect(onlyOld.problem.contains("18.14.0 or later"))
        #expect(onlyOld.problem.contains("v16.20.2 at /old/node"))
        #expect(ProcessTransport.NodeSearch().problem.contains("was not found"))
    }
}
