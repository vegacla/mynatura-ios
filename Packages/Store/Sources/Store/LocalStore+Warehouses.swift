import Core
import Foundation
import Persistence
import SwiftData

/// Lo que falta en la bodega de venta para registrar una venta, y dónde hay.
public struct MissingStock: Equatable, Sendable, Identifiable {
    public let productId: String
    public let productName: String
    public let missing: Int
    /// Unidades en las otras bodegas (suma).
    public let elsewhere: Int
    /// "Casa 4 · Negocio 1"
    public let sourcesText: String

    public var id: String { productId }
    public var canBring: Bool { elsewhere >= missing }
}

/// Bodegas (docs/warehouses-proposal.md): cada lote está en una bodega; el stock de una bodega es la suma de sus lotes.
/// Un traspaso divide lotes sin cambiar su costo ni su fecha, así que el costeo y las ganancias no cambian.
extension LocalStore {
    // MARK: Bodegas

    public func warehouses(sellerId: String, includeArchived: Bool = false) -> [Warehouse] {
        fetchAll(FetchDescriptor<Warehouse>(predicate: #Predicate { $0.sellerId == sellerId },
                                            sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]))
            .filter { includeArchived || !$0.isArchived }
    }

    /// La primera vez crea Casa, Negocio y Maleta, y deja en la principal los lotes y movimientos sin bodega.
    /// Devuelve la bodega principal.
    @discardableResult
    public func ensureWarehouses(sellerId: String) -> String {
        var all = warehouses(sellerId: sellerId, includeArchived: true)
        if all.isEmpty {
            for (index, name) in WarehouseRules.defaultNames.enumerated() {
                let warehouse = Warehouse(sellerId: sellerId, name: name, sortOrder: index)
                context.insert(warehouse)
                all.append(warehouse)
            }
        }
        let principal = (all.first { !$0.isArchived } ?? all[0]).id
        for lot in fetchAll(FetchDescriptor<InventoryLotRecord>(predicate: #Predicate { $0.sellerId == sellerId }))
        where lot.warehouseId == nil {
            lot.warehouseId = principal
        }
        for event in fetchAll(FetchDescriptor<InventoryEventRecord>(predicate: #Predicate { $0.sellerId == sellerId }))
        where event.warehouseId == nil {
            event.warehouseId = principal
        }
        if context.hasChanges { save() }
        return principal
    }

    /// La primera bodega vigente (donde quedan los datos anteriores a las bodegas).
    func principalWarehouseId(sellerId: String) -> String {
        warehouses(sellerId: sellerId).first?.id ?? ensureWarehouses(sellerId: sellerId)
    }

    /// Última bodega usada; si ya no existe, la principal.
    public func activeWarehouseId(sellerId: String) -> String {
        let active = warehouses(sellerId: sellerId)
        if let id = settings(sellerId: sellerId).activeWarehouseId, active.contains(where: { $0.id == id }) { return id }
        return active.first?.id ?? ensureWarehouses(sellerId: sellerId)
    }

    public func setActiveWarehouse(_ warehouseId: String, sellerId: String) {
        let current = settings(sellerId: sellerId)
        guard current.activeWarehouseId != warehouseId else { return }
        current.activeWarehouseId = warehouseId
        save()
    }

    func warehouseName(_ id: String, sellerId: String) -> String {
        warehouses(sellerId: sellerId, includeArchived: true).first { $0.id == id }?.name ?? "Bodega"
    }

    public func createWarehouse(sellerId: String, name: String) -> Result<String, ActionError> {
        let all = warehouses(sellerId: sellerId, includeArchived: true)
        let clean = WarehouseRules.normalizedName(name)
        if let archived = all.first(where: { $0.isArchived && !WarehouseRules.isValidName(clean, existing: [$0.name]) }) {
            archived.archivedAt = nil
            save()
            return .success(archived.id)
        }
        guard WarehouseRules.isValidName(clean, existing: all.map(\.name)) else {
            return .failure(ActionError(clean.isEmpty ? "Ingresa el nombre de la bodega." : "Ya tienes una bodega con ese nombre."))
        }
        let warehouse = Warehouse(sellerId: sellerId, name: clean, sortOrder: (all.map(\.sortOrder).max() ?? -1) + 1)
        context.insert(warehouse)
        save()
        return .success(warehouse.id)
    }

    public func renameWarehouse(_ warehouseId: String, sellerId: String, name: String) -> ActionError? {
        let all = warehouses(sellerId: sellerId, includeArchived: true)
        guard let warehouse = all.first(where: { $0.id == warehouseId }) else { return ActionError("Bodega no encontrada.") }
        let clean = WarehouseRules.normalizedName(name)
        guard WarehouseRules.isValidName(clean, existing: all.filter { $0.id != warehouseId }.map(\.name)) else {
            return ActionError(clean.isEmpty ? "Ingresa el nombre de la bodega." : "Ya tienes una bodega con ese nombre.")
        }
        warehouse.name = clean
        save()
        return nil
    }

    /// Archiva una bodega vacía. Debe quedar al menos una.
    public func archiveWarehouse(_ warehouseId: String, sellerId: String) -> ActionError? {
        // Lo histórico sin bodega queda fijo en la principal actual antes de cambiar cuál es.
        ensureWarehouses(sellerId: sellerId)
        let active = warehouses(sellerId: sellerId)
        guard let warehouse = active.first(where: { $0.id == warehouseId }) else { return ActionError("Bodega no encontrada.") }
        guard active.count > 1 else { return ActionError("Debe quedar al menos una bodega.") }
        let principal = active[0].id
        let units = fetchAll(FetchDescriptor<InventoryLotRecord>(predicate: #Predicate { $0.sellerId == sellerId }))
            .filter { ($0.warehouseId ?? principal) == warehouseId }
            .reduce(0) { $0 + max($1.remaining, 0) }
        guard units == 0 else {
            return ActionError("\(warehouse.name) tiene \(units) unidad(es). Muévelas a otra bodega antes de archivarla.")
        }
        for count in fetchAll(FetchDescriptor<InitialInventoryCount>(predicate: #Predicate { $0.sellerId == sellerId }))
        where count.warehouseId == warehouseId {
            context.delete(count)
        }
        warehouse.archivedAt = .now
        if settings(sellerId: sellerId).activeWarehouseId == warehouseId { settings(sellerId: sellerId).activeWarehouseId = nil }
        save()
        return nil
    }

    /// Sube o baja una bodega en la lista (la primera es la principal).
    public func moveWarehouse(_ warehouseId: String, sellerId: String, up: Bool) {
        var list = warehouses(sellerId: sellerId)
        guard let index = list.firstIndex(where: { $0.id == warehouseId }) else { return }
        let target = up ? index - 1 : index + 1
        guard list.indices.contains(target) else { return }
        // Fija las bodegas sin bodega a la principal actual antes de cambiarla.
        ensureWarehouses(sellerId: sellerId)
        list.swapAt(index, target)
        for (order, warehouse) in list.enumerated() { warehouse.sortOrder = order }
        save()
    }

    // MARK: Stock por bodega

    func lotRecords(productId: String, warehouseId: String, sellerId: String) -> [InventoryLotRecord] {
        let principal = principalWarehouseId(sellerId: sellerId)
        return lotRecords(productId: productId).filter { ($0.warehouseId ?? principal) == warehouseId }
    }

    func availableStock(productId: String, warehouseId: String, sellerId: String) -> Int {
        lotRecords(productId: productId, warehouseId: warehouseId, sellerId: sellerId).reduce(0) { $0 + max($1.remaining, 0) }
    }

    /// Unidades por bodega (solo las que tienen stock).
    public func stockByWarehouse(productId: String, sellerId: String) -> [String: Int] {
        let principal = principalWarehouseId(sellerId: sellerId)
        var result: [String: Int] = [:]
        for lot in lotRecords(productId: productId) where lot.remaining > 0 {
            result[lot.warehouseId ?? principal, default: 0] += lot.remaining
        }
        return result
    }

    /// Saca `quantity` unidades de un lote y las deja en otra bodega, con el mismo costo, fecha y origen.
    @discardableResult
    func splitLot(_ record: InventoryLotRecord, quantity: Int, to warehouseId: String) -> InventoryLotRecord? {
        let moved = min(quantity, record.remaining)
        guard moved > 0 else { return nil }
        if moved == record.remaining, record.remaining == record.quantity {
            record.warehouseId = warehouseId
            return record
        }
        record.remaining -= moved
        record.quantity -= moved
        let copy = InventoryLotRecord(sellerId: record.sellerId, productId: record.productId, receivedAt: record.receivedAt,
                                      quantity: moved, unitCost: record.unitCost, source: record.source, origin: record.origin,
                                      naturaOrderLineId: record.naturaOrderLineId, note: record.note,
                                      suggestedPesos: record.suggestedPesos, warehouseId: warehouseId)
        copy.sourceRaw = record.sourceRaw
        copy.originRaw = record.originRaw
        context.insert(copy)
        return copy
    }

    /// Mueve unidades entre bodegas (sin guardar). Devuelve cuántas se movieron.
    @discardableResult
    func transferUnits(sellerId: String, productId: String, from: String, to: String, quantity: Int,
                       note: String? = nil) -> Int {
        guard from != to, quantity > 0 else { return 0 }
        let records = lotRecords(productId: productId, warehouseId: from, sellerId: sellerId)
        let plan = WarehouseRules.transferPlan(quantity, from: records.map(\.lot), method: costingMethod(sellerId: sellerId))
        for move in plan.moves {
            guard let record = records.first(where: { $0.id == move.lotId }) else { continue }
            splitLot(record, quantity: move.quantity, to: to)
        }
        let moved = plan.movedUnits
        guard moved > 0 else { return 0 }
        let transferId = UUID().uuidString.lowercased()
        let fromName = warehouseName(from, sellerId: sellerId)
        let toName = warehouseName(to, sellerId: sellerId)
        let suffix = note.map { " · \($0)" } ?? ""
        addEvent(sellerId: sellerId, productId: productId, kind: .transfer, quantity: -moved,
                 note: "\(fromName) → \(toName)\(suffix)", warehouseId: from, transferId: transferId)
        addEvent(sellerId: sellerId, productId: productId, kind: .transfer, quantity: moved,
                 note: "\(fromName) → \(toName)\(suffix)", warehouseId: to, transferId: transferId)
        refreshStock(productId: productId, sellerId: sellerId)
        return moved
    }

    /// Traspaso entre bodegas: el total del producto no cambia.
    public func transferStock(sellerId: String, productId: String, from: String, to: String, quantity: Int) -> ActionError? {
        guard from != to else { return ActionError("Elige dos bodegas distintas.") }
        guard quantity > 0 else { return ActionError("La cantidad debe ser mayor a cero.") }
        let available = availableStock(productId: productId, warehouseId: from, sellerId: sellerId)
        guard quantity <= available else {
            return ActionError("En \(warehouseName(from, sellerId: sellerId)) hay \(available) unidad(es).")
        }
        transferUnits(sellerId: sellerId, productId: productId, from: from, to: to, quantity: quantity)
        save()
        return nil
    }

    /// Trae a `warehouseId` lo que falta desde las otras bodegas, en el orden de la lista. Devuelve lo traído.
    @discardableResult
    func bringStock(sellerId: String, productId: String, missing: Int, to warehouseId: String) -> Int {
        var pending = missing
        for source in warehouses(sellerId: sellerId) where source.id != warehouseId && pending > 0 {
            let here = availableStock(productId: productId, warehouseId: source.id, sellerId: sellerId)
            guard here > 0 else { continue }
            pending -= transferUnits(sellerId: sellerId, productId: productId, from: source.id, to: warehouseId,
                                     quantity: min(here, pending), note: "para vender")
        }
        return missing - pending
    }

    /// Traspaso de varios productos (armar la maleta). Valida todo antes de mover.
    public func transferStock(sellerId: String, from: String, to: String, lines: [String: Int]) -> Result<Int, ActionError> {
        guard from != to else { return .failure(ActionError("Elige dos bodegas distintas.")) }
        let wanted = lines.filter { $0.value > 0 }
        guard !wanted.isEmpty else { return .failure(ActionError("Agrega al menos un producto.")) }
        for (productId, quantity) in wanted {
            let available = availableStock(productId: productId, warehouseId: from, sellerId: sellerId)
            if quantity > available {
                let name = product(id: productId)?.name ?? "Un producto"
                return .failure(ActionError("\(name): en \(warehouseName(from, sellerId: sellerId)) hay \(available)."))
            }
        }
        var moved = 0
        for (productId, quantity) in wanted.sorted(by: { $0.key < $1.key }) {
            moved += transferUnits(sellerId: sellerId, productId: productId, from: from, to: to, quantity: quantity)
        }
        save()
        return .success(moved)
    }

    /// Reposición: trae a `warehouseId` lo indicado de cada producto desde las otras bodegas (en su orden).
    public func replenish(sellerId: String, warehouseId: String, lines: [String: Int]) -> Int {
        var moved = 0
        for (productId, quantity) in lines.sorted(by: { $0.key < $1.key }) where quantity > 0 {
            moved += bringStock(sellerId: sellerId, productId: productId, missing: quantity, to: warehouseId)
        }
        save()
        return moved
    }

    /// Valor del inventario de cada bodega, a costo de cada lote.
    public func inventoryValues(sellerId: String) -> [String: InventoryValue] {
        let principal = principalWarehouseId(sellerId: sellerId)
        let lots = fetchAll(FetchDescriptor<InventoryLotRecord>(predicate: #Predicate { $0.sellerId == sellerId && $0.remaining > 0 }))
        return Dictionary(grouping: lots, by: { $0.warehouseId ?? principal })
            .mapValues { WarehouseRules.value(of: $0.map(\.lot)) }
    }

    /// Bodega cuyo nombre coincide con lo dicho ("la maleta", "negocio"), sin distinguir mayúsculas ni tildes.
    public func warehouse(named spoken: String, sellerId: String) -> Warehouse? {
        let key = VoiceText.fold(spoken).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        let list = warehouses(sellerId: sellerId)
        return list.first { VoiceText.fold($0.name) == key }
            ?? list.first { VoiceText.fold($0.name).contains(key) || key.contains(VoiceText.fold($0.name)) }
    }

    /// Productos del carro que no alcanzan en la bodega de venta, con lo que hay en las otras.
    public func missingStock(sellerId: String, lines: [SaleDraftLine], warehouseId: String) -> [MissingStock] {
        var requested: [String: Int] = [:]
        for line in lines { requested[line.productId, default: 0] += line.quantity }
        let others = warehouses(sellerId: sellerId).filter { $0.id != warehouseId }
        return requested.keys.sorted().compactMap { productId in
            let here = availableStock(productId: productId, warehouseId: warehouseId, sellerId: sellerId)
            let wanted = requested[productId] ?? 0
            guard wanted > here, let product = product(id: productId) else { return nil }
            let sources = others.compactMap { warehouse -> (String, Int)? in
                let units = availableStock(productId: productId, warehouseId: warehouse.id, sellerId: sellerId)
                return units > 0 ? (warehouse.name, units) : nil
            }
            return MissingStock(productId: productId, productName: product.name, missing: wanted - here,
                                elsewhere: sources.reduce(0) { $0 + $1.1 },
                                sourcesText: sources.map { "\($0.0) \($0.1)" }.joined(separator: " · "))
        }
    }

    // MARK: Inventario inicial por bodega (borrador)

    /// Conteo en curso: bodega → producto → unidades.
    public func initialInventoryDraft(sellerId: String) -> [String: [String: Int]] {
        var result: [String: [String: Int]] = [:]
        for count in fetchAll(FetchDescriptor<InitialInventoryCount>(predicate: #Predicate { $0.sellerId == sellerId }))
        where count.quantity > 0 {
            result[count.warehouseId, default: [:]][count.productId] = count.quantity
        }
        return result
    }

    /// Guarda el conteo de un producto en una bodega (queda aunque se salga de la pantalla).
    public func setInitialInventoryCount(sellerId: String, warehouseId: String, productId: String, quantity: Int) {
        let key = InitialInventoryCount.key(sellerId: sellerId, warehouseId: warehouseId, productId: productId)
        let existing = fetchAll(FetchDescriptor<InitialInventoryCount>(predicate: #Predicate { $0.key == key })).first
        let value = max(quantity, 0)
        if let existing {
            if value == 0 {
                context.delete(existing)
            } else {
                existing.quantity = value
                existing.updatedAt = .now
            }
        } else if value > 0 {
            context.insert(InitialInventoryCount(sellerId: sellerId, warehouseId: warehouseId, productId: productId, quantity: value))
        }
        save()
    }

    /// Borra el conteo en curso de una bodega (o de todas).
    public func clearInitialInventoryDraft(sellerId: String, warehouseId: String? = nil) {
        for count in fetchAll(FetchDescriptor<InitialInventoryCount>(predicate: #Predicate { $0.sellerId == sellerId }))
        where warehouseId == nil || count.warehouseId == warehouseId {
            context.delete(count)
        }
        save()
    }

    /// Hay un inventario inicial a medio contar (aviso en venta y recepción).
    public func hasInitialInventoryDraft(sellerId: String) -> Bool {
        var descriptor = FetchDescriptor<InitialInventoryCount>(predicate: #Predicate { $0.sellerId == sellerId })
        descriptor.fetchLimit = 1
        return !fetchAll(descriptor).isEmpty && settings(sellerId: sellerId).initialInventoryAt == nil
    }
}
