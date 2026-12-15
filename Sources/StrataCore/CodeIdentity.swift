// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation
import Security

/// Who is at the other end of a socket, by code signature. A process number or a path can be faked by starting another
/// program in the same process; an audit token can't, because it stops matching when that happens.
enum CodeIdentity {
    static func peer(_ fd: Int32) -> audit_token_t? {
        var t = audit_token_t(), n = socklen_t(MemoryLayout<audit_token_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &t, &n) == 0 ? t : nil
    }
    static func pid(_ t: audit_token_t) -> pid_t { pid_t(bitPattern: t.val.5) }

    /// The same app, signed by the same people, whichever copy is running.
    static func isThisApp(_ t: audit_token_t) -> Bool {
        var me: SecCode?, still: SecStaticCode?, rule: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopyDesignatedRequirement(still, [], &rule) == errSecSuccess, let rule else { return false }
        return withUnsafeBytes(of: t) { matches([kSecGuestAttributeAudit: Data($0)], rule) }
    }
    /// macOS's own ssh.
    static func isSSH(_ pid: pid_t) -> Bool {
        var rule: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple and identifier \"com.apple.ssh\"" as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        return matches([kSecGuestAttributePid: pid], rule)
    }
    private static func matches(_ who: [CFString: Any], _ rule: SecRequirement) -> Bool {
        var code: SecCode?
        return SecCodeCopyGuestWithAttributes(nil, who as CFDictionary, [], &code) == errSecSuccess && code.map { SecCodeCheckValidity($0, [], rule) == errSecSuccess } == true
    }
}
