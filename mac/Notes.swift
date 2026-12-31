import AppKit
import UserNotifications

// MARK: - Notifications of the PC, shown by macOS

struct Note: Codable { let app: String, name: String, title: String, body: String, site: String, urgency: Int; var png: String? }

/// With the icon of the program or the face of who writes; a click opens the window it comes from. macOS asks once whether they are wanted.
final class Notes: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((_ app: String, _ site: String) -> Void)?
    private var center: UNUserNotificationCenter { .current() }
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tuxlight-notes")

    var on: Bool {
        get { shared.object(forKey: "notifications") as? Bool ?? true }
        set { shared.set(newValue, forKey: "notifications") }
    }
    func start() { center.delegate = self; if on { center.requestAuthorization(options: [.alert, .sound]) { ok, _ in log("notifications: \(ok ? "allowed" : "refused")") } } }

    func show(_ n: Note, from name: String, icon: NSImage?) {
        guard on else { return }
        let c = UNMutableNotificationContent()
        c.title = n.title.isEmpty ? name : n.title; c.subtitle = n.title.isEmpty || n.title == name ? "" : name; c.body = String(n.body.prefix(600))
        c.threadIdentifier = n.app + n.site; c.userInfo = ["app": n.app, "site": n.site]
        c.interruptionLevel = n.urgency == 0 ? .passive : .active; c.sound = n.urgency == 0 ? nil : .default
        let id = UUID().uuidString, png = n.png.flatMap { Data(base64Encoded: $0) } ?? icon.flatMap(Notes.png)
        if let png {   // macOS takes the file away
            let u = folder.appendingPathComponent(id + ".png"); try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? png.write(to: u)) != nil, let a = try? UNNotificationAttachment(identifier: id, url: u) { c.attachments = [a] }
        }
        center.requestAuthorization(options: [.alert, .sound]) { [self] ok, e in
            if ok { center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil)) { if let e = $0 { log("notification: \(e.localizedDescription)") } } } else { log("notification: not allowed\(e.map { ", \($0.localizedDescription)" } ?? "")") }
        }
    }
    private static func png(_ i: NSImage) -> Data? { i.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let i = r.notification.request.content.userInfo
        guard r.actionIdentifier == UNNotificationDefaultActionIdentifier, let app = i["app"] as? String else { return }
        let site = i["site"] as? String ?? ""
        await MainActor.run { onOpen?(app, site) }
    }
}
