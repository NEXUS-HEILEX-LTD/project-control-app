import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ProjectControlApp
@testable import ProjectControlCore

/// What sessions say to this app at the end of an answer: something worth
/// remembering, and questions to another project.
@Suite("What sessions remember, and ask other projects", .timeLimit(.minutes(10)))
@MainActor
struct TalkCenterTests {
    private func isDone(_ session: LiveSession) -> Bool { session.result?.outcome == .finished && !session.isWorking }

    private func say(_ text: String, _ place: TestPlace, in name: String = "atlas", with tool: AgentProvider = .claude) async throws -> LiveSession {
        let session = place.model.center.new(tool, in: place.root.appendingPathComponent(name).path)
        session.send(text: "say: " + text)
        try #require(await place.waitUntil { isDone(session) })
        return session
    }

    @Test("A session proposes what is worth remembering, and the owner keeps it", arguments: AgentProvider.allCases)
    func notes(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(tool); defer { place.remove() }
        let model = place.model, center = model.center, atlas = try #require(place.project("atlas")).id
        _ = try await say("Done.\nNOTE: The build needs Node 22.", place, with: tool)
        let note = try #require(center.context(of: atlas).proposed.first)
        #expect(note.text == "The build needs Node 22." && center.context(of: atlas).kept.isEmpty)
        // No session hears of it before that.
        #expect(center.told(in: place.atlas).words?.contains("Node 22") == false)
        center.setUp(atlas) { $0.keep(note.id) }
        #expect(center.told(in: place.atlas).words?.contains("- The build needs Node 22.") == true)
        center.setUp(atlas) { $0.keepsNotes = true }
        _ = try await say("NOTE: Tests run with make.", place, with: tool)
        #expect(center.context(of: atlas).kept.map(\.text) == ["The build needs Node 22.", "Tests run with make."])
        center.setUp(atlas) { $0.takesNotes = false }
        _ = try await say("NOTE: Another one.", place, with: tool)
        #expect(center.context(of: atlas).notes.count == 2)
        await center.shutdown()
    }

