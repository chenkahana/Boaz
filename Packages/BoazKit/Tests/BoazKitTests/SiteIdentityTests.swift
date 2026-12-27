import Foundation
import Testing
@testable import BoazKit

@Suite("SiteIdentity")
struct SiteIdentityTests {
    private func url(_ string: String) -> URL { URL(string: string)! }

    @Test func aGoogleSuggestionStaysOnItsSite() {
        // The "did you mean" link a results page serves for a misspelling: /search on the same host, which
        // the Google app claims, so the handoff opened the app instead of running the search (#353).
        let page = url("https://www.google.com/search?q=helo+world&hl=en")
        let suggestion = url("https://www.google.com/search?q=helo+world&emsg=SG_REL&sei=ToAxa6mXMdi00PEPl6C00AE")
        #expect(SiteIdentity.isSameSite(suggestion, page))
        #expect(SiteIdentity.isSameSite(url("https://google.com/search?q=hello"), page))
        #expect(SiteIdentity.isSameSite(url("https://consent.google.com/m?continue=x"), page))
        #expect(SiteIdentity.isSameSite(url("https://www.google.com/"), page))
    }

    @Test func aLinkToAnotherSiteCanLeave() {
        let page = url("https://www.google.com/search?q=boaz")
        #expect(!SiteIdentity.isSameSite(url("https://www.youtube.com/watch?v=1"), page))
        #expect(!SiteIdentity.isSameSite(url("https://notgoogle.com/"), page))
        #expect(!SiteIdentity.isSameSite(url("https://example.com.evil.com/"), url("https://example.com/")))
        #expect(!SiteIdentity.isSameSite(url("https://mail.google.com/"), url("https://www.youtube.com/")))
    }

    @Test func countrySuffixesKeepTheirSiteLabel() {
        #expect(SiteIdentity.site(of: url("https://www.ynet.co.il/news")) == "ynet.co.il")
        #expect(SiteIdentity.isSameSite(url("https://m.ynet.co.il/"), url("https://www.ynet.co.il/news")))
        #expect(!SiteIdentity.isSameSite(url("https://www.bbc.co.uk/"), url("https://www.itv.co.uk/")))
        #expect(SiteIdentity.site(of: url("https://shop.example.com.au/cart")) == "example.com.au")
    }

    @Test func hostsWithoutASiteStayWhole() {
        #expect(SiteIdentity.site(of: url("https://example.com/")) == "example.com")
        #expect(SiteIdentity.site(of: url("http://localhost:8080/")) == "localhost")
        #expect(SiteIdentity.site(of: url("http://192.168.1.5/")) == "192.168.1.5")
        #expect(SiteIdentity.site(of: url("file:///tmp/page.html")) == nil)
        #expect(SiteIdentity.host(of: url("file:///tmp/page.html")) == nil)
    }

    @Test func aMissingSideIsNeverTheSameSite() {
        #expect(!SiteIdentity.isSameSite(url("https://www.google.com/search?q=x"), nil))
        #expect(!SiteIdentity.isSameSite(nil, url("https://www.google.com/search?q=x")))
        #expect(!SiteIdentity.isSameSite(nil, nil))
    }

    @Test func hostsAreLowercasedWithoutTheTrailingDot() {
        #expect(SiteIdentity.host(of: url("https://WWW.Google.COM./search")) == "www.google.com")
        #expect(SiteIdentity.site(of: url("https://WWW.Google.COM./search")) == "google.com")
    }
}
