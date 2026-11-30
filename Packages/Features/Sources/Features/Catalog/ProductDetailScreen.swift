import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

/// Detalle de producto (§4.5): EAN asociados, conciliación física y kardex.
struct ProductDetailScreen: View {
    @Environment(LocalStore.self) private var store
    @Query private var products: [CatalogProduct]
    @Query private var stock: [StockItem]
    @Query private var events: [InventoryEventRecord]
    @Query private var warehouses: [Warehouse]
    @State private var kardexWarehouseId: String?
    let productId: String
    let sellerId: String

    init(productId: String, sellerId: String) {
        self.productId = productId
        self.sellerId = sellerId
        _products = Query(filter: #Predicate<CatalogProduct> { $0.id == productId })
        _stock = Query(filter: #Predicate<StockItem> { $0.sellerProductId == productId })
        _events = Query(filter: #Predicate<InventoryEventRecord> { $0.sellerProductId == productId })
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
    }

    var body: some View {
        if let product = products.first {
            List {
                Section {
                    if ProductImageCache.url(product.imageURL) != nil {
                        ZoomableProductPhoto(product.imageURL, size: 220)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.white)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(product.name).font(.headline)
                        HStack(spacing: 6) {
                            Text("SKU \(product.naturaSku)").font(.subheadline).foregroundStyle(.secondary)
                            SellableBadge(isSellable: product.isSellable)
                            StatusBadge(product.source.label)
                        }
                    }
                    LabeledContent("Precio compra") { MoneyText(product.lastPurchase) }
                    LabeledContent("Precio sugerido") { MoneyText(product.lastSuggestedSale) }
                }
                WarehouseStockSection(productId: productId, sellerId: sellerId, warehouses: warehouses)
                BarcodesSection(product: product, sellerId: sellerId)
                ReconciliationSection(productId: productId, sellerId: sellerId, stock: stock.first, warehouses: warehouses)
                LotsSection(productId: productId, warehouses: warehouses)
                Section("Kardex") {
                    if warehouses.count > 1 {
                        Picker("Bodega", selection: $kardexWarehouseId) {
                            Text("Todas").tag(String?.none)
                            ForEach(warehouses, id: \.id) { warehouse in
                                Text(warehouse.name).tag(Optional(warehouse.id))
                            }
                        }
                    }
                    let principal = warehouses.first?.id
                    let filtered = kardexWarehouseId.map { id in events.filter { ($0.warehouseId ?? principal) == id } } ?? events
                    let rows = Kardex.rows(filtered.map(\.kardexEntry))
                    if rows.isEmpty {
                        Text("Sin movimientos").foregroundStyle(.secondary)
                    } else {
                        KardexHeader()
                        ForEach(rows.reversed()) { row in KardexRowView(row: row) }
                    }
                }
            }
            .navigationTitle("Producto")
            .navigationBarTitleDisplayMode(.inline)
            .mainToolbar(sellerId: sellerId)
        } else {
            ContentUnavailableView("Producto no encontrado", systemImage: "shippingbox")
        }
    }
}

/// Stock por bodega (docs/warehouses-proposal.md) con "Mover" entre bodegas. Con una sola bodega no se muestra.
private struct WarehouseStockSection: View {
    @Query private var lots: [InventoryLotRecord]
    let productId: String
    let sellerId: String
    let warehouses: [Warehouse]
    @State private var moving = false

    init(productId: String, sellerId: String, warehouses: [Warehouse]) {
        self.productId = productId
        self.sellerId = sellerId
        self.warehouses = warehouses
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.productId == productId })
    }

    var body: some View {
        if warehouses.count > 1 {
            let units = WarehouseStock.units(lots, principal: warehouses.first?.id)
            Section {
                ForEach(warehouses, id: \.id) { warehouse in
                    LabeledContent(warehouse.name) {
                        Text("\(units[warehouse.id] ?? 0)").monospacedDigit()
                    }
                }
                Button {
                    moving = true
                } label: {
                    Label("Mover entre bodegas", systemImage: "arrow.left.arrow.right")
                }
                .disabled(units.values.reduce(0, +) == 0)
            } header: {
                Text("Stock por bodega")
            }
            .sheet(isPresented: $moving) {
                MoveStockSheet(productId: productId, sellerId: sellerId, warehouses: warehouses, units: units)
                    .presentationDetents([.medium])
            }
        }
    }
}

