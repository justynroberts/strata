// MIT License - Copyright (c) fintonlabs.com
import AppKit

let delegate = MainActor.assumeIsolated { AppDelegate.shared }
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.run()
