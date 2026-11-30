import Foundation
import Testing
@testable import Core

@Suite("Bodegas · traspasos e inventario inicial por bodega")
struct WarehouseTests {
    func day(_ month: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: 2026, month: month, day: 1))!
    }

    /// Enero 2 a $3.000, febrero 2 a $3.200, marzo 2 a $3.500.
    var lots: [InventoryLot] {
        [
            InventoryLot(id: "ene", productId: "p", receivedAt: day(1), quantity: 2, unitCost: Money(pesos: 3000), source: .purchased),
            InventoryLot(id: "feb", productId: "p", receivedAt: day(2), quantity: 2, unitCost: Money(pesos: 3200), source: .purchased),
            InventoryLot(id: "mar", productId: "p", receivedAt: day(3), quantity: 2, unitCost: Money(pesos: 3500), source: .purchased),
        ]
    }

    @Test func names() {
        #expect(WarehouseRules.isValidName("Auto", existing: ["Casa", "Maleta"]))
        #expect(!WarehouseRules.isValidName("  ", existing: []))
        #expect(!WarehouseRules.isValidName(" maleta ", existing: ["Maleta"]))
        #expect(!WarehouseRules.isValidName("NEGOCIO", existing: ["Negócio"]))
    }

    @Test func transferFollowsCostingMethod() {
        let fifo = WarehouseRules.transferPlan(3, from: lots, method: .fifo)
        #expect(fifo.moves.map { $0.lotId } == ["ene", "feb"])
        #expect(fifo.moves.map { $0.quantity } == [2, 1])
        #expect(fifo.shortage == 0)

        let lifo = WarehouseRules.transferPlan(1, from: lots, method: .lifo)
        #expect(lifo.moves.map { $0.lotId } == ["mar"])
    }

    @Test func transferReportsShortage() {
        let plan = WarehouseRules.transferPlan(8, from: lots, method: .fifo)
        #expect(plan.movedUnits == 6)
        #expect(plan.shortage == 2)
    }

    @Test func initialInventorySplitsWhatRemains() {
        // Compró 6, cuenta 1 en Maleta (bodega de venta) y 3 en Casa: 2 ventas previas (los de enero).
        let plan = WarehouseRules.initialInventoryPlan(lots: lots, counts: ["casa": 3, "maleta": 1],
                                                       warehouseOrder: ["maleta", "casa", "negocio"])
        #expect(plan.priorSales.allocations.map(\.lotId) == ["ene"])
        #expect(plan.priorSales.allocations.map(\.quantity) == [2])
        #expect(plan.placements == [
            LotPlacement(lotId: "feb", warehouseId: "maleta", quantity: 1),
            LotPlacement(lotId: "feb", warehouseId: "casa", quantity: 1),
            LotPlacement(lotId: "mar", warehouseId: "casa", quantity: 2),
        ])
        #expect(plan.surplus.isEmpty)
    }

    @Test func initialInventoryWithSurplus() {
        // Compró 6 y cuenta 5 en Casa y 3 en Negocio: sin ventas previas, sobran 2 en Negocio.
        let plan = WarehouseRules.initialInventoryPlan(lots: lots, counts: ["casa": 5, "negocio": 3],
                                                       warehouseOrder: ["casa", "negocio"])
        #expect(plan.priorSales.allocations.isEmpty)
        #expect(plan.placements.reduce(0) { $0 + $1.quantity } == 6)
        #expect(plan.placements.filter { $0.warehouseId == "casa" }.reduce(0) { $0 + $1.quantity } == 5)
        #expect(plan.surplus == ["negocio": 2])
    }

    @Test func initialInventoryCountedNothing() {
        let plan = WarehouseRules.initialInventoryPlan(lots: lots, counts: [:], warehouseOrder: ["casa"])
        #expect(plan.priorSales.allocations.reduce(0) { $0 + $1.quantity } == 6)
        #expect(plan.placements.isEmpty)
        #expect(plan.surplus.isEmpty)
    }

    @Test func replenishmentUpToMinimum() {
        let result = WarehouseRules.replenishment(here: ["kaiak": 1, "ekos": 3, "humor": 0],
                                                  elsewhere: ["kaiak": 5, "ekos": 2, "humor": 1, "luna": 0], minimum: 2)
        #expect(result == ["kaiak": 1, "humor": 1])
    }

    @Test func valueAtLotCost() {
        let lots = self.lots + [InventoryLot(id: "x", productId: "p", receivedAt: day(4), quantity: 1, unitCost: nil, source: .unknown)]
        let value = WarehouseRules.value(of: lots)
        #expect(value.units == 7)
        #expect(value.cost == Money(pesos: 2 * 3000 + 2 * 3200 + 2 * 3500))
        #expect(value.unitsWithoutCost == 1)
    }

    @Test func voiceTransfer() {
        #expect(CommandGrammar.interpret("mueve tres kaiak a la maleta", context: .global)
                == [.transfer(quantity: 3, product: .text("kaiak"), to: "maleta", from: nil)])
        #expect(CommandGrammar.interpret("pasa dos del 12345 desde casa al negocio", context: .global)
                == [.transfer(quantity: 2, product: .sku("12345"), to: "negocio", from: "casa")])
        #expect(CommandGrammar.interpret("lleva el ekos al negocio", context: .global)
                == [.transfer(quantity: 1, product: .text("ekos"), to: "negocio", from: nil)])
    }

    @Test func voiceStockInWarehouse() {
        #expect(CommandGrammar.interpret("cuántos ekos hay en la maleta", context: .global)
                == [.query(.stockIn(.text("ekos"), warehouse: "maleta"))])
        #expect(CommandGrammar.interpret("cuánto me queda de kaiak", context: .global) == [.query(.stock(.text("kaiak")))])
    }

    @Test func productNeverPurchasedButCounted() {
        let plan = WarehouseRules.initialInventoryPlan(lots: [], counts: ["maleta": 2], warehouseOrder: ["casa", "maleta"])
        #expect(plan.placements.isEmpty)
        #expect(plan.surplus == ["maleta": 2])
    }
}
