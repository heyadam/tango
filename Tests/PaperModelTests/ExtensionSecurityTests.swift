import Foundation
import Testing
@testable import PaperModel

@Suite struct ExtensionSecurityTests {
    @Test func loopbackCoversIPv4IPv6MappedAndLocalhostVariants() {
        let loopbacks = [
            "localhost",
            "LOCALHOST",
            "localhost.",
            "foo.localhost",
            "a.b.localhost",
            "foo.localhost.",
            "*.localhost",
            "127.0.0.1",
            "127.0.0.2",
            "127.255.255.254",
            "127.1",
            "0177.0.0.1",
            "0x7f000001",
            "2130706433",
            "0.0.0.0",
            "0",
            "::1",
            "[::1]",
            "0:0:0:0:0:0:0:1",
            "[0:0:0:0:0:0:0:1]",
            "::",
            "[::]",
            "::ffff:127.0.0.1",
            "[::ffff:127.0.0.1]",
            "::ffff:127.0.0.2",
            "::ffff:7f00:1",
            "::ffff:0.0.0.0",
        ]
        for host in loopbacks {
            #expect(ExtensionManifest.isLoopback(host), "Expected loopback: \(host)")
        }

        let nonLoopbacks = [
            "",
            "api.example.com",
            "localhost.evil.com",
            "notlocalhost",
            ".localhost",
            "..localhost",
            "a..localhost",
            "8.8.8.8",
            "169.254.169.254",
            "127.0.0.1.evil.net",
            "::ffff:8.8.8.8",
            "[::1",
            "::1]",
            "[localhost]",
        ]
        for host in nonLoopbacks {
            #expect(!ExtensionManifest.isLoopback(host), "Expected non-loopback: \(host)")
        }
    }

    @Test func hostPatternRejectsLinkLocalMetadataAndLoopbackIPLiterals() {
        // Explicit local dev hosts remain valid for `network` (and are blocked for secrets by isLoopback).
        // A device on the local network by its address was allowed before and still is.
        for allowed in ["localhost", "127.0.0.1", "::1", "[::1]", "api.example.com", "*.cdn.example.com", "10.0.0.1", "192.168.1.1"] {
            #expect(ExtensionManifest.isHostPattern(allowed), "Expected valid host pattern: \(allowed)")
        }

        // Other spellings of this device, link-local and cloud metadata addresses, numbers
        // that are no plain dotted quad, and IPv6 literals are rejected.
        let rejected = [
            "127.0.0.2",
            "0.0.0.0",
            "169.254.169.254",
            "169.254.0.1",
            "0x7f.1",
            "0300.0250.1.1",
            "1.2.3.999",
            "fe80::1",
            "[fe80::1]",
            "::ffff:127.0.0.1",
            "[::ffff:127.0.0.1]",
            "::ffff:169.254.169.254",
            "localhost.",
            "127.1",
        ]
        for host in rejected {
            #expect(!ExtensionManifest.isHostPattern(host), "Expected rejected host pattern: \(host)")
        }
    }

    @Test func manifestSecretsRejectLoopbackSubdomainsAndIPLiterals() {
        func parseError(network: [String], secretHosts: [String]) -> String? {
            let netJSON = network.map { "\"\($0)\"" }.joined(separator: ", ")
            let secJSON = secretHosts.map { "\"\($0)\"" }.joined(separator: ", ")
            let json = """
            {
              "format": 1, "id": "com.example.sec", "name": "Sec", "version": "1.0.0",
              "network": [\(netJSON)],
              "secrets": [{ "id": "k", "hosts": [\(secJSON)] }]
            }
            """
            do {
                _ = try ExtensionManifest(data: Data(json.utf8))
                return nil
            } catch {
                return error.localizedDescription
            }
        }

        #expect(parseError(network: ["127.0.0.1"], secretHosts: ["127.0.0.1"])?.contains("this Mac") == true)
        #expect(parseError(network: ["::1"], secretHosts: ["::1"])?.contains("this Mac") == true)
        #expect(parseError(network: ["*.localhost"], secretHosts: ["foo.localhost"])?.contains("this Mac") == true)
        #expect(parseError(network: ["foo.localhost"], secretHosts: ["foo.localhost"])?.contains("this Mac") == true)
        #expect(parseError(network: ["127.0.0.2"], secretHosts: ["127.0.0.2"]) != nil)
        #expect(parseError(network: ["169.254.169.254"], secretHosts: ["169.254.169.254"]) != nil)
        #expect(parseError(network: ["0.0.0.0"], secretHosts: ["0.0.0.0"]) != nil)
        #expect(parseError(network: ["api.example.com"], secretHosts: ["api.example.com"]) == nil)
    }
}

@Suite struct ManifestTextTests {
    /// `$` also matched before a final newline, so an id with one was taken.
    @Test func aTrailingNewlineIsNotPartOfAnID() {
        #expect(ExtensionManifest.isExtensionID("com.example.ok"))
        #expect(!ExtensionManifest.isExtensionID("com.example.ok\n"))
        #expect(!ExtensionManifest.isPortID("count\n"))
    }

    @Test func anIPv6HostMatchesWithOrWithoutBrackets() {
        #expect(ExtensionManifest.host("[::1]", matches: "::1"))
        #expect(ExtensionManifest.host("::1", matches: "[::1]"))
    }
}
