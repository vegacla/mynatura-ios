import Foundation

// Bodegas (docs/warehouses-proposal.md): el stock de cada bodega es la suma de sus lotes.
// Mover unidades divide un lote sin cambiar su costo ni su fecha; puro, se prueba en Linux.

/// Unidades de un lote que cambian de bodega (o que se asignan a una, en el inventario inicial).
public struct LotPlacement: Equatable, Sendable {
    public let lotId: String
    public let warehouseId: String
    public let quantity: Int

    public init(lotId: String, warehouseId: String, quantity: Int) {
        self.lotId = lotId
        self.warehouseId = warehouseId
        self.quantity = quantity
    }
}

public struct TransferPlan: Equatable, Sendable {
    /// Cuánto sale de cada lote de la bodega de origen.
    public let moves: [(lotId: String, quantity: Int)]
    /// Unidades pedidas que no hay en la bodega de origen.
    public let shortage: Int

    public var movedUnits: Int { moves.reduce(0) { $0 + $1.quantity } }

    public static func == (lhs: TransferPlan, rhs: TransferPlan) -> Bool {
        lhs.shortage == rhs.shortage
            && lhs.moves.map { $0.lotId } == rhs.moves.map { $0.lotId }
            && lhs.moves.map { $0.quantity } == rhs.moves.map { $0.quantity }
    }
}

/// Inventario inicial por bodega: ventas previas sobre el total y reparto de lo que queda.
public struct InitialInventoryPlan: Equatable, Sendable {
    /// Comprado − contado (todas las bodegas), con FIFO. Sin asignaciones si no falta nada.
    public let priorSales: CostingResult
    /// Lo que queda de cada lote, repartido en las bodegas según lo contado.
    public let placements: [LotPlacement]
    /// Contado de más por bodega (no hay lote que lo cubra): entra un lote nuevo.
    public let surplus: [String: Int]
}

public struct InventoryValue: Equatable, Sendable {
    public var units = 0
    public var cost = Money.zero
    /// Unidades de lotes con costo desconocido (no suman al valor).
    public var unitsWithoutCost = 0

    public init() {}
}

public enum WarehouseRules {
    /// Bodegas que se crean la primera vez; la primera es la principal.
    public static let defaultNames = ["Casa", "Negocio", "Maleta"]

    public static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nombre no vacío y sin repetir (sin distinguir mayúsculas ni tildes).
    public static func isValidName(_ name: String, existing: [String]) -> Bool {
        let clean = normalizedName(name)
        guard !clean.isEmpty else { return false }
        let key = foldedName(clean)
        return !existing.contains { foldedName($0) == key }
    }

    static func foldedName(_ name: String) -> String {
        normalizedName(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Qué unidades salen de la bodega de origen: primero las que el método de costeo haría salir primero,
    /// para que la bodega de destino reciba lo que conviene vender antes.
    public static func transferPlan(_ quantity: Int, from lots: [InventoryLot], method: CostingMethod) -> TransferPlan {
        var pending = max(quantity, 0)
        var moves: [(lotId: String, quantity: Int)] = []
        for lot in CostingEngine.consumptionOrder(lots, method: method) where pending > 0 {
            let taken = min(lot.remaining, pending)
            guard taken > 0 else { continue }
            moves.append((lot.id, taken))
            pending -= taken
        }
        return TransferPlan(moves: moves, shortage: pending)
    }

    /// Reposición de una bodega (p. ej. la maleta): cuánto traer de cada producto para llegar a `minimum` unidades,
    /// limitado a lo que hay en las otras bodegas. Solo productos que no alcanzan el mínimo y tienen stock en otra parte.
    public static func replenishment(here: [String: Int], elsewhere: [String: Int], minimum: Int) -> [String: Int] {
        var result: [String: Int] = [:]
        for (productId, other) in elsewhere where other > 0 {
            let current = max(here[productId] ?? 0, 0)
            guard current < minimum else { continue }
            result[productId] = min(minimum - current, other)
        }
        return result
    }

    /// Valor del inventario a costo de cada lote. Las unidades sin costo conocido no suman y se cuentan aparte.
    public static func value(of lots: [InventoryLot]) -> InventoryValue {
        var result = InventoryValue()
        for lot in lots where lot.remaining > 0 {
            result.units += lot.remaining
            if let cost = lot.unitCost {
                result.cost = result.cost + cost * lot.remaining
            } else {
                result.unitsWithoutCost += lot.remaining
            }
        }
        return result
    }

    /// Inventario inicial con varias bodegas (lotes de **un** producto).
    /// - La diferencia comprado − contado (sumando las bodegas) son ventas previas, con FIFO.
    /// - Lo que queda se reparte del lote más antiguo al más reciente, llenando las bodegas en `warehouseOrder`
    ///   (la de venta primero: así lo más antiguo se vende antes).
    /// - Lo contado de más queda como sobrante de la bodega que no alcanzó a llenarse.
    public static func initialInventoryPlan(lots: [InventoryLot], counts: [String: Int],
                                            warehouseOrder: [String]) -> InitialInventoryPlan {
        let available = lots.reduce(0) { $0 + max($1.remaining, 0) }
        let counted = counts.values.reduce(0) { $0 + max($1, 0) }
        let priorSales = CostingEngine.consume(max(available - counted, 0), from: lots, method: .fifo)

        let extra = counts.keys.filter { !warehouseOrder.contains($0) }.sorted()
        var targets: [(id: String, need: Int)] = (warehouseOrder + extra).compactMap { id -> (id: String, need: Int)? in
            let need = max(counts[id] ?? 0, 0)
            return need > 0 ? (id, need) : nil
        }

        var placements: [LotPlacement] = []
        var index = 0
        for lot in CostingEngine.consumptionOrder(priorSales.lots, method: .fifo) {
            var left = lot.remaining
            while left > 0, index < targets.count {
                let taken = min(left, targets[index].need)
                placements.append(LotPlacement(lotId: lot.id, warehouseId: targets[index].id, quantity: taken))
                left -= taken
                targets[index].need -= taken
                if targets[index].need == 0 { index += 1 }
            }
        }
        var surplus: [String: Int] = [:]
        for target in targets where target.need > 0 { surplus[target.id] = target.need }
        return InitialInventoryPlan(priorSales: priorSales, placements: placements, surplus: surplus)
    }
}
