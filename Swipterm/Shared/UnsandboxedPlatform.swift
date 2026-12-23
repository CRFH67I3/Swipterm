#if DEBUG || SIDELOAD
    import Darwin
    import Foundation
    import ObjectiveC
    import os

    nonisolated enum UnsandboxedPlatform {
        private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Swipterm", category: "platform")

        static let isActive: Bool = {
            #if targetEnvironment(simulator)
                return false
            #else
                let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
                guard let createSymbol = dlsym(rtldDefault, "SecTaskCreateFromSelf"),
                      let copySymbol = dlsym(rtldDefault, "SecTaskCopyValueForEntitlement")
                else {
                    return false
                }
                typealias SecTaskCreate = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
                typealias SecTaskCopy = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
                let create = unsafeBitCast(createSymbol, to: SecTaskCreate.self)
                let copy = unsafeBitCast(copySymbol, to: SecTaskCopy.self)
                guard let task = create(nil)?.takeRetainedValue(),
                      let value = copy(task, "com.apple.private.security.no-sandbox" as CFString, nil)?.takeRetainedValue()
                else {
                    return false
                }
                return (value as? Bool) == true
            #endif
        }()

        private static let settleQueue = DispatchQueue(label: "io.nekohasekai.swipterm.memorystatus", qos: .utility)

        /// XNU treats memlimit <= 0 as a reset to the entitled task limit (6 GB fatal with increased-memory-limit);
        /// MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK (5) with INT32_MAX clears MEMORYSTATUS_MEMLIMIT_ATTR_FATAL on both active and inactive states.
        /// RunningBoard applies its initial launch and scene role RBJetsamProperties asynchronously after UIApplication notifications fire.
        static func removeMemoryLimit() {
            guard isActive else { return }
            applyUnlimitedHighWaterMark()
            settleQueue.asyncAfter(deadline: .now() + 1.0) {
                applyUnlimitedHighWaterMark()
            }
        }

        private static func applyUnlimitedHighWaterMark() {
            let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
            guard let symbol = dlsym(rtldDefault, "memorystatus_control") else { return }
            typealias MemoryStatusControl = @convention(c) (UInt32, Int32, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
            let status = unsafeBitCast(symbol, to: MemoryStatusControl.self)(5, getpid(), UInt32(Int32.max), nil, 0)
            if status != 0 {
                logger.error("memorystatus_control failed: \(status)")
            }
        }

        /// Package-manager installs bypass SpringBoard's first-launch wireless data prompt, leaving per-app data denied on China-region devices unless opened via CoreTelephony (com.apple.CommCenter.fine-grained: spi, data-allowed-write).
        static func allowNetworkAccess() {
            guard isActive, let bundleID = Bundle.main.bundleIdentifier else { return }
            DispatchQueue.global(qos: .utility).async {
                guard let handle = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_NOW),
                      let createSymbol = dlsym(handle, "_CTServerConnectionCreate"),
                      let copySymbol = dlsym(handle, "_CTServerConnectionCopyCellularUsagePolicy"),
                      let setSymbol = dlsym(handle, "_CTServerConnectionSetCellularUsagePolicy")
                else { return }

                typealias Create = @convention(c) (CFAllocator?, UnsafeRawPointer?, UnsafeRawPointer?) -> Unmanaged<AnyObject>?
                typealias CopyPolicy = @convention(c) (AnyObject, CFString, UnsafeMutablePointer<Unmanaged<CFDictionary>?>) -> Int64
                typealias SetPolicy = @convention(c) (AnyObject, CFString, CFDictionary) -> Int64

                guard let connection = unsafeBitCast(createSymbol, to: Create.self)(kCFAllocatorDefault, nil, nil)?.takeRetainedValue() else {
                    return
                }
                let cellularKey = "kCTCellularDataUsagePolicy"
                let wifiKey = "kCTWiFiDataUsagePolicy"
                let alwaysAllow = "kCTCellularDataUsagePolicyAlwaysAllow"

                var copied: Unmanaged<CFDictionary>?
                if unsafeBitCast(copySymbol, to: CopyPolicy.self)(connection, bundleID as CFString, &copied) == 0,
                   let policy = copied?.takeRetainedValue() as? [String: Any],
                   policy[cellularKey] as? String == alwaysAllow,
                   policy[wifiKey] as? String == alwaysAllow
                {
                    return
                }
                let wanted = [cellularKey: alwaysAllow, wifiKey: alwaysAllow] as CFDictionary
                let status = unsafeBitCast(setSymbol, to: SetPolicy.self)(connection, bundleID as CFString, wanted)
                if status != 0 {
                    logger.error("CoreTelephony data policy update failed: \(status)")
                }
            }
        }
    }

    final class UnsandboxedBackgroundAssertion {
        private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Swipterm", category: "background")

        /// com.apple.webkit/MediaPlayback grants unbounded background CPU, Jetsam band 100, Active base memory limit, background GPU access, and idle-sleep prevention without an expiration timer (LifecyclePolicy/DomainAttributes/com.apple.webkit.plist).
        private final class Handle {
            private typealias Invalidate = @convention(c) (AnyObject, Selector) -> Void
            private typealias IsValid = @convention(c) (AnyObject, Selector) -> Bool

            private static let framework = dlopen(
                "/System/Library/PrivateFrameworks/RunningBoardServices.framework/RunningBoardServices",
                RTLD_NOW
            )

            private let object: AnyObject
            private let invalidateSelector: Selector
            private let invalidateMethod: Invalidate
            private let isValidSelector: Selector
            private let isValidMethod: IsValid

            init?(processID: pid_t) {
                guard Self.framework != nil,
                      let targetClass = NSClassFromString("RBSTarget"),
                      let attributeClass = NSClassFromString("RBSDomainAttribute"),
                      let assertionClass = NSClassFromString("RBSAssertion")
                else { return nil }

                typealias Target = @convention(c) (AnyObject, Selector, Int32) -> Unmanaged<AnyObject>?
                typealias Attribute = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Unmanaged<AnyObject>?
                typealias Allocate = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
                typealias Initialize = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, AnyObject) -> Unmanaged<AnyObject>?
                typealias Acquire = @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool

                guard let (targetSelector, targetIMP) = Self.method(targetClass, "targetWithPid:", classMethod: true),
                      let (attributeSelector, attributeIMP) = Self.method(attributeClass, "attributeWithDomain:name:", classMethod: true),
                      let (allocSelector, allocIMP) = Self.method(assertionClass, "alloc", classMethod: true),
                      let (initSelector, initIMP) = Self.method(assertionClass, "initWithExplanation:target:attributes:"),
                      let (acquireSelector, acquireIMP) = Self.method(assertionClass, "acquireWithError:"),
                      let (invalidateSelector, invalidateIMP) = Self.method(assertionClass, "invalidate"),
                      let (isValidSelector, isValidIMP) = Self.method(assertionClass, "isValid"),
                      let target = unsafeBitCast(targetIMP, to: Target.self)(targetClass as AnyObject, targetSelector, processID)?.takeUnretainedValue(),
                      let attribute = unsafeBitCast(attributeIMP, to: Attribute.self)(
                          attributeClass as AnyObject,
                          attributeSelector,
                          "com.apple.webkit" as NSString,
                          "MediaPlayback" as NSString
                      )?.takeUnretainedValue(),
                      let allocated = unsafeBitCast(allocIMP, to: Allocate.self)(assertionClass as AnyObject, allocSelector)?.takeUnretainedValue(),
                      let object = unsafeBitCast(initIMP, to: Initialize.self)(
                          allocated,
                          initSelector,
                          "Swipterm Linux runtime" as NSString,
                          target,
                          [attribute] as NSArray
                      )?.takeRetainedValue()
                else { return nil }

                var failure: NSError?
                guard unsafeBitCast(acquireIMP, to: Acquire.self)(object, acquireSelector, &failure) else {
                    if let failure {
                        UnsandboxedBackgroundAssertion.logger.error("RBSAssertion acquire failed: \(failure, privacy: .public)")
                    }
                    return nil
                }
                self.object = object
                self.invalidateSelector = invalidateSelector
                invalidateMethod = unsafeBitCast(invalidateIMP, to: Invalidate.self)
                self.isValidSelector = isValidSelector
                isValidMethod = unsafeBitCast(isValidIMP, to: IsValid.self)
            }

            var isValid: Bool {
                isValidMethod(object, isValidSelector)
            }

            func invalidate() {
                invalidateMethod(object, invalidateSelector)
            }

            private static func method(_ type: AnyClass, _ name: String, classMethod: Bool = false) -> (Selector, IMP)? {
                let selector = NSSelectorFromString(name)
                guard let method = classMethod ? class_getClassMethod(type, selector) : class_getInstanceMethod(type, selector) else {
                    return nil
                }
                return (selector, method_getImplementation(method))
            }
        }

        private let processID: pid_t
        private var handle: Handle?

        init(processID: pid_t = getpid()) {
            self.processID = processID
        }

        var isActive: Bool {
            handle?.isValid == true
        }

        @discardableResult
        func setActive(_ wantsActive: Bool) -> Bool {
            guard UnsandboxedPlatform.isActive else { return false }
            if !wantsActive {
                handle?.invalidate()
                handle = nil
                UnsandboxedPlatform.removeMemoryLimit()
                return false
            }
            if let handle, handle.isValid {
                UnsandboxedPlatform.removeMemoryLimit()
                return true
            }
            handle?.invalidate()
            handle = Handle(processID: processID)
            UnsandboxedPlatform.removeMemoryLimit()
            return isActive
        }
    }
#endif
