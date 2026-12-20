//
//  JULLMatchReminder.swift
//  JULL
//
//  Match reminders (Arth-inspired): a local notification 15 minutes
//  before kickoff, scheduled from the game detail sheet. No server.
//
//  Permission note: iOS only shows a Notifications row in Settings
//  after the app has requested authorization once. The request used
//  to happen only on tapping this button on iPhone, so a user who
//  tapped it on Apple TV first found no row to enable. Now opening
//  a match on iPhone requests authorization when undecided, and a
//  denial offers a direct jump to Settings.
//

import SwiftUI
import UserNotifications
#if os(iOS)
    import UIKit
#endif

struct JULLMatchReminderButton: View {
    let fixture: SportsFixture
    @State private var scheduled = false
    @State private var denied = false

    private var identifier: String { "jull-match-\(fixture.id)" }
    private var fireDate: Date { fixture.startDate.addingTimeInterval(-15 * 60) }
    private var title: String {
        if let home = fixture.home, let away = fixture.away {
            return "\(home.team.name) × \(away.team.name)"
        }
        return fixture.name ?? fixture.leagueName
    }

    var body: some View {
        if fireDate > Date() {
            Button {
                Task { await toggle() }
            } label: {
                Label(
                    scheduled ? "التذكير مفعّل قبل المباراة" : "ذكّرني قبل المباراة بـ١٥ دقيقة",
                    systemImage: scheduled ? "bell.fill" : "bell"
                )
            }
            .task { await refresh() }
            .alert("التنبيهات غير مفعّلة", isPresented: $denied) {
                #if os(iOS)
                    Button("فتح الإعدادات") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                #endif
                Button("حسناً", role: .cancel) {}
            } message: {
                #if os(tvOS)
                    Text(
                        "التذكير يُضبط من الآيفون: افتح JULL على آيفونك، ادخل المباراة واضغط «ذكّرني قبل المباراة» ووافق على التنبيهات."
                    )
                #else
                    Text(
                        "فعّل تنبيهات JULL من الإعدادات ليصلك تذكير المباراة قبلها بـ١٥ دقيقة."
                    )
                #endif
            }
        }
    }

    private func refresh() async {
        let center = UNUserNotificationCenter.current()
        #if os(iOS)
            // Ask once, in context, so the Settings row exists and the
            // reminder can actually be scheduled from this device.
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
        #endif
        let pending = await center.pendingNotificationRequests()
        scheduled = pending.contains { $0.identifier == identifier }
    }

    private func toggle() async {
        #if os(tvOS)
            // محتوى الإشعارات غير متاح على tvOS؛ التذكير يُضبط من الآيفون.
            denied = true
            return
        #else
        let center = UNUserNotificationCenter.current()
        if scheduled {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            scheduled = false
            return
        }
        let settings = await center.notificationSettings()
        let granted: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            granted = true
        case .notDetermined:
            granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            granted = false
        }
        guard granted else {
            denied = true
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "المباراة بعد ١٥ دقيقة"
        content.body = "\(title) · \(fixture.leagueName)"
        content.sound = .default
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute], from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        do {
            try await center.add(request)
            scheduled = true
        } catch {
            denied = true
        }
        #endif
    }
}