/// Traspaso de un producto entre bodegas: no cambia el total, el costo ni las ganancias.
struct MoveStockSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocalStore.self) private var store
    let productId: String
    let sellerId: String
    let warehouses: [Warehouse]
    let units: [String: Int]
    @State private var from = ""
    @State private var to = ""
    @State private var quantity = 1
    @State private var errorMessage: String?

    var body: some View {
        let available = units[from] ?? 0
        NavigationStack {
            Form {
                Section {
                    Picker("Desde", selection: $from) {
                        ForEach(warehouses, id: \.id) { warehouse in
                            Text("\(warehouse.name) (\(units[warehouse.id] ?? 0))").tag(warehouse.id)
                        }
                    }
                    Picker("Hacia", selection: $to) {
                        ForEach(warehouses.filter { $0.id != from }, id: \.id) { warehouse in
                            Text(warehouse.name).tag(warehouse.id)
                        }
                    }
                    QuantityStepper("Cantidad", value: $quantity, in: 1...max(available, 1))
                } footer: {
                    Text("Se mueven primero las unidades que el método de costeo haría salir primero. El costo de cada unidad no cambia.")
                }
                if let errorMessage {
                    Section { AlertBanner(errorMessage, tone: .danger) }
                }
            }
            .navigationTitle("Mover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mover", action: move).disabled(available == 0 || to.isEmpty || to == from)
                }
            }
            .onAppear {
                if from.isEmpty {
                    from = warehouses.first { (units[$0.id] ?? 0) > 0 }?.id ?? warehouses.first?.id ?? ""
                }
                fixDestination()
            }
            .onChange(of: from) { _, _ in
                fixDestination()
                quantity = min(max(quantity, 1), max(units[from] ?? 0, 1))
            }
        }
    }

    private func fixDestination() {
        if to.isEmpty || to == from {
            let active = store.activeWarehouseId(sellerId: sellerId)
            to = active != from ? active : (warehouses.first { $0.id != from }?.id ?? "")
        }
    }

    private func move() {
        if let error = store.transferStock(sellerId: sellerId, productId: productId, from: from, to: to, quantity: quantity) {
            errorMessage = error.message
            Haptics.error()
        } else {
            Haptics.success()
            dismiss()
        }
    }
}

private struct BarcodesSection: View {
    @Environment(LocalStore.self) private var store
    let product: CatalogProduct
    let sellerId: String
    @State private var newEAN = ""
    @State private var errorMessage: String?
    @State private var scanning = false

    var body: some View {
        Section("EAN asociados") {
            if product.barcodes.isEmpty {
                Text("Sin EAN").foregroundStyle(.secondary)
            }
            ForEach(product.barcodes, id: \.self) { ean in
                Text(ean).monospacedDigit()
            }
            HStack {
                TextField("Agregar EAN", text: $newEAN)
                    .keyboardType(.numberPad)
                    .onSubmit(add)
                ScannerButton { scanning = true }
                Button("Agregar", action: add).disabled(newEAN.isEmpty)
            }
            if let errorMessage {
                AlertBanner(errorMessage, tone: .danger)
            }
        }
        .sheet(isPresented: $scanning) {
            ScannerSheet(title: "Escanear EAN", continuous: false) { code in
                newEAN = Normalize.ean(code)
                add()
            }
        }
    }

    private func add() {
        if let error = store.addBarcode(sellerId: sellerId, productId: product.id, ean: newEAN) {
            errorMessage = error.message
            Haptics.error()
        } else {
            errorMessage = nil
            newEAN = ""
            Haptics.success()
        }
    }
}

private struct ReconciliationSection: View {
    @Environment(LocalStore.self) private var store
    let productId: String
    let sellerId: String
    let stock: StockItem?
    let warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    @State private var warehouseId = ""
    @State private var counted = 0
    @State private var note = ""
    @State private var savedMessage: String?
    @Environment(\.modelContext) private var context
    @State private var speech = SpeechCaptureService()
    @State private var voiceMessage: String?
    @AppStorage("voice.allowServerRecognition") private var allowServer = false

