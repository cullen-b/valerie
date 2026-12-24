import Foundation
import Testing
@testable import ValerieCore

struct UsageTests {
    private let a = "0000000000000000000000000000000a", b = "0000000000000000000000000000000b"

    @Test func offUnlessYouOptIn() throws {
        #expect(DeviceSettings().usage.share == .nothing)
        #expect(Usage().next(others: [a], day: 100) == nil)
        // From a version that didn't have it, or with something in it that this one doesn't know.
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"welcomed":true}"#.utf8)).usage == Usage())
        #expect(try JSONDecoder().decode(DeviceSettings.self, from: Data(#"{"usage":{"share":"everything"}}"#.utf8)).usage == Usage())
    }

    @Test func oneMessageADayWithOnlyWhatItSays() throws {
        let first = try #require(Usage(share: .withoutID).next(others: [a], day: 100))
        #expect(first == (#"{"app":"ios","days":0}"#, nil, 100))
        let then = Usage(share: .withoutID, last: 100)
        #expect(then.next(others: [], day: 100) == nil)
        #expect(then.next(others: [], day: 103)?.text == #"{"app":"ios","days":3}"#)
        #expect(then.next(others: [], day: 500)?.text == #"{"app":"ios","days":30}"#)
        #expect(then.next(others: [], day: 90)?.text == #"{"app":"ios","days":1}"#)
    }

    @Test func devicesSettleOnOneRandomID() throws {
        let new = try #require(Usage(share: .withID).next(others: [], day: 100)), id = try #require(new.id)
        #expect(id.count == 32 && new.text == #"{"app":"ios","days":0,"id":"\#(id)"}"#)
        #expect(Usage(share: .withID).next(others: [], day: 100)?.id != id)
        #expect(Usage(share: .withID, id: b, last: 99).next(others: ["me@example.com", a], day: 100)?.id == a)
        #expect(Usage(share: .withID, id: a, last: 99).next(others: [b], day: 100)?.id == a)
    }

    @Test func optingOutTakesTheIDBack() {
        for share in [Usage.Share.nothing, .withoutID] {
            let u = Usage(share: share, id: a, last: 100)
            #expect(u.idToSync == nil)
            #expect(u.next(others: [], day: 100)! == (#"{"forget":"\#(a)"}"#, nil, 100))
            #expect(Usage(share: share, id: nil, last: 100).next(others: [], day: 100) == nil)
        }
    }
}
