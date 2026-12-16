//
//  JULLProgramSearch.swift
//  JULL
//
//  Search includes TV programmes (OwnPlayer-inspired): upcoming EPG
//  listings whose title matches the query, tapping one plays its channel.
//

import SwiftData
import SwiftUI

struct JULLProgramSearchSection: View {
    let query: String
    let play: (LiveStream) -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var rows: [Row] = []

    struct Row: Identifiable {
        let id: String
        let title: String
        let channelName: String
        let start: Date
        let end: Date
        let stream: LiveStream
    }

    var body: some View {
        Group {
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        Button {
                            play(row.stream)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.title)
                                    .font(.headline)
                                    .lineLimit(2)
                                Text("\(row.channelName) · \(row.start.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("برامج قادمة")
                }
            }
        }
        .task(id: query) {
            await load()
        }
    }

    private func load() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            rows = []
            return
        }
        let now = Date()
        var descriptor = FetchDescriptor<EPGListing>(
            predicate: #Predicate { $0.title.localizedStandardContains(trimmed) && $0.end > now },
            sortBy: [SortDescriptor(\.start)]
        )
        descriptor.fetchLimit = 60
        guard let listings = try? modelContext.fetch(descriptor), !listings.isEmpty else {
            rows = []
            return
        }
        var byChannel: [String: LiveStream] = [:]
        for channelID in Set(listings.map(\.channelId)) {
            var streamDescriptor = FetchDescriptor<LiveStream>(
                predicate: #Predicate { $0.epgChannelId == channelID && !$0.isHidden }
            )
            streamDescriptor.fetchLimit = 1
            if let stream = try? modelContext.fetch(streamDescriptor).first {
                byChannel[channelID] = stream
            }
        }
        var seen = Set<String>()
        rows = listings.compactMap { listing in
            guard let stream = byChannel[listing.channelId] else { return nil }
            let key = "\(listing.channelId)|\(listing.title)|\(listing.start.timeIntervalSince1970)"
            guard seen.insert(key).inserted else { return nil }
            return Row(
                id: listing.id,
                title: listing.title,
                channelName: stream.name,
                start: listing.start,
                end: listing.end,
                stream: stream
            )
        }
        .prefix(30)
        .map { $0 }
    }
}
