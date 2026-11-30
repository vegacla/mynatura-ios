import Core
import Foundation
import Persistence
import SwiftData

/// Inventario local (M2 de docs/local-first-migration.md): el iPhone es la fuente de verdad.
/// El stock es la suma de los lotes; cada salida consume lotes según el método de costeo y guarda su costo.
extension LocalStore {
    // MARK: Modo local

    func settings(sellerId: String) -> SellerSettings {
        if let existing = fetchAll(FetchDescriptor<SellerSettings>(predicate: #Predicate { $0.sellerId == sellerId })).first {
            return existing
        }
        let created = SellerSettings(sellerId: sellerId, issueStrategy: .fifo)
        context.insert(created)
        return created
    }

    public func costingMethod(sellerId: String) -> CostingMethod {
        fetchAll(FetchDescriptor<SellerSettings>(predicate: #Predicate { $0.sellerId == sellerId })).first?
            .costingMethod ?? .fifo
    }

    /// Cambia el método de costeo (local, sin conexión). Afecta las salidas futuras; las registradas no cambian.
    public func setCostingMethod(_ method: CostingMethod, sellerId: String) {
        settings(sellerId: sellerId).costingMethod = method
        save()
    }

    /// Una vez por instalación (M7): descarta la cola del backend y marca como sincronizado lo que quedó pendiente,
    /// para que no se muestren íconos de "sin sincronizar". No hay servidor al que enviarlo.
    public func finishLocalMigrationIfNeeded(sellerId: String) {
        let current = settings(sellerId: sellerId)
        let hasQueue = !fetchAll(FetchDescriptor<PendingMutation>(predicate: #Predicate { $0.sellerId == sellerId })).isEmpty
        guard current.localInventoryAdoptedAt == nil || hasQueue else { return }
        clearLegacyQueue(sellerId: sellerId)
        for event in fetchAll(FetchDescriptor<InventoryEventRecord>(predicate: #Predicate { $0.sellerId == sellerId && $0.isLocal })) {
            event.isLocal = false
        }
        for product in fetchAll(FetchDescriptor<CatalogProduct>(predicate: #Predicate { $0.sellerId == sellerId })) where product.syncState != .synced {
            product.syncState = .synced
        }
        for sale in fetchAll(FetchDescriptor<LocalSale>(predicate: #Predicate { $0.sellerId == sellerId })) where sale.syncState != .synced {
            sale.syncState = .synced
            sale.errorMessage = nil
        }
        for customer in fetchAll(FetchDescriptor<Customer>(predicate: #Predicate { $0.sellerId == sellerId })) where customer.syncState != .synced {
            customer.syncState = .synced
        }
        for order in fetchAll(FetchDescriptor<CustomerOrder>(predicate: #Predicate { $0.sellerId == sellerId })) where order.syncState != .synced {
            order.syncState = .synced
        }
        for line in fetchAll(FetchDescriptor<NaturaOrderLine>(predicate: #Predicate { $0.sellerId == sellerId })) {
            line.syncState = .synced
        }
        current.localInventoryAdoptedAt = current.localInventoryAdoptedAt ?? .now
        save()
    }

    // MARK: Lotes

    func lotRecords(productId: String) -> [InventoryLotRecord] {
        fetchAll(FetchDescriptor<InventoryLotRecord>(predicate: #Predicate { $0.productId == productId }))
    }

    /// Agrega stock como lote nuevo y recalcula el stock del producto.
    @discardableResult
    func addLot(sellerId: String, productId: String, quantity: Int, unitCost: Money?, source: CostSource,
                origin: LotOrigin, naturaOrderLineId: String? = nil, note: String? = nil, receivedAt: Date = .now,
                suggestedPesos: Int? = nil, warehouseId: String? = nil) -> InventoryLotRecord? {
        guard quantity > 0 else { return nil }
        let record = InventoryLotRecord(sellerId: sellerId, productId: productId, receivedAt: receivedAt, quantity: quantity,
                                        unitCost: unitCost, source: source, origin: origin,
                                        naturaOrderLineId: naturaOrderLineId, note: note, suggestedPesos: suggestedPesos,
                                        warehouseId: warehouseId ?? principalWarehouseId(sellerId: sellerId))
        context.insert(record)
        if let product = product(id: productId), let cost = unitCost, cost.pesos > 0,
           source == .purchased || source == .manual {
            product.lastPurchasePesos = cost.pesos
        }
        refreshStock(productId: productId, sellerId: sellerId)
        return record
    }

    /// Saca unidades según el método de costeo (de una bodega, o de todas si es nil); devuelve las asignaciones de costo.
    /// El precio de referencia de las unidades gratis usa el historial completo del producto.
    func consumeLots(sellerId: String, productId: String, quantity: Int, warehouseId: String? = nil) -> CostingResult {
        let history = lotRecords(productId: productId)
        let records = warehouseId.map { lotRecords(productId: productId, warehouseId: $0, sellerId: sellerId) } ?? history
        let result = CostingEngine.consume(quantity, from: records.map(\.lot), method: costingMethod(sellerId: sellerId),
                                           history: history.map(\.lot))
        let remaining = Dictionary(result.lots.map { ($0.id, $0.remaining) }, uniquingKeysWith: { first, _ in first })
        for record in records {
            if let value = remaining[record.id] { record.remaining = value }
        }
        refreshStock(productId: productId, sellerId: sellerId)
        return result
    }

    /// Stock del producto = suma de lo que queda en sus lotes.
    func refreshStock(productId: String, sellerId: String) {
        let total = lotRecords(productId: productId).reduce(0) { $0 + max($1.remaining, 0) }
        if let item = stockItem(productId: productId) {
            item.operationalQuantity = total
            item.theoreticalQuantity = total
        } else if let product = product(id: productId) {
            context.insert(StockItem(sellerProductId: productId, sellerId: sellerId, naturaSku: product.naturaSku,
                                     name: product.name, isSellable: product.isSellable,
                                     theoreticalQuantity: total, operationalQuantity: total, lastReconciledAt: nil))
        }
    }

    func availableStock(productId: String) -> Int {
        lotRecords(productId: productId).reduce(0) { $0 + max($1.remaining, 0) }
    }

    /// Evento del kardex (local, definitivo).
    func addEvent(sellerId: String, productId: String, kind: InventoryEventKind, quantity: Int, note: String?,
                  occurredAt: Date = .now, warehouseId: String? = nil, transferId: String? = nil) {
        context.insert(InventoryEventRecord(
            id: UUID().uuidString, sellerId: sellerId, sellerProductId: productId,
            kind: kind, quantity: quantity, note: note, occurredAt: occurredAt, isLocal: false,
            warehouseId: warehouseId ?? principalWarehouseId(sellerId: sellerId), transferId: transferId))
    }

    /// Completa el costo de un lote desconocido y revaloriza las salidas que lo usaron.
    public func completeLotCost(lotId: String, unitCost: Money) -> ActionError? {
        guard unitCost.pesos >= 0 else { return ActionError("El costo no puede ser negativo.") }
        guard let record = fetchAll(FetchDescriptor<InventoryLotRecord>(predicate: #Predicate { $0.id == lotId })).first else {
            return ActionError("Lote no encontrado.")
        }
        // Las partes del mismo lote repartidas en otras bodegas se completan juntas.
        let siblings = lotRecords(productId: record.productId).filter {
            $0.id != record.id && $0.source == .unknown && $0.receivedAt == record.receivedAt
                && $0.naturaOrderLineId == record.naturaOrderLineId && $0.originRaw == record.originRaw
        }
        let lotIds = [record.id] + siblings.map(\.id)
        for lot in [record] + siblings {
            lot.unitCost = unitCost
            lot.source = unitCost.pesos == 0 ? .free : .manual
        }
        let sellerId = record.sellerId
        for sale in fetchAll(FetchDescriptor<LocalSale>(predicate: #Predicate { $0.sellerId == sellerId })) {
            var changed = false
            let updated = sale.lines.map { line -> SaleLineSnapshot in
                guard let allocations = line.costAllocations, allocations.contains(where: { lotIds.contains($0.lotId) }) else { return line }
                var copy = line
                let revalued = lotIds.reduce(allocations) { CostingEngine.revalue($0, completing: $1, unitCost: unitCost) }
                copy.costAllocations = revalued
                copy.costUnitPesos = Self.unitCost(of: revalued, quantity: line.quantity)
                changed = true
                return copy
            }
            if changed { sale.lines = updated }
        }
        save()
        return nil
    }

    /// Costo unitario promedio de una salida; nil si quedó algo pendiente.
    static func unitCost(of allocations: [CostAllocation], quantity: Int) -> Int? {
        guard quantity > 0, !allocations.contains(where: { $0.basis == .pending }) else { return nil }
        let total = allocations.reduce(0) { $0 + ($1.totalCost?.pesos ?? 0) }
        return Int((Double(total) / Double(quantity)).rounded())
    }

    /// Lote de una línea de pedido Natura por su valor unitario: > 0 comprado, 0 gratis, sin valor desconocido.
    func lotClassification(for line: NaturaOrderLine) -> LotClassifier.Classification {
        guard let pesos = line.purchasePesos else { return LotClassifier.Classification(source: .unknown, unitCost: nil) }
        return pesos > 0
            ? LotClassifier.Classification(source: .purchased, unitCost: Money(pesos: pesos))
            : LotClassifier.Classification(source: .free, unitCost: .zero)
    }
}
