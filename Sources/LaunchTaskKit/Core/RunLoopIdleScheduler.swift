import CoreFoundation
import Foundation

@MainActor
final class RunLoopIdleScheduler {
    private var observer: CFRunLoopObserver?
    private let execute: @MainActor () -> Void

    init(execute: @escaping @MainActor () -> Void) {
        self.execute = execute
    }

    isolated deinit {
        if let observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func start() {
        guard observer == nil else {
            return
        }

        observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            Int.max
        ) { [weak self] _, _ in
            // Installed exclusively on the main run loop.
            MainActor.assumeIsolated {
                self?.execute()
            }
        }

        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func stop() {
        guard let observer else {
            return
        }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
    }
}
