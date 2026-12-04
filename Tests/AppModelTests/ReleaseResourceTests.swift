import Testing
@testable import PersonalBots

struct ReleaseResourceTests {
    @Test func `the bundled privacy policy identifies the publisher and covers optional manual support`() throws {
        let policy = try #require(AppNotices.privacyPolicy)
        #expect(policy.contains(AppContact.publisher) && policy.contains(AppContact.email))
        #expect(policy.contains("handled manually") && policy.contains("Gmail"))
        #expect(policy.contains("Retention and deletion of support data"))
        #expect(policy.contains("Including the selected reply") && policy.contains("off by default"))
        #expect(!policy.contains("Draft only") && !policy.contains("Before publication:"))
    }

    @Test func `the executable bundle includes the full third party license`() throws {
        let text = try #require(AppNotices.licenses)
        #expect(text.contains("Copyright (c) 2026 kaishi00"))
        #expect(text.contains("The above copyright notice and this permission notice shall be included in all"))
        #expect(text.contains("OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE"))
    }
}
