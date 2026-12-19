import Foundation
import JavaScriptCore

@main enum ProcessIdentityFixture {
    static func main() {
        let context = JSContext()!
        let api = JSValue(newObjectIn: context)!
        let denied = RuntimeProcessIdentityProvider { fatalError("sampled without a grant") }
        installRuntimeProcessIdentity(in: api, allowed: false, provider: denied)
        precondition(api.forProperty("processIdentity").isUndefined)

        let sample = RuntimeProcessIdentityProvider {
            RuntimeProcessIdentity(uid: 501, gid: 20, euid: 502, egid: 21, groups: [20, 42])
        }
        installRuntimeProcessIdentity(in: api, allowed: true, provider: sample)
        context.setObject(api, forKeyedSubscript: "api" as NSString)
        precondition(context.evaluateScript("""
            const snapshot = api.processIdentity;
            snapshot.uid === 501 && snapshot.gid === 20 && snapshot.euid === 502 &&
            snapshot.egid === 21 && snapshot.groups.join(',') === '20,42' &&
            Object.keys(snapshot).sort().join(',') === 'egid,euid,gid,groups,uid'
            """).toBool())
        installRuntimeProcessIdentity(in: api, allowed: true, provider: .init { nil })
        precondition(api.forProperty("processIdentity").isUndefined)
        installRuntimeProcessIdentity(in: api, allowed: true, provider: sample)
        installRuntimeProcessIdentity(in: api, allowed: false, provider: denied)
        precondition(api.forProperty("processIdentity").isUndefined)
        print("PASS synthetic process identity snapshot, denial, failure and clearing")
    }
}