    init(productId: String, sellerId: String, stock: StockItem?, warehouses: [Warehouse]) {
        self.productId = productId
        self.sellerId = sellerId
        self.stock = stock
        self.warehouses = warehouses
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.productId == productId })
    }

    /// Stock de la bodega elegida (con una sola bodega, el total).
    private var inWarehouse: Int {
        guard warehouses.count > 1 else { return stock?.operationalQuantity ?? 0 }
        return WarehouseStock.units(lots, principal: warehouses.first?.id)[warehouseId] ?? 0
    }

    var body: some View {
        let theoretical = warehouses.count > 1 ? inWarehouse : (stock?.theoreticalQuantity ?? 0)
        let operational = inWarehouse
        Section {
            WarehousePicker(title: "Bodega", selection: $warehouseId, warehouses: warehouses)
            HStack(spacing: 8) {
                MiniStat("Teórico", value: "\(theoretical)")
                MiniStat("Operativo", value: "\(operational)")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            if let date = stock?.lastReconciledAt {
                LabeledContent("Última conciliación", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            QuantityStepper("Conteo físico", value: $counted, in: 0...9999)
            TextField("Observación", text: $note, axis: .vertical)
            HoldToTalkButton(isListening: speech.isListening,
                             onPress: { startDictation() }, onRelease: { speech.stop() })
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            if let voiceMessage {
                Text(voiceMessage).font(.footnote).foregroundStyle(.secondary)
            }
            if case .failed(let error) = speech.state {
                AlertBanner(error, tone: .warning)
                if !allowServer {
                    Toggle("Permitir reconocimiento en servidores de Apple", isOn: $allowServer)
                }
            }
            Text(StockRules.deltaLabel(counted: counted, theoretical: operational))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(counted == operational ? Color.secondary : StatusTone.warning.color)
            Button("Guardar conciliación") {
                store.createReconciliation(sellerId: sellerId, productId: productId, counted: counted, note: note,
                                           warehouseId: warehouseId.isEmpty ? nil : warehouseId)
                note = ""
                savedMessage = warehouses.count > 1
                    ? "Conciliación guardada en \(warehouses.first { $0.id == warehouseId }?.name ?? "la bodega")."
                    : "Conciliación guardada."
                Haptics.success()
            }
            if let savedMessage {
                AlertBanner(savedMessage, tone: .success, systemImage: "checkmark.circle.fill")
            }
        } header: {
            Text("Conciliación física")
        } footer: {
            Text(warehouses.count > 1
                 ? "El conteo físico pasa a ser el stock de la bodega elegida. El historial no se pisa: queda como evento propio."
                 : "El conteo físico pasa a ser el stock operativo. El historial no se pisa: queda como evento propio.")
        }
        .onAppear {
            if warehouseId.isEmpty { warehouseId = store.activeWarehouseId(sellerId: sellerId) }
            counted = inWarehouse
        }
        .onChange(of: warehouseId) { _, _ in counted = inWarehouse }
        .onChange(of: speech.lastUtterance) { _, utterance in
            if let utterance { applyDictation(utterance.text) }
        }
        .onDisappear { speech.cancel() }
        .task { await VoiceModelWarmup.prepare(speech, sellerId: sellerId, context: context) }
    }

    private func startDictation() {
        voiceMessage = nil
        Task { await speech.start(contextualStrings: [], allowServer: allowServer) }
    }

    /// "conté siete" llena el conteo; "nota: …" la observación. Se guarda con el botón, como siempre.
    private func applyDictation(_ text: String) {
        var understood: [String] = []
        for command in CommandGrammar.interpret(text, context: .reconciliation) {
            switch command {
            case .physicalCount(let value):
                counted = min(max(value, 0), 9999)
                understood.append("conteo \(counted)")
            case .note(let noteText):
                note = note.isEmpty ? noteText : note + "\n" + noteText
                understood.append("observación")
            default:
                break
            }
        }
        if understood.isEmpty {
            voiceMessage = "No entendí “\(text)”. Prueba con “conté siete”."
            Haptics.error()
        } else {
            voiceMessage = "Dictado: " + understood.joined(separator: " y ") + ". Revisa y toca Guardar conciliación."
            Haptics.tap()
        }
    }
}

/// Lotes del producto (docs/local-first-migration.md §4): stock por lote, costo y su origen; completar costos pendientes.
private struct LotsSection: View {
    @Environment(LocalStore.self) private var store
    @Query private var lots: [InventoryLotRecord]
    @State private var editingLotId: String?
    @State private var costInput = Money.zero
    @State private var errorMessage: String?
    let warehouses: [Warehouse]

    init(productId: String, warehouses: [Warehouse]) {
        self.warehouses = warehouses
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.productId == productId }, sort: \.receivedAt, order: .reverse)
    }

    var body: some View {
        if !lots.isEmpty {
            Section {
                ForEach(lots) { lot in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(lot.receivedAt.formatted(date: .abbreviated, time: .omitted))
                            Spacer()
                            Text("\(lot.remaining) / \(lot.quantity)").monospacedDigit()
                        }
                        .font(.subheadline)
                        HStack(spacing: 6) {
                            StatusBadge(sourceLabel(lot.source), tone: lot.source == .unknown ? .warning : .neutral)
                            if warehouses.count > 1, let name = warehouseName(lot) { Text(name).fontWeight(.medium) }
                            if let cost = lot.unitCost { Text(cost.formatted) } else { Text("Costo pendiente") }
                            if let note = lot.note { Text("· \(note)").lineLimit(1) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if lot.source == .unknown {
                            if editingLotId == lot.id {
                                HStack {
                                    MoneyField("Costo unitario", money: $costInput).frame(maxWidth: 140)
                                    Button("Guardar") { complete(lot) }.buttonStyle(.bordered)
                                }
                            } else {
                                Button("Completar costo") {
                                    costInput = .zero
                                    editingLotId = lot.id
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
                if let errorMessage { AlertBanner(errorMessage, tone: .danger) }
            } header: {
                Text("Lotes")
            } footer: {
                Text("Las unidades gratis de Natura entran a costo 0; al salir se valorizan con el precio de compra conocido según el método de costeo.")
            }
        }
    }

    private func warehouseName(_ lot: InventoryLotRecord) -> String? {
        let id = lot.warehouseId ?? warehouses.first?.id
        return warehouses.first { $0.id == id }?.name
    }

    private func sourceLabel(_ source: CostSource) -> String {
        switch source {
        case .purchased: "Comprado"
        case .free: "Gratis Natura"
        case .manual: "Manual"
        case .unknown: "Sin costo"
        }
    }

    private func complete(_ lot: InventoryLotRecord) {
        if let error = store.completeLotCost(lotId: lot.id, unitCost: costInput) {
            errorMessage = error.message
            Haptics.error()
        } else {
            errorMessage = nil
            editingLotId = nil
            Haptics.success()
        }
    }
}

private struct KardexHeader: View {
    var body: some View {
        HStack {
            Text("Fecha · Tipo").frame(maxWidth: .infinity, alignment: .leading)
            Text("Ent.").frame(width: 40, alignment: .trailing)
            Text("Sal.").frame(width: 40, alignment: .trailing)
            Text("Saldo").frame(width: 50, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }
}

private struct KardexRowView: View {
    let row: KardexRow

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.entry.occurredAt.formatted(date: .numeric, time: .omitted))
                    Text(row.entry.kind.label).fontWeight(.medium)
                }
                if let note = row.entry.note {
                    Text(note).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.input > 0 ? "\(row.input)" : "").frame(width: 40, alignment: .trailing)
            Text(row.output > 0 ? "\(row.output)" : "").frame(width: 40, alignment: .trailing)
            Text("\(row.balance)").fontWeight(.semibold).frame(width: 50, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

/// Creación rápida por SKU (§4.5 toolbar "+"), con autocompletado desde el maestro Natura.
struct QuickProductSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocalStore.self) private var store
    let sellerId: String
    let onCreated: (String) -> Void
    @State private var sku = ""
    @State private var name = ""
    @State private var errorMessage: String?
    @State private var lookingUp = false

    /// `initialSku` / `initialName`: lo leído en una foto (docs/product-photo-proposal.md), editable.
    init(sellerId: String, initialSku: String = "", initialName: String = "", onCreated: @escaping (String) -> Void) {
        self.sellerId = sellerId
        self.onCreated = onCreated
        _sku = State(initialValue: initialSku)
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("SKU Natura", text: $sku)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .onSubmit(lookup)
                    HStack {
                        TextField("Nombre", text: $name)
                        if lookingUp { ProgressView() }
                    }
                } footer: {
                    Text("Si el SKU ya existe en tu catálogo, se reutiliza.")
                }
                if let errorMessage {
                    Section { AlertBanner(errorMessage, tone: .danger) }
                }
            }
            .navigationTitle("Producto nuevo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Crear", action: create).disabled(sku.isEmpty) }
            }
            .onChange(of: sku) { _, _ in
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    lookup()
                }
            }
        }
    }

    private func lookup() {
        guard name.isEmpty, !sku.isEmpty else { return }
        lookingUp = true
        let current = sku
        Task {
            let found = await store.lookupMasterProductName(sku: current)
            if current == sku, name.isEmpty, let found { name = found }
            lookingUp = false
        }
    }

    private func create() {
        switch store.quickCreateProduct(sellerId: sellerId, sku: sku, name: name) {
        case .success(let id):
            onCreated(id)
            dismiss()
        case .failure(let error):
            errorMessage = error.message
        }
    }
}
