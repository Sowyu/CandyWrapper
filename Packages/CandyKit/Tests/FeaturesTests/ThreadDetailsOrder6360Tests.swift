import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// `resolveThreadDetailsOrder` and `moveThreadDetailsBlock` (6360 threadDetailsItems.test.ts, 314b013673).
struct ThreadDetailsOrder6360Tests {
    typealias Order = ThreadDetailsItems.Order

    private func settings(_ order: [String]) -> ClientSettings {
        var s = ClientSettings.defaults
        _ = s.apply(["threadDetailsOrder": .array(order.map(JSONValue.string))])
        return s
    }

    @Test func savedOrderFirstAndNewBlocksKeepTheirDefaultNeighbor() {
        #expect(Order.resolve(.defaults) == Order.defaultOrder)
        let moved = Order.resolve(settings(["usage", "environment", "nope", "usage"]))
        // A block the saved order never names follows its default predecessor, so context and machine load trail usage.
        #expect(moved.prefix(4) == ["usage", "context", "machineLoad", "environment"])
        #expect(moved.count == Order.defaultOrder.count && Set(moved) == Set(Order.defaultOrder))
        let partial = Order.resolve(settings(["branch", "environment"]))
        #expect(partial.prefix(4) == ["branch", "git", "repositories", "servers"])
        #expect(partial.suffix(4) == ["environment", "workspace", "openIn", "scripts"])
    }

    @Test func movingSavesAndTheDefaultOrderSavesAsEmpty() {
        let order = Order.defaultOrder
        let moved = Order.move(order, "machineLoad", to: "environment")
        #expect(moved.arrayValue?.first?.stringValue == "machineLoad")
        let back = Order.resolve(settings(moved.arrayValue!.compactMap(\.stringValue)))
        #expect(Order.move(back, "machineLoad", to: "context") == .array([]))
        #expect(Order.move(order, "unknown", to: "context").arrayValue?.count == order.count)
    }
}
