import Foundation
import SwiftData

/// Bodega (docs/warehouses-proposal.md): Casa, Negocio, Maleta… El stock de cada una sale de sus lotes.
@Model
public final class Warehouse {
    @Attribute(.unique) public var id: String
    public var sellerId: String
    public var name: String
    public var sortOrder: Int
    public var createdAt: Date
    /// Archivada: no aparece para elegir (solo se puede archivar sin stock).
    public var archivedAt: Date?

    public init(id: String = UUID().uuidString.lowercased(), sellerId: String, name: String, sortOrder: Int,
                createdAt: Date = .now) {
        self.id = id
        self.sellerId = sellerId
        self.name = name
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    public var isArchived: Bool { archivedAt != nil }
}

/// Conteo en curso del inventario inicial (una fila por bodega y producto). Se borra al registrarlo.
@Model
public final class InitialInventoryCount {
    /// "\(sellerId)|\(warehouseId)|\(productId)"
    @Attribute(.unique) public var key: String
    public var sellerId: String
    public var warehouseId: String
    public var productId: String
    public var quantity: Int
    public var updatedAt: Date

    public init(sellerId: String, warehouseId: String, productId: String, quantity: Int) {
        self.key = Self.key(sellerId: sellerId, warehouseId: warehouseId, productId: productId)
        self.sellerId = sellerId
        self.warehouseId = warehouseId
        self.productId = productId
        self.quantity = quantity
        self.updatedAt = .now
    }

    public static func key(sellerId: String, warehouseId: String, productId: String) -> String {
        "\(sellerId)|\(warehouseId)|\(productId)"
    }
}
