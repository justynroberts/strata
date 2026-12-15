// MIT License - Copyright (c) fintonlabs.com
import AppKit
import StrataCore

// ssh runs this same program when it needs a password or an answer. Print it and leave.
if let host = ProcessInfo.processInfo.environment["STRATA_ASKPASS"] { MainActor.assumeIsolated { AskPass.run(host) } }
// Never the app itself on a path from the environment: ssh is told exactly which program to run.
SFTPPool.shared.askpass = Bundle.main.executablePath

let delegate = MainActor.assumeIsolated { AppDelegate.shared }
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.run()
