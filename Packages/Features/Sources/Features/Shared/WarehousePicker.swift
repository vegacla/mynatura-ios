import Persistence
import SwiftData
import SwiftUI

/// Elige la bodega (docs/warehouses-proposal.md). Con una sola bodega no se muestra.
struct WarehousePicker: View {
    let title: String
    @Binding var selection: String
    let warehouses: [Warehouse]

    var body: some View {
        if warehouses.count > 1 {
            Picker(title, selection: $selection) {
                ForEach(warehouses, id: \.id) { warehouse in
                    Text(warehouse.name).tag(warehouse.id)
                }
            }
        }
    }
}

extension Warehouse {
    /// Bodegas vigentes de la consultora, en su orden (la primera es la principal).
    @MainActor
    static func activeQuery(sellerId: String) -> Query<Warehouse, [Warehouse]> {
        Query(filter: #Predicate<Warehouse> { $0.sellerId == sellerId && $0.archivedAt == nil },
              sort: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)])
    }
}

/// Unidades por bodega a partir de los lotes (un lote sin bodega está en la principal).
enum WarehouseStock {
    static func units(_ lots: [InventoryLotRecord], principal: String?) -> [String: Int] {
        var result: [String: Int] = [:]
        for lot in lots where lot.remaining > 0 {
            guard let id = lot.warehouseId ?? principal else { continue }
            result[id, default: 0] += lot.remaining
        }
        return result
    }

    /// "Casa 3 · Maleta 1" (solo las que tienen stock).
    static func text(_ units: [String: Int], warehouses: [Warehouse]) -> String {
        warehouses.compactMap { warehouse in
            guard let count = units[warehouse.id], count > 0 else { return nil }
            return "\(warehouse.name) \(count)"
        }
        .joined(separator: " · ")
    }
}
