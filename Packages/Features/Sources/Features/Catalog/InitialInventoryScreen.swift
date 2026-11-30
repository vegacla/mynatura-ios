import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

/// "Agregar inventario actual" (una vez, docs/local-first-migration.md §7.1 y docs/warehouses-proposal.md): se cuenta
/// lo que hay hoy **en cada bodega**. El conteo queda guardado aunque se salga de la pantalla; al registrarlo, la
/// diferencia entre lo comprado y el total contado queda como ventas previas (FIFO), con ingreso estimado al sugerido.
struct InitialInventoryScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocalStore.self) private var store
    @Query private var products: [CatalogProduct]
    @Query private var stock: [StockItem]
    @Query private var warehouses: [Warehouse]
    @Query private var draft: [InitialInventoryCount]
    let sellerId: String

    @State private var warehouseId = ""
    @State private var searchText = ""
    @State private var onlyCounted = false
    @State private var scanning = false
    @State private var confirming = false
    @State private var confirmingClear = false
    @State private var message: (text: String, isError: Bool)?

    init(sellerId: String) {
        self.sellerId = sellerId
        _products = Query(filter: #Predicate<CatalogProduct> { $0.sellerId == sellerId }, sort: \.name)
        _stock = Query(filter: #Predicate<StockItem> { $0.sellerId == sellerId })
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _draft = Query(filter: #Predicate<InitialInventoryCount> { $0.sellerId == sellerId })
    }

    private var purchased: [String: Int] {
        Dictionary(stock.map { ($0.sellerProductId, $0.operationalQuantity) }, uniquingKeysWith: { first, _ in first })
    }

    /// Producto → bodega → unidades contadas.
    private var counts: [String: [String: Int]] {
        var result: [String: [String: Int]] = [:]
        let valid = Set(warehouses.map(\.id))
        for count in draft where count.quantity > 0 && valid.contains(count.warehouseId) {
            result[count.productId, default: [:]][count.warehouseId] = count.quantity
        }
        return result
    }

    private var warehouseName: String { warehouses.first { $0.id == warehouseId }?.name ?? "Bodega" }

    var body: some View {
        let purchased = purchased
        let counts = counts
        let rows = products.filter { (purchased[$0.id] ?? 0) > 0 || counts[$0.id] != nil }
            .filter { !onlyCounted || counts[$0.id]?[warehouseId] != nil }
            .filter { ProductSearch.matches(query: searchText, name: $0.name, sku: $0.naturaSku, barcodes: $0.barcodes) }
        let totalCounted = counts.values.reduce(0) { $0 + $1.values.reduce(0, +) }
        let totalPurchased = purchased.values.reduce(0, +)
        List {
            Section {
                Text("Cuenta lo que tienes hoy en cada bodega. Elige la bodega, escanea cada unidad (suma 1) o ajusta a mano. Lo contado queda guardado: puedes seguir otro día. Lo que no cuentes en ninguna bodega se considera vendido antes de usar la app.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                WarehousePicker(title: "Contando en", selection: $warehouseId, warehouses: warehouses)
                if let message {
                    AlertBanner(message.text, tone: message.isError ? .danger : .success)
                }
                LabeledContent("Contado en \(warehouseName)", value: "\(unitsIn(warehouseId, counts: counts))")
                LabeledContent("Total contado", value: "\(totalCounted) de \(totalPurchased) comprados")
                if warehouses.count > 1 {
                    Text(warehouses.map { "\($0.name) \(unitsIn($0.id, counts: counts))" }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Solo lo contado en \(warehouseName)", isOn: $onlyCounted)
            }
            Section("Productos") {
                ForEach(rows) { product in
                    let productCounts = counts[product.id] ?? [:]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            ProductPhoto(product.imageURL, size: 36)
                            Text(product.name).font(.subheadline.weight(.medium))
                        }
                        Text(detail(product, purchased: purchased[product.id] ?? 0, counts: productCounts))
                            .font(.caption).foregroundStyle(.secondary)
                        QuantityStepper("En \(warehouseName)", value: Binding(
                            get: { productCounts[warehouseId] ?? 0 },
                            set: { store.setInitialInventoryCount(sellerId: sellerId, warehouseId: warehouseId,
                                                                  productId: product.id, quantity: $0) }), in: 0...9999)
                    }
                }
            }
            Section {
                Button("Borrar lo contado en \(warehouseName)", role: .destructive) { confirmingClear = true }
                    .disabled(unitsIn(warehouseId, counts: counts) == 0)
            }
        }
        .searchable(text: $searchText, prompt: "Nombre, SKU o EAN")
        .navigationTitle("Inventario actual")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ScannerButton { scanning = true }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Registrar") { confirming = true }
            }
        }
        .onAppear {
            store.ensureWarehouses(sellerId: sellerId)
            if warehouseId.isEmpty { warehouseId = store.activeWarehouseId(sellerId: sellerId) }
        }
        .sheet(isPresented: $scanning) {
            ScannerSheet(title: "Contar en \(warehouseName)", continuous: true) { code in count(code) }
        }
        .confirmationDialog("¿Registrar el inventario actual?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Registrar") { save() }
        } message: {
            let perWarehouse = warehouses.map { "\($0.name) \(unitsIn($0.id, counts: counts))" }.joined(separator: " · ")
            Text("\(perWarehouse). \(max(totalPurchased - totalCounted, 0)) unidad(es) quedarán como ventas previas, estimadas a su precio sugerido. Se hace una sola vez: revisa que contaste todas las bodegas.")
        }
        .confirmationDialog("¿Borrar lo contado en \(warehouseName)?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) {
                store.clearInitialInventoryDraft(sellerId: sellerId, warehouseId: warehouseId)
            }
        }
    }

    private func unitsIn(_ id: String, counts: [String: [String: Int]]) -> Int {
        counts.values.reduce(0) { $0 + ($1[id] ?? 0) }
    }

    private func detail(_ product: CatalogProduct, purchased: Int, counts: [String: Int]) -> String {
        var text = "SKU \(product.naturaSku) · comprado \(purchased)"
        let breakdown = warehouses.compactMap { warehouse in counts[warehouse.id].map { "\(warehouse.name) \($0)" } }
        if !breakdown.isEmpty { text += " · " + breakdown.joined(separator: " · ") }
        return text
    }

    private func count(_ code: String) {
        let match = products.first { ProductSearch.isExactCodeMatch(code: code, sku: $0.naturaSku, barcodes: $0.barcodes) }
        guard let match else {
            message = ("No conozco el código \(code). Búscalo y súmalo a mano.", true)
            Haptics.error()
            return
        }
        let current = counts[match.id]?[warehouseId] ?? 0
        store.setInitialInventoryCount(sellerId: sellerId, warehouseId: warehouseId, productId: match.id, quantity: current + 1)
        message = ("\(match.name): \(current + 1) en \(warehouseName)", false)
        Haptics.tap()
    }

    private func save() {
        switch store.registerInitialInventoryDraft(sellerId: sellerId) {
        case .success(let summary):
            message = (summary, false)
            Haptics.success()
            dismiss()
        case .failure(let error):
            message = (error.message, true)
            Haptics.error()
        }
    }
}
