import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperHost

/// How a host sends what a Poly Haven patch asks for: itself (no key, so on the phone too),
/// only to Poly Haven, and naming the app as Poly Haven's terms ask.
@MainActor
@Suite struct PolyHavenRequestTests {
    func request(_ url: String, method: String = "GET", service: String? = PolyHaven.service) -> NetworkRequest {
        var request = NetworkRequest(url: url, method: method)
        request.service = service
        return request
    }

    @Test func onlyAReadOfPolyHavenIsSent() throws {
        let listing = request("https://api.polyhaven.com/assets?type=hdris", service: PolyHaven.service)
        let sent = try #require(PrototypeHost.polyHaven(listing))
        #expect(sent.service == nil && sent.url == listing.url)
        #expect(PrototypeHost.polyHaven(request("https://cdn.polyhaven.com/asset_img/thumbs/a.png", service: PolyHaven.service)) != nil)
        // Anywhere else, another method, another service or a script's: not as Poly Haven's.
        #expect(PrototypeHost.polyHaven(request("https://evil.example/assets", service: PolyHaven.service)) == nil)
        #expect(PrototypeHost.polyHaven(request("http://api.polyhaven.com/assets", service: PolyHaven.service)) == nil)
        #expect(PrototypeHost.polyHaven(request("https://api.polyhaven.com:8443/assets", service: PolyHaven.service)) == nil)
        #expect(PrototypeHost.polyHaven(request(listing.url, method: "POST")) == nil)
        #expect(PrototypeHost.polyHaven(request(listing.url, service: Unsplash.service)) == nil)
        var scripted = listing
        scripted.origin = "com.example.extension"
        #expect(PrototypeHost.polyHaven(scripted) == nil)
    }

    @Test func onlyTheHostNamesTheApp() throws {
        let url = try #require(URL(string: "https://api.polyhaven.com/assets"))
        // A prototype's own User-Agent is dropped, as before…
        let asked = NetworkRequest(url: url.absoluteString, headers: ["User-Agent": "Mozilla/5.0"])
        #expect(PrototypeNetwork.urlRequest(for: asked, url: url).value(forHTTPHeaderField: "User-Agent") == nil)
        // …and the host's is the one sent.
        let named = PrototypeNetwork.urlRequest(for: asked, url: url, userAgent: PrototypeNetwork.appUserAgent)
        #expect(named.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Tango/") == true)
    }
}
