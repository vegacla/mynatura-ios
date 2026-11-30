import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

/// Unidades por bodega y producto desde los lotes (un lote sin bodega está en la principal).
private func unitsByWarehouse(_ lots: [InventoryLotRecord], principal: String?) -> [String: [String: Int]] {
    var result: [String: [String: Int]] = [:]
    for lot in lots where lot.remaining > 0 {
        guard let warehouse = lot.warehouseId ?? principal else { continue }
        result[warehouse, default: [:]][lot.productId, default: 0] += lot.remaining
    }
    return result
}

/// Mover varios productos entre bodegas (docs/warehouses-proposal.md, B3): "armar la maleta".
/// Se escanea cada unidad (suma 1) o se busca; al confirmar se mueven todos juntos.
struct WarehouseTransferScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocalStore.self) private var store
    @Query private var products: [CatalogProduct]
    @Query private var warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    let sellerId: String
    let initialTo: String?

    @State private var from = ""
    @State private var to = ""
    @State private var lines: [String: Int] = [:]
    @State private var searchText = ""
    @State private var scanning = false
    @State private var confirming = false
    @State private var message: (text: String, isError: Bool)?

    init(sellerId: String, initialTo: String? = nil) {
        self.sellerId = sellerId
        self.initialTo = initialTo
        _products = Query(filter: #Predicate<CatalogProduct> { $0.sellerId == sellerId }, sort: \.name)
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.sellerId == sellerId && $0.remaining > 0 })
    }

    private func name(_ id: String) -> String { warehouses.first { $0.id == id }?.name ?? "Bodega" }

    var body: some View {
        let units = unitsByWarehouse(lots, principal: warehouses.first?.id)[from] ?? [:]
        let byId = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = lines.keys.compactMap { byId[$0] }.sorted { $0.name < $1.name }
        let results = searchText.isEmpty ? [] : products.filter {
            (units[$0.id] ?? 0) > 0
                && ProductSearch.matches(query: searchText, name: $0.name, sku: $0.naturaSku, barcodes: $0.barcodes)
        }.prefix(20)
        List {
            Section {
                Picker("Desde", selection: $from) {
                    ForEach(warehouses, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Hacia", selection: $to) {
                    ForEach(warehouses.filter { $0.id != from }, id: \.id) { Text($0.name).tag($0.id) }
                }
            } footer: {
                Text("Escanea cada unidad (suma 1) o busca el producto. El costo de cada unidad no cambia.")
            }
            if let message {
                Section { AlertBanner(message.text, tone: message.isError ? .danger : .success) }
            }
            if !results.isEmpty {
                Section("Resultados en \(name(from))") {
                    ForEach(Array(results)) { product in
                        Button {
                            add(product, available: units[product.id] ?? 0)
                        } label: {
                            HStack(spacing: 10) {
                                ProductPhoto(product.imageURL, size: 36)
                                VStack(alignment: .leading) {
                                    Text(product.name).foregroundStyle(.primary)
                                    Text("Hay \(units[product.id] ?? 0)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle")
                            }
                        }
                    }
                }
            }
            Section {
                if chosen.isEmpty {
                    Text("Escanea o busca productos para moverlos.").foregroundStyle(.secondary)
                }
                ForEach(chosen) { product in
                    let available = units[product.id] ?? 0
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            ProductPhoto(product.imageURL, size: 36)
                            Text(product.name).font(.subheadline.weight(.medium))
                        }
                        QuantityStepper("Mover (hay \(available))", value: Binding(
                            get: { lines[product.id] ?? 0 },
                            set: { lines[product.id] = min(max($0, 0), available) }), in: 0...max(available, 1))
                    }
                    .swipeActions { Button("Quitar", role: .destructive) { lines[product.id] = nil } }
                }
            } header: {
                Text("Para mover · \(lines.values.reduce(0, +)) u.")
            }
        }
        .searchable(text: $searchText, prompt: "Nombre, SKU o EAN")
        .navigationTitle("Mover entre bodegas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) { ScannerButton { scanning = true } }
            ToolbarItem(placement: .bottomBar) {
                Button("Mover \(lines.values.reduce(0, +)) a \(name(to))") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(lines.values.reduce(0, +) == 0 || to.isEmpty || to == from)
            }
        }
        .sheet(isPresented: $scanning) {
            ScannerSheet(title: "Mover a \(name(to))", continuous: true) { code in scan(code, units: units) }
        }
        .confirmationDialog("¿Mover \(lines.values.reduce(0, +)) unidad(es) de \(name(from)) a \(name(to))?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Mover") { move() }
        }
        .onAppear {
            store.ensureWarehouses(sellerId: sellerId)
            guard from.isEmpty else { return }
            let destination = initialTo ?? store.activeWarehouseId(sellerId: sellerId)
            from = warehouses.first { $0.id != destination }?.id ?? warehouses.first?.id ?? ""
            to = destination != from ? destination : (warehouses.first { $0.id != from }?.id ?? "")
        }
        .onChange(of: from) { _, newValue in
            if to == newValue { to = warehouses.first { $0.id != newValue }?.id ?? "" }
            let available = unitsByWarehouse(lots, principal: warehouses.first?.id)[newValue] ?? [:]
            for (id, quantity) in lines {
                let capped = min(quantity, available[id] ?? 0)
                lines[id] = capped > 0 ? capped : nil
            }
        }
    }

    private func add(_ product: CatalogProduct, available: Int) {
        let current = lines[product.id] ?? 0
        guard current < available else {
            message = ("No hay más \(product.name) en \(name(from)).", true)
            Haptics.error()
            return
        }
        lines[product.id] = current + 1
        message = ("\(product.name): \(current + 1)", false)
        searchText = ""
        Haptics.tap()
    }

    private func scan(_ code: String, units: [String: Int]) {
        guard let product = products.first(where: { ProductSearch.isExactCodeMatch(code: code, sku: $0.naturaSku, barcodes: $0.barcodes) }) else {
            message = ("No conozco el código \(Normalize.scanCode(code)).", true)
            Haptics.error()
            return
        }
        add(product, available: units[product.id] ?? 0)
    }

    private func move() {
        switch store.transferStock(sellerId: sellerId, from: from, to: to, lines: lines) {
        case .success(let moved):
            message = ("Movidas \(moved) unidad(es) a \(name(to)).", false)
            lines = [:]
            Haptics.success()
        case .failure(let error):
            message = (error.message, true)
            Haptics.error()
        }
    }
}

