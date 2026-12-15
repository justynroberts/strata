// MIT License - Copyright (c) fintonlabs.com
import AppKit

/// The question ssh would ask in a terminal, as a dialog. The answer goes straight back to ssh and is never stored.
@MainActor
enum AskPass {
    static func run(_ host: String) -> Never {
        let said = CommandLine.arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        let a = NSAlert(); a.alertStyle = .informational
        if let i = NSImage(named: NSImage.applicationIconName) { a.icon = i }
        // ssh marks prompts that are only for information or a plain yes; host keys are recognised by their wording.
        let trust = said.contains("yes/no"), yes = ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"] == "confirm"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        if trust {
            a.messageText = "Strata hasn’t connected to \(host) before"
            a.informativeText = "Check this is the server you expect. If you go on, your Mac will remember it.\n\n" + said.components(separatedBy: "\n").filter { !$0.contains("yes/no") }.joined(separator: "\n")
            a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
        } else if yes {
            a.messageText = "Allow this for \(host)?"; a.informativeText = said
            a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Cancel")
        } else {
            a.messageText = "Sign in to \(host)"; a.informativeText = said + "\nStrata doesn’t save this."
            a.accessoryView = field; a.addButton(withTitle: "Sign In"); a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
        }
        a.window.level = .floating
        app.activate(ignoringOtherApps: true)
        #if DEBUG
        // The SFTP check answers the real dialog: text to type, or nothing to cancel.
        if let answer = ProcessInfo.processInfo.environment["STRATA_ASKPASS_ANSWER"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                FileHandle.standardError.write(Data("dialog: \(a.messageText)\n".utf8))
                MainActor.assumeIsolated { field.stringValue = answer; a.buttons[answer.isEmpty ? 1 : 0].performClick(nil) }
            }
            RunLoop.main.add(Timer(timeInterval: 0.1, repeats: true) { _ in }, forMode: .modalPanel)
        }
        #endif
        guard a.runModal() == .alertFirstButtonReturn else { exit(1) }
        print(trust ? "yes" : yes ? "" : field.stringValue)
        exit(0)
    }
}
