// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore

/// The question ssh would ask in a terminal, as a dialog. The answer goes straight back to ssh, and the app keeps it in the Keychain if the box is ticked and it works.
@MainActor
enum AskPass {
    static func run(_ socket: String) -> Never {
        let said = CommandLine.arguments.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let env = ProcessInfo.processInfo.environment, host = env["STRATA_ASKPASS_HOST"] ?? "the server"
        // The app decides. It refuses anything that its own ssh didn't start.
        guard let c = QuestionsClient(path: socket), let r = c.ask(said) else { exit(1) }
        var again = false, keepable = false
        switch r {
        case let .answer(s): print(s); exit(0)
        case let .dialog(a, k): again = a; keepable = k
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        let a = NSAlert(); a.alertStyle = .informational
        if let i = NSImage(named: NSImage.applicationIconName) { a.icon = i }
        // ssh marks prompts that are only for information or a plain yes; host keys are recognised by their wording.
        let trust = said.contains("yes/no"), yes = ProcessInfo.processInfo.environment["SSH_ASKPASS_PROMPT"] == "confirm"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: keepable ? 28 : 0, width: 300, height: 24))
        let keep = NSButton(checkboxWithTitle: "Remember in my Keychain", target: nil, action: nil)
        keep.frame = NSRect(x: 0, y: 0, width: 300, height: 20); keep.state = .on
        if trust {
            a.messageText = "Strata hasn’t connected to \(host) before"
            a.informativeText = "Check this is the server you expect. If you go on, your Mac will remember it.\n\n" + said.components(separatedBy: "\n").filter { !$0.contains("yes/no") }.joined(separator: "\n")
            a.addButton(withTitle: "Connect"); a.addButton(withTitle: "Cancel")
        } else if yes {
            a.messageText = "Allow this for \(host)?"; a.informativeText = said
            a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Cancel")
        } else {
            a.messageText = "Sign in to \(host)"; a.informativeText = (again ? "That didn’t work. Try again.\n\n" : "") + said
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: keepable ? 52 : 24))
            box.addSubview(field); if keepable { box.addSubview(keep) }
            a.accessoryView = box; a.addButton(withTitle: "Sign In"); a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
        }
        a.window.level = .floating
        app.activate(ignoringOtherApps: true)
        #if DEBUG
        // The SFTP check answers the real dialog: text to type, or nothing to cancel.
        if let answer = ProcessInfo.processInfo.environment["STRATA_ASKPASS_ANSWER"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let l = ProcessInfo.processInfo.environment["STRATA_ASKPASS_LOG"] { let d = a.messageText + "\n", fd = open(l, O_WRONLY | O_CREAT | O_APPEND, 0o600); write(fd, d, d.utf8.count); close(fd) }
                MainActor.assumeIsolated { field.stringValue = answer; a.buttons[answer.isEmpty ? 1 : 0].performClick(nil) }
            }
            RunLoop.main.add(Timer(timeInterval: 0.1, repeats: true) { _ in }, forMode: .modalPanel)
        }
        #endif
        guard a.runModal() == .alertFirstButtonReturn else { exit(1) }
        if trust || yes { c.said("", keep: false); print(trust ? "yes" : ""); exit(0) }
        c.said(field.stringValue, keep: keepable && keep.state == .on)
        print(field.stringValue); exit(0)
    }
}
