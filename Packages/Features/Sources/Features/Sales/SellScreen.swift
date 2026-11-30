import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

/// Vender (POS, §4.2): productos vendibles con stock, búsqueda, escáner y carro.
public struct SellScreen: View {
    @Environment(\.modelContext) private var context
    @Query private var products: [CatalogProduct]
    @Query private var stock: [StockItem]
    @Query private var cartLines: [CartDraftLine]
    @Query private var warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    @Query private var settings: [SellerSettings]
    @Environment(LocalStore.self) private var store
    @State private var searchText = ""
    @State private var showingCart = false
    @State private var showingScanner = false
    @State private var dictating = false
    @State private var message: (text: String, isError: Bool)?
    private let sellerId: String

    public init(sellerId: String) {
        self.sellerId = sellerId
        _products = Query(filter: #Predicate<CatalogProduct> { $0.sellerId == sellerId && $0.isSellable }, sort: \.name)
        _stock = Query(filter: #Predicate<StockItem> { $0.sellerId == sellerId })
        _cartLines = Query(filter: #Predicate<CartDraftLine> { $0.sellerId == sellerId })
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.sellerId == sellerId && $0.remaining > 0 })
        _settings = Query(filter: #Predicate<SellerSettings> { $0.sellerId == sellerId })
    }

    /// Bodega de venta: la última usada (con varias bodegas).
    private var sellingWarehouseId: String? {
        guard warehouses.count > 1 else { return nil }
        if let id = settings.first?.activeWarehouseId, warehouses.contains(where: { $0.id == id }) { return id }
        return warehouses.first?.id
    }

    /// Stock de cada producto en la bodega de venta.
    private func stockHere(_ warehouseId: String) -> [String: Int] {
        let principal = warehouses.first?.id
        var result: [String: Int] = [:]
        for lot in lots where (lot.warehouseId ?? principal) == warehouseId {
            result[lot.productId, default: 0] += lot.remaining
        }
        return result
    }

    private var stockById: [String: Int] {
        Dictionary(stock.map { ($0.sellerProductId, $0.operationalQuantity) }, uniquingKeysWith: { first, _ in first })
    }

    private var cartUnits: Int { cartLines.reduce(0) { $0 + $1.quantity } }

    public var body: some View {
        NavigationStack {
            let stockById = stockById
            let sellingId = sellingWarehouseId
            let here = sellingId.map { stockHere($0) }
            let available = products.filter { (stockById[$0.id] ?? 0) > 0 }
            let filtered = available.filter {
                ProductSearch.matches(query: searchText, name: $0.name, sku: $0.naturaSku, barcodes: $0.barcodes)
            }
            let inWarehouse = here.map { units in filtered.filter { (units[$0.id] ?? 0) > 0 } } ?? filtered
            let elsewhere = here.map { units in filtered.filter { (units[$0.id] ?? 0) == 0 } } ?? []
            let warehouseName = warehouses.first { $0.id == sellingId }?.name
            List {
                if let message {
                    AlertBanner(message.text, tone: message.isError ? .danger : .success,
                                systemImage: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .listRowSeparator(.hidden)
                }
                if let sellingId {
                    Picker("Vendiendo desde", selection: Binding(
                        get: { sellingId }, set: { store.setActiveWarehouse($0, sellerId: sellerId) })) {
                        ForEach(warehouses, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                ForEach(inWarehouse) { product in
                    SellRow(product: product, available: stockById[product.id] ?? 0,
                            here: here?[product.id], warehouseName: warehouseName) {
                        add(product, available: stockById[product.id] ?? 0)
                    }
                }
                if !elsewhere.isEmpty {
                    Section("En otras bodegas") {
                        ForEach(elsewhere) { product in
                            SellRow(product: product, available: stockById[product.id] ?? 0,
                                    here: 0, warehouseName: warehouseName) {
                                add(product, available: stockById[product.id] ?? 0)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if available.isEmpty {
                    ContentUnavailableView("Sin productos con stock", systemImage: "cart",
                                           description: Text("Recibe un pedido Natura o concilia el stock para poder vender."))
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .searchable(text: $searchText, prompt: "Nombre, SKU o EAN")
            .sheet(isPresented: $dictating) {
                CartVoiceSheet(sellerId: sellerId) { summary in
                    message = (summary, false)
                    // Esperar a que se cierre la hoja de dictado antes de abrir el carro.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        showingCart = true
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .onSubmit(of: .search) { addExactMatch(searchText) }
            .navigationTitle("Vender")
            .mainToolbar(sellerId: sellerId)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dictating = true } label: { Image(systemName: "mic.fill") }
                        .accessibilityLabel("Dictar venta")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ProductPhotoButton(sellerId: sellerId)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ScannerButton { showingScanner = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SalesHistoryScreen(sellerId: sellerId)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("Historial de ventas")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if cartUnits > 0 {
                    Button {
                        showingCart = true
                    } label: {
                        Label("Carro · \(cartUnits) unidad(es)", systemImage: "cart.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding()
                    .background(.bar)
                }
            }
            .sheet(isPresented: $showingCart) {
                CartSheet(sellerId: sellerId)
            }
            .sheet(isPresented: $showingScanner) {
                ScannerSheet(title: "Escanear producto", continuous: false) { code in addExactMatch(code) }
            }
        }
    }

    private func add(_ product: CatalogProduct, available: Int) {
        if Cart.add(product, available: available, sellerId: sellerId, context: context) {
            Haptics.success()
            message = nil
        } else {
            Haptics.error()
            message = ("No hay más stock de \(product.name).", true)
        }
    }

    /// Enter o escaneo: agrega el producto cuyo EAN/SKU coincide exactamente (addFirstExactMatch).
    private func addExactMatch(_ code: String) {
        guard let product = products.first(where: { ProductSearch.isExactCodeMatch(code: code, sku: $0.naturaSku, barcodes: $0.barcodes) }) else {
            Haptics.error()
            message = ("No se encontró un producto vendible con el código \(Normalize.scanCode(code)).", true)
            return
        }
        add(product, available: stockById[product.id] ?? 0)
        if message == nil {
            message = ("Agregado: \(product.name)", false)
            searchText = ""
        }
    }
}

private struct SellRow: View {
    let product: CatalogProduct
    let available: Int
    /// Stock en la bodega de venta (nil con una sola bodega).
    var here: Int?
    var warehouseName: String?
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ProductPhoto(product.imageURL, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(product.name).font(.body.weight(.medium)).lineLimit(2)
                HStack(spacing: 6) {
                    Text("SKU \(product.naturaSku)")
                    if let first = product.barcodes.first {
                        Text(first + (product.barcodes.count > 1 ? " +\(product.barcodes.count - 1)" : ""))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    MoneyText(product.lastSuggestedSale).font(.subheadline.weight(.semibold))
                    Text(availabilityText).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if available > 0 {
                Button("Agregar", action: onAdd)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            } else {
                Text("Sin stock").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var availabilityText: String {
        guard let here, let warehouseName else { return "\(available) disp." }
        return here == available ? "\(here) en \(warehouseName)" : "\(here) en \(warehouseName) · \(available) en total"
    }
}
