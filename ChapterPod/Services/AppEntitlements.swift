//
//  AppEntitlements.swift
//  ChapterPod
//
//  Answers "was this build signed with entitlement X?" at runtime. Some
//  frameworks report a capability as available and only check the
//  entitlement when a request goes out (FoundationModels' Private Cloud
//  Compute model traps on that check), so the app has to know before it asks.
//

import Foundation
import Security

enum AppEntitlements {
    /// Whether the running app carries `key` set to true.
    static func has(_ key: String) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return isGranted(SecTaskCopyValueForEntitlement(task, key as CFString, nil))
        #else
        // iOS has no public SecTask header. The embedded provisioning profile
        // lists the entitlements the app was allowed to sign with, and a
        // Simulator build has none, which is right: it cannot use them.
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return false }
        return isGranted(entitlements(inProvisioningProfile: data)?[key])
        #endif
    }

    /// The `Entitlements` dictionary inside a signed provisioning profile,
    /// which is a CMS envelope around an XML property list.
    static func entitlements(inProvisioningProfile data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex) else {
            return nil
        }
        let plist = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any] else {
            return nil
        }
        return object["Entitlements"] as? [String: Any]
    }

    /// An entitlement counts only when it is literally true.
    static func isGranted(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }
}
