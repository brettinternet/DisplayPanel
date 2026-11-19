import Foundation
import ObjectiveC

/// Sets a display's rotation with MonitorPanel's MPDisplay, the private
/// setter behind System Settings > Displays > Rotation. Only
/// MirrorController.production reaches it. Each method's type encoding must
/// match the one verified on 27.2 before any call.
enum DisplayRotation {
    private static let framework = "/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel"

    static func set(_ displayID: UInt32, degrees: Double) throws {
        guard let orientation = Int32(exactly: degrees), [0, 90, 180, 270].contains(orientation) else {
            throw RecoveryError.unsafe("unsupported rotation \(degrees)")
        }
        guard dlopen(framework, RTLD_LAZY) != nil,
              let managerClass = NSClassFromString("MPDisplayMgr") as? NSObject.Type,
              let displayClass = NSClassFromString("MPDisplay"),
              let displayWithID = method(managerClass, "displayWithID:", "@20@0:8i16"),
              let canChange = method(displayClass, "canChangeOrientation", "B16@0:8"),
              let ownID = method(displayClass, "displayID", "i16@0:8"),
              let setOrientation = method(displayClass, "setOrientation:", "v20@0:8i16") else {
            throw RecoveryError.unsafe("display rotation setter unavailable")
        }
        typealias DisplayWithID = @convention(c) (AnyObject, Selector, Int32) -> AnyObject?
        typealias CanChange = @convention(c) (AnyObject, Selector) -> Bool
        typealias OwnID = @convention(c) (AnyObject, Selector) -> Int32
        typealias SetOrientation = @convention(c) (AnyObject, Selector, Int32) -> Void
        let manager = managerClass.init()
        guard let display = unsafeBitCast(displayWithID.imp, to: DisplayWithID.self)(
                  manager, displayWithID.selector, Int32(bitPattern: displayID)),
              // displayWithID: also matches mirror-set aliases.
              unsafeBitCast(ownID.imp, to: OwnID.self)(display, ownID.selector) == Int32(bitPattern: displayID),
              unsafeBitCast(canChange.imp, to: CanChange.self)(display, canChange.selector) else {
            throw RecoveryError.unsafe("display \(displayID) can't be rotated")
        }
        unsafeBitCast(setOrientation.imp, to: SetOrientation.self)(display, setOrientation.selector, orientation)
    }

    private static func method(_ cls: AnyClass, _ name: String,
                               _ encoding: String) -> (selector: Selector, imp: IMP)? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(cls, selector),
              let types = method_getTypeEncoding(method), String(cString: types) == encoding else { return nil }
        return (selector, method_getImplementation(method))
    }
}
