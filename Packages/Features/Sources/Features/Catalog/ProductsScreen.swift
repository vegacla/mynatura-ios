import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

enum CatalogRoute: Hashable {
    case product(id: String)
}

/// Productos (§4.5): catálogo visible con búsqueda por nombre/SKU/EAN. Funciona offline desde SwiftData.
public struct ProductsScreen: View {
    @Environment(LocalStore.self) private var store
    @Query private var products: [CatalogProduct]
    @Query private var stock: [StockItem]
    @Query private var warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    @State private var searchText = ""
    /// nil = todas las bodegas.
    @State private var warehouseFilter: String?
    @State private var showingTransfer = false
    @State private var showingReplenish = false
    @State private var path = NavigationPath()
    private let sellerId: String

    public init(sellerId: String) {
        self.sellerId = sellerId
        _products = Query(filter: #Predicate<CatalogProduct> { $0.sellerId == sellerId }, sort: \.name)
        _stock = Query(filter: #Predicate<StockItem> { $0.sellerId == sellerId })
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.sellerId == sellerId && $0.remaining > 0 })
    }

    /// Producto → bodega → unidades (solo con varias bodegas).
    private var unitsByProduct: [String: [String: Int]] {
        guard warehouses.count > 1 else { return [:] }
        let principal = warehouses.first?.id
        var result: [String: [String: Int]] = [:]
        for lot in lots {
            guard let warehouse = lot.warehouseId ?? principal else { continue }
            result[lot.productId, default: [:]][warehouse, default: 0] += lot.remaining
        }
        return result
    }

    private var stockById: [String: StockItem] {
        Dictionary(stock.map { ($0.sellerProductId, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var filtered: [CatalogProduct] {
        let units: [String: [String: Int]] = warehouseFilter == nil ? [:] : unitsByProduct
        return products.filter { product in
            if let warehouseFilter, (units[product.id]?[warehouseFilter] ?? 0) == 0 { return false }
            return ProductSearch.matches(query: searchText, name: product.name, sku: product.naturaSku, barcodes: product.barcodes)
        }
    }

    public var body: some View {
        NavigationStack(path: $path) {
            let stockById = stockById
            let units = unitsByProduct
            List {
                if warehouses.count > 1 {
                    Picker("Bodega", selection: $warehouseFilter) {
                        Text("Todas").tag(String?.none)
                        ForEach(warehouses, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                ForEach(filtered) { product in
                    NavigationLink(value: CatalogRoute.product(id: product.id)) {
                        ProductRow(product: product, stock: stockById[product.id],
                                   quantity: warehouseFilter.map { units[product.id]?[$0] ?? 0 },
                                   breakdown: warehouseFilter == nil ? WarehouseStock.text(units[product.id] ?? [:], warehouses: warehouses) : nil)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if products.isEmpty {
                    ContentUnavailableView(
                        "Sin productos", systemImage: "shippingbox",
                        description: Text("Trae tus pedidos desde Ajustes › Natura: el catálogo se arma con tus pedidos y el catálogo del ciclo."))
                } else if filtered.isEmpty && !searchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .searchable(text: $searchText, prompt: "Nombre, SKU o EAN")
            .navigationTitle("Productos")
            .mainToolbar(sellerId: sellerId)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ProductPhotoButton(sellerId: sellerId)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if warehouses.count > 1 {
                        Menu {
                            Button { showingTransfer = true } label: { Label("Mover entre bodegas", systemImage: "arrow.left.arrow.right") }
                            Button { showingReplenish = true } label: { Label("Reponer bodega", systemImage: "bag.badge.plus") }
                        } label: {
                            Image(systemName: "building.2")
                        }
                        .accessibilityLabel("Bodegas")
                    }
                }
            }
            .sheet(isPresented: $showingTransfer) {
                NavigationStack { WarehouseTransferScreen(sellerId: sellerId) }
            }
            .sheet(isPresented: $showingReplenish) {
                NavigationStack { WarehouseReplenishScreen(sellerId: sellerId) }
            }
            .navigationDestination(for: CatalogRoute.self) { route in
                switch route {
                case .product(let id):
                    ProductDetailScreen(productId: id, sellerId: sellerId)
                }
            }
        }
    }
}

struct ProductRow: View {
    let product: CatalogProduct
    let stock: StockItem?
    /// Unidades en la bodega filtrada (nil = el total).
    var quantity: Int?
    /// "Casa 3 · Maleta 1" (con varias bodegas y sin filtro).
    var breakdown: String?

    private var shown: Int { quantity ?? stock?.operationalQuantity ?? 0 }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ProductPhoto(product.imageURL, size: 52)
            details
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(product.name).font(.body.weight(.medium)).lineLimit(2)
                Spacer()
                Text("\(shown)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(shown > 0 ? Color.primary : Color.secondary)
                    .accessibilityLabel("Stock \(shown)")
            }
            HStack(spacing: 6) {
                Text("SKU \(product.naturaSku)").font(.caption).foregroundStyle(.secondary)
                SellableBadge(isSellable: product.isSellable)
                StatusBadge(product.source.label)
            }
            HStack(spacing: 12) {
                (Text("Compra ") + Text(product.lastPurchase.formatted).monospacedDigit())
                (Text("Sugerido ") + Text(product.lastSuggestedSale?.formatted ?? "—").monospacedDigit())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let breakdown, !breakdown.isEmpty {
                Text(breakdown).font(.caption).foregroundStyle(.secondary)
            }
            if let category = product.category {
                Text(product.cycleCode.map { "\(category) · \(CycleCode.label($0))" } ?? category)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SellableBadge: View {
    let isSellable: Bool

    var body: some View {
        StatusBadge(isSellable ? "Vendible" : "No vendible", tone: isSellable ? .success : .neutral)
    }
}
