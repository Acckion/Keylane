import JavaScriptCore
import XCTest
@testable import KeylaneCore

final class MacOSRaycastCompatibilityValuesTests: XCTestCase {
    func testOAuthMetadataAndOfflineClientDoNotExposeHostAccess() throws {
        let context = try makeContext()
        let result = context.evaluateScript("""
        (() => {
          const redirect = OAuth.RedirectMethod;
          return JSON.stringify([
            Object.values(redirect), OAuth.clientIdMetadataDocument,
            Object.isFrozen(OAuth), Object.isFrozen(redirect), typeof OAuth.PKCEClient,
            ["authorize","setTokens","getTokens","removeTokens"].every(k => !(k in OAuth.PKCEClient.prototype))
          ]);
        })()
        """)?.toString()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, #"[["web","app","appURI","clientIdMetadataDocument"],"https://www.raycast.com/.well-known/oauth-client-metadata/raycast.json",true,true,"function",true]"#)
    }

    func testOfflineOAuthProviderAndRedirectValidation() throws {
        let context = try makeContext()
        let result = context.evaluateScript("""
        (() => {
          const make = (redirectMethod, providerId) => new OAuth.PKCEClient({ redirectMethod, providerName: "Test", providerId });
          if (make("app").providerId !== "Test" || make("web", "").providerId !== "") return false;
          try { make("unknown"); } catch (error) { return error.message === "Unknown redirect method: unknown"; }
          return false;
        })()
        """)?.toBool()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, true)
    }

    func testCommonShortcutDirectReadsPreservePlatformFieldsAndCopyAlias() throws {
        let context = try makeContext()
        let result = context.evaluateScript("""
        (() => {
          const common = Keyboard.Shortcut.Common;
          const shortcuts = Object.values(common);
          return shortcuts.length === 17 && shortcuts.every(s =>
            Object.isFrozen(s) && Object.isFrozen(s.modifiers) &&
            s.key === s.macOS.key && s.modifiers === s.macOS.modifiers &&
            Object.keys(s).join(",") === "macOS,Windows" &&
            JSON.stringify(s) === JSON.stringify({macOS: s.macOS, Windows: s.Windows})
          ) && common.Copy === common.CopyDeeplink &&
            common.CopyName.modifiers.join(",") === "cmd,opt" && common.Pin.key === ".";
        })()
        """)?.toBool()
        XCTAssertNil(context.exception)
        XCTAssertEqual(result, true)
    }

    private func makeContext() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        let source = MacOSReviewedRaycastValues.pureSource.replacingOccurrences(of: "export const ", with: "const ")
        context.evaluateScript(source)
        XCTAssertNil(context.exception)
        return context
    }
}
