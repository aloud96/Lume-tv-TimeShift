//
//  JULLMatchReminder.swift
//  JULL
//
//  Match reminders (Arth-inspired): a local notification 15 minutes
//  before kickoff, scheduled from the game detail sheet. No server.
//

import SwiftUI
import UserNotifications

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
                Button("حسناً", role: .cancel) {}
            } message: {
                Text(
                    "فعّل تنبيهات JULL من إعدادات الجهاز ليصلك تذكير المباراة. على Apple TV اضبط التذكير من تطبيق الآيفون."
                )
            }
        }
    }

    private func refresh() async {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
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
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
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
