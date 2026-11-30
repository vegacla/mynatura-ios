import Core
import DesignSystem
import Persistence
import SwiftData
import SwiftUI
import Store

/// Ajustes › Bodegas (docs/warehouses-proposal.md): crear, renombrar, ordenar y archivar.
/// La primera es la principal; la que dice "En uso" es la última usada para vender, recibir o contar.
struct WarehousesScreen: View {
    @Environment(LocalStore.self) private var store
    @Query private var warehouses: [Warehouse]
    @Query private var lots: [InventoryLotRecord]
    @Query private var settings: [SellerSettings]
    let sellerId: String
    @State private var editing: Warehouse?
    @State private var creating = false
    @State private var nameInput = ""
    @State private var message: (text: String, isError: Bool)?

    init(sellerId: String) {
        self.sellerId = sellerId
        _warehouses = Warehouse.activeQuery(sellerId: sellerId)
        _lots = Query(filter: #Predicate<InventoryLotRecord> { $0.sellerId == sellerId && $0.remaining > 0 })
        _settings = Query(filter: #Predicate<SellerSettings> { $0.sellerId == sellerId })
    }

    var body: some View {
        let principal = warehouses.first?.id
        let values = Dictionary(grouping: lots, by: { $0.warehouseId ?? principal ?? "" })
            .mapValues { WarehouseRules.value(of: $0.map(\.lot)) }
        let total = WarehouseRules.value(of: lots.map(\.lot))
        let activeId = settings.first?.activeWarehouseId ?? warehouses.first?.id
        List {
            Section {
                ForEach(Array(warehouses.enumerated()), id: \.element.id) { index, warehouse in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(warehouse.name).font(.headline)
                            HStack(spacing: 6) {
                                if index == 0 { StatusBadge("Principal") }
                                if warehouse.id == activeId { StatusBadge("En uso", tone: .success) }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(values[warehouse.id]?.units ?? 0) u.").monospacedDigit()
                            Text((values[warehouse.id]?.cost ?? .zero).formatted).font(.caption).monospacedDigit()
                        }
                        .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        nameInput = warehouse.name
                        editing = warehouse
                    }
                    .swipeActions {
                        Button("Archivar", role: .destructive) { archive(warehouse) }
                    }
                    .contextMenu {
                        Button("Renombrar") {
                            nameInput = warehouse.name
                            editing = warehouse
                        }
                        if index > 0 {
                            Button("Subir") { store.moveWarehouse(warehouse.id, sellerId: sellerId, up: true) }
                        }
                        if index < warehouses.count - 1 {
                            Button("Bajar") { store.moveWarehouse(warehouse.id, sellerId: sellerId, up: false) }
                        }
                        Button("Usar para vender y recibir") { store.setActiveWarehouse(warehouse.id, sellerId: sellerId) }
                        Button("Archivar", role: .destructive) { archive(warehouse) }
                    }
                }
                Button {
                    nameInput = ""
                    creating = true
                } label: {
                    Label("Agregar bodega", systemImage: "plus")
                }
            } footer: {
                Text("Toca una bodega para renombrarla; mantén presionado para ordenarla o elegirla. Solo se archiva una bodega vacía: mueve antes su stock desde la ficha del producto.")
            }
            if let message {
                Section { AlertBanner(message.text, tone: message.isError ? .danger : .success) }
            }
            Section {
                LabeledContent("Unidades", value: "\(total.units)")
                LabeledContent("Valor a costo") { MoneyText(total.cost) }
                NavigationLink { WarehouseTransferScreen(sellerId: sellerId) } label: {
                    Label("Mover entre bodegas", systemImage: "arrow.left.arrow.right")
                }
                NavigationLink { WarehouseReplenishScreen(sellerId: sellerId) } label: {
                    Label("Reponer bodega", systemImage: "bag.badge.plus")
                }
            } header: {
                Text("Inventario")
            } footer: {
                if total.unitsWithoutCost > 0 {
                    Text("\(total.unitsWithoutCost) unidad(es) sin costo conocido no suman al valor: complétalo en los lotes del producto.")
                } else {
                    Text("Valor a costo de compra de cada lote. Los regalos de Natura valen 0.")
                }
            }
        }
        .navigationTitle("Bodegas")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.ensureWarehouses(sellerId: sellerId) }
        .alert("Nueva bodega", isPresented: $creating) {
            TextField("Nombre", text: $nameInput)
            Button("Cancelar", role: .cancel) {}
            Button("Agregar") { create() }
        }
        .alert("Renombrar bodega", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Nombre", text: $nameInput)
            Button("Cancelar", role: .cancel) { editing = nil }
            Button("Guardar") { rename() }
        }
    }

    private func create() {
        switch store.createWarehouse(sellerId: sellerId, name: nameInput) {
        case .success:
            message = nil
            Haptics.success()
        case .failure(let error):
            message = (error.message, true)
            Haptics.error()
        }
    }

    private func rename() {
        guard let warehouse = editing else { return }
        editing = nil
        if let error = store.renameWarehouse(warehouse.id, sellerId: sellerId, name: nameInput) {
            message = (error.message, true)
            Haptics.error()
        } else {
            message = nil
        }
    }

    private func archive(_ warehouse: Warehouse) {
        if let error = store.archiveWarehouse(warehouse.id, sellerId: sellerId) {
            message = (error.message, true)
            Haptics.error()
        } else {
            message = ("\(warehouse.name) archivada.", false)
            Haptics.success()
        }
    }
}