/// Reponer una bodega (la maleta, el negocio): lo que está bajo el mínimo y hay en otras bodegas.
struct WarehouseReplenishScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocalStore.self) private var store
    @Query private var products: [CatalogProduct]
    @Query private var warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    @AppStorage("warehouses.replenishMinimum") private var minimum = 1
    let sellerId: String

    @State private var target = ""
    @State private var excluded: Set<String> = []
    @State private var message: (text: String, isError: Bool)?

    init(sellerId: String) {
        self.sellerId = sellerId
        _products = Query(filter: #Predicate<CatalogProduct> { $0.sellerId == sellerId }, sort: \.name)
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.sellerId == sellerId && $0.remaining > 0 })
    }

    var body: some View {
        let matrix = unitsByWarehouse(lots, principal: warehouses.first?.id)
        let here = matrix[target] ?? [:]
        var elsewhere: [String: Int] = [:]
        for (warehouse, units) in matrix where warehouse != target {
            for (product, count) in units { elsewhere[product, default: 0] += count }
        }
        let suggestion = WarehouseRules.replenishment(here: here, elsewhere: elsewhere, minimum: minimum)
        let rows = products.filter { suggestion[$0.id] != nil }
        let selectedUnits = rows.filter { !excluded.contains($0.id) }.reduce(0) { $0 + (suggestion[$1.id] ?? 0) }
        return List {
            Section {
                Picker("Reponer", selection: $target) {
                    ForEach(warehouses, id: \.id) { Text($0.name).tag($0.id) }
                }
                QuantityStepper("Mínimo por producto", value: $minimum, in: 1...20)
            } footer: {
                Text("Productos con menos de \(minimum) en la bodega y stock en otra. Se traen de las otras bodegas en el orden de Ajustes › Bodegas.")
            }
            if let message {
                Section { AlertBanner(message.text, tone: message.isError ? .danger : .success) }
            }
            Section {
                if rows.isEmpty {
                    Text("Nada que reponer.").foregroundStyle(.secondary)
                }
                ForEach(rows) { product in
                    Button {
                        if excluded.contains(product.id) { excluded.remove(product.id) } else { excluded.insert(product.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: excluded.contains(product.id) ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(excluded.contains(product.id) ? Color.secondary : Color.accentColor)
                            ProductPhoto(product.imageURL, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(product.name).foregroundStyle(.primary)
                                Text("Hay \(here[product.id] ?? 0) · traer \(suggestion[product.id] ?? 0) · \(sources(product.id, matrix: matrix))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Sugerido")
            }
        }
        .navigationTitle("Reponer bodega")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            ToolbarItem(placement: .bottomBar) {
                Button("Traer \(selectedUnits) u.") {
                    let lines = suggestion.filter { !excluded.contains($0.key) }
                    let moved = store.replenish(sellerId: sellerId, warehouseId: target, lines: lines)
                    message = ("Movidas \(moved) unidad(es).", false)
                    excluded = []
                    Haptics.success()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedUnits == 0)
            }
        }
        .onAppear {
            store.ensureWarehouses(sellerId: sellerId)
            if target.isEmpty { target = store.activeWarehouseId(sellerId: sellerId) }
        }
        .onChange(of: target) { _, _ in excluded = [] }
    }

    /// "Casa 4 · Negocio 1"
    private func sources(_ productId: String, matrix: [String: [String: Int]]) -> String {
        warehouses.filter { $0.id != target }.compactMap { warehouse in
            guard let count = matrix[warehouse.id]?[productId], count > 0 else { return nil }
            return "\(warehouse.name) \(count)"
        }
        .joined(separator: " · ")
    }
}