    @Test("A question goes to the other project when the owner lets it through, and the answer comes back", arguments: AgentProvider.allCases)
    func once(tool: AgentProvider) async throws {
        let place = try await TestPlace.fleet(tool); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        let asker = try await say("I need something.\nASK Harbor: Which port?", place, with: tool)
        let talk = try #require(talks.waiting().first)
        #expect(talk.from == atlas && talk.to == harbor && talk.asker == asker.address && talk.text == "Which port?" && talks.name(talk) == "harbor")
        #expect(talks.waiting(in: harbor).count == 1 && center.sessions.count == 1)
        await talks.allow(talk.id)
        let answerer = try #require(center.sessions.first { $0 !== asker })
        #expect(answerer.folder == place.root.appendingPathComponent("harbor").path && answerer.isByItself && answerer.title == "Question from atlas")
        #expect(await place.waitUntil { talks.talks.isEmpty && isDone(asker) && place.sent.count == 3 })
        #expect(place.sent[1].hasPrefix("A session of another project of mine, “atlas”") && place.sent[1].contains("-----\nWhich port?\n-----END "))
        #expect(place.sent[2].hasPrefix("“harbor” has answered your question “Which port?”") && place.sent[2].contains("-----\nHello from the fixture\n-----END "))
        #expect(center.context(of: harbor).friends.isEmpty)
        // The next one goes to the same session there.
        asker.send(text: "say: ASK harbor: And the host?")
        #expect(await place.waitUntil { talks.waiting().count == 1 })
        await talks.allow(try #require(talks.waiting().first).id)
        #expect(await place.waitUntil { talks.talks.isEmpty && isDone(asker) } && center.sessions.count == 2)
        await center.shutdown()
    }

    @Test("Where the owner always allows it, a few go by themselves, and more wait")
    func always() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, atlas = try #require(place.project("atlas")).id, harbor = try #require(place.project("harbor")).id
        let asker = try await say("ASK harbor: Question 0?", place)
        await talks.allow(try #require(talks.waiting().first).id, always: true)
        #expect(center.context(of: harbor).friends == [atlas.rawValue] && center.context(of: atlas).friends == [harbor.rawValue])
        #expect(await place.waitUntil { talks.talks.isEmpty && isDone(asker) })
        for number in 1...TalkCenter.mostByThemselves {
            asker.send(text: "say: ASK harbor: Question \(number)?")
            #expect(await place.waitUntil { place.sent.contains { $0.contains("your question “Question \(number)?”") } && talks.talks.isEmpty && isDone(asker) }, "\(number)")
        }
        asker.send(text: "say: ASK harbor: One too many?")
        #expect(await place.waitUntil { talks.waiting().count == 1 && isDone(asker) })
        // The same question is not asked twice.
        asker.send(text: "say: ASK harbor: One too many?")
        #expect(await place.waitUntil { isDone(asker) && place.sent.last == "say: ASK harbor: One too many?" })
        #expect(talks.waiting().count == 1)
        talks.drop(try #require(talks.waiting().first).id)
        #expect(talks.talks.isEmpty && center.choices.talks.isEmpty)
        // Neither does one reach a project that is paused, or that wants none.
        center.setUp(harbor) { $0.talks = false; $0.friends = [] }
        #expect(center.told(in: place.root.appendingPathComponent("harbor").path).words?.contains("ASK") != true)
        _ = try await say("ASK atlas: Anybody?", place, in: "harbor")
        #expect(talks.talks.isEmpty)
        await center.shutdown()
    }

    @Test("The owner says which project is meant, and what is under way is not lost with the app")
    func unknown() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, harbor = try #require(place.project("harbor")).id
        _ = try await say("ASK the port: Which one?\nASK atlas: Myself?", place)
        #expect(talks.waiting().map(\.to) == [nil, nil] && talks.waiting().map(\.name) == ["the port", "atlas"])
        let id = try #require(talks.waiting().first).id
        await talks.allow(id)
        #expect(talks[id]?.stage == .asked && center.sessions.count == 1)
        talks.choose(harbor, for: id)
        #expect(talks[id]?.to == harbor)
        await center.shutdown()

        let next = place.restart()
        try await next.open(place.store)
        #expect(next.talks.waiting().count == 2 && next.talks[id]?.to == harbor)
        // The session that asked is not open here any more. It gets its answer.
        #expect(next.center.sessions.isEmpty)
        await next.talks.allow(id)
        #expect(await place.waitUntil { next.talks[id] == nil && place.sent.last?.contains("no order of mine") == true })
        await next.center.shutdown()
    }

    @Test("A project that the owner has paused gets the answer when it goes on")
    func paused() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center, atlas = try #require(place.project("atlas")).id
        let asker = try await say("ASK harbor: Which port?", place)
        let id = try #require(talks.waiting().first).id
        await talks.allow(id)
        model.routines.pause(atlas)
        #expect(await place.waitUntil { talks[id]?.stage == .answered })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(place.sent.count == 2 && talks.waiting().count == 1 && talks[id]?.problem == nil && !asker.isWorking)
        model.routines.resume(atlas)
        #expect(await place.waitUntil { talks.talks.isEmpty && place.sent.count == 3 && isDone(asker) })
        #expect(place.sent[2].hasPrefix("“harbor” has answered your question"))
        await center.shutdown()
    }

    @Test("Without an answer the question waits again, with the reason")
    func unanswered() async throws {
        let place = try await TestPlace.fleet(); defer { place.remove() }
        let model = place.model, talks = model.talks!, center = model.center
        _ = try await say("ASK harbor: Which port?", place)
        let id = try #require(talks.waiting().first).id
        await talks.allow(id)
        let answerer = try #require(center.session(talks[id]?.answerer))
        answerer.stop()
        #expect(await place.waitUntil { talks[id] == nil || talks[id]?.stage == .asked })
        if let talk = talks[id] { #expect(talk.problem?.isEmpty == false && talk.answerer == nil) }
        await center.shutdown()
    }
}
