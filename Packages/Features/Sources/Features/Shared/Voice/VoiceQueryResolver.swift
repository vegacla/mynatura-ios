import Core
import Foundation
import Persistence
import Store
import SwiftData

/// Traspaso entendido por voz, listo para confirmar.
struct VoiceTransferProposal: Equatable {
    let productId: String
    let productName: String
    let quantity: Int
    let fromId: String
    let fromName: String
    let toId: String
    let toName: String
}

/// Respuestas a consultas y navegación por voz con datos locales. Lo comparten "Preguntar" y el Asistente.
@MainActor
struct VoiceQueryResolver {
    let context: ModelContext
    let sellerId: String
    let router: AppRouter
    let store: LocalStore
    var logUnrecognized = false
    /// Cierra la hoja antes de navegar.
    let close: () -> Void

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) -> [T] {
        (try? context.fetch(descriptor)) ?? []
    }

    func resolve(_ command: VoiceCommand) -> VoiceAnswer {
        if case .navigate(let destination) = command { return navigate(destination) }
        if case .transfer = command { return transferProposal(command).answer }
        guard case .query(let query) = command else {
            if case .unrecognized(let text) = command {
                if logUnrecognized { VoicePhraseLog.append(text) }
                return VoiceAnswers.notUnderstood(text)
            }
            return VoiceAnswers.notUnderstood("")
        }
        switch query {
        case .stock(let reference):
            return stockAnswer(reference)
        case .stockIn(let reference, let warehouse):
            return stockInAnswer(reference, warehouse: warehouse)
        case .customerOrders(let name):
            return customerOrdersAnswer(name)
        case .sales(let period):
            return salesAnswer(period)
        case .cycle:
            return cycleAnswer()
        case .credit:
            let snapshot = accountSnapshot()
            return VoiceAnswers.credit(snapshot?.credit, readAt: snapshot?.creditFetchedAt)
        case .payments:
            let snapshot = accountSnapshot()
            return VoiceAnswers.payments(snapshot?.documents, readAt: snapshot?.documentsFetchedAt)
        case .receivables(let name):
            return receivablesAnswer(name)
        }
    }


    private func stockAnswer(_ reference: ProductRef) -> VoiceAnswer {
        let id = sellerId
        let products = fetch(FetchDescriptor<CatalogProduct>(predicate: #Predicate { $0.sellerId == id }))
        let candidates = products.map { VoiceCandidate(id: $0.id, name: $0.name, code: $0.naturaSku) }
        let chosen: [String]
        switch ProductMatcher.resolve(reference, in: candidates) {
        case .found(let found): chosen = [found]
        case .ambiguous(let options): chosen = options
        case .notFound: chosen = []
        }
        let stock = fetch(FetchDescriptor<StockItem>(predicate: #Predicate { $0.sellerId == id }))
        let quantities = Dictionary(stock.map { ($0.sellerProductId, $0.operationalQuantity) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(products.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let facts = chosen.map { VoiceStockFact(name: names[$0] ?? $0, quantity: quantities[$0] ?? 0) }
        return VoiceAnswers.stock(spoken: spokenText(reference), facts: facts)
    }

    private func matchProduct(_ reference: ProductRef) -> (ids: [String], names: [String: String]) {
        let id = sellerId
        let products = fetch(FetchDescriptor<CatalogProduct>(predicate: #Predicate { $0.sellerId == id }))
        let candidates = products.map { VoiceCandidate(id: $0.id, name: $0.name, code: $0.naturaSku) }
        let names = Dictionary(products.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        switch ProductMatcher.resolve(reference, in: candidates) {
        case .found(let found): return ([found], names)
        case .ambiguous(let options): return (options, names)
        case .notFound: return ([], names)
        }
    }

    /// "¿Cuántos Ekos hay en la maleta?" Si la bodega no existe, responde el total.
    private func stockInAnswer(_ reference: ProductRef, warehouse spoken: String) -> VoiceAnswer {
        guard let warehouse = store.warehouse(named: spoken, sellerId: sellerId) else {
            let total = stockAnswer(reference)
            return VoiceAnswer(text: "No tengo una bodega “\(spoken)”. " + total.text, speech: "No tengo una bodega \(spoken). " + total.speech)
        }
        let match = matchProduct(reference)
        guard match.ids.count == 1, let productId = match.ids.first else { return stockAnswer(reference) }
        let units = store.stockByWarehouse(productId: productId, sellerId: sellerId)
        return VoiceAnswers.stockIn(warehouse: warehouse.name, name: match.names[productId] ?? "", quantity: units[warehouse.id] ?? 0,
                                    total: units.values.reduce(0, +))
    }

    /// Traspaso propuesto por voz: se muestra y se confirma con un toque ("la app propone, la pantalla confirma").
    func transferProposal(_ command: VoiceCommand) -> (proposal: VoiceTransferProposal?, answer: VoiceAnswer) {
        guard case .transfer(let quantity, let reference, let toSpoken, let fromSpoken) = command else {
            return (nil, VoiceAnswers.notUnderstood(""))
        }
        guard let to = store.warehouse(named: toSpoken, sellerId: sellerId) else {
            return (nil, VoiceAnswer(text: "No tengo una bodega “\(toSpoken)”."))
        }
        let match = matchProduct(reference)
        guard let productId = match.ids.first else {
            return (nil, VoiceAnswer(text: "No encontré “\(spokenText(reference))” en tu catálogo."))
        }
        guard match.ids.count == 1 else {
            let names = match.ids.prefix(4).compactMap { match.names[$0] }.joined(separator: ", ")
            return (nil, VoiceAnswer(text: "Hay varios productos parecidos: \(names). Dime cuál."))
        }
        let name = match.names[productId] ?? ""
        let units = store.stockByWarehouse(productId: productId, sellerId: sellerId)
        let others = store.warehouses(sellerId: sellerId).filter { $0.id != to.id }
        let from: Warehouse?
        if let fromSpoken {
            guard let found = store.warehouse(named: fromSpoken, sellerId: sellerId) else {
                return (nil, VoiceAnswer(text: "No tengo una bodega “\(fromSpoken)”."))
            }
            from = found
        } else {
            from = others.first { (units[$0.id] ?? 0) >= quantity } ?? others.max { (units[$0.id] ?? 0) < (units[$1.id] ?? 0) }
        }
        guard let from, from.id != to.id else { return (nil, VoiceAnswer(text: "Elige dos bodegas distintas.")) }
        let available = units[from.id] ?? 0
        guard available >= quantity else {
            return (nil, VoiceAnswer(text: available == 0 ? "No hay \(name) en \(from.name)."
                                                         : "En \(from.name) hay solo \(available) de \(name)."))
        }
        let proposal = VoiceTransferProposal(productId: productId, productName: name, quantity: quantity,
                                             fromId: from.id, fromName: from.name, toId: to.id, toName: to.name)
        return (proposal, VoiceAnswer(text: "¿Mover \(quantity) \(name) de \(from.name) a \(to.name)? Toca Mover para confirmar.",
                                      speech: "¿Muevo \(quantity) \(name) de \(from.name) a \(to.name)?"))
    }

    private func customerOrdersAnswer(_ name: String) -> VoiceAnswer {
        let id = sellerId
        let customers = fetch(FetchDescriptor<Customer>(predicate: #Predicate { $0.sellerId == id }))
        let candidates = customers.map { VoiceCandidate(id: $0.id, name: $0.displayName) }
        let match = CustomerMatcher.resolve(name: name, in: candidates)
        let names = Dictionary(customers.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        guard case .found(let customerId) = match else {
            let ambiguous: [String]
            if case .ambiguous(let options) = match { ambiguous = options.compactMap { names[$0] } } else { ambiguous = [] }
            return VoiceAnswers.customerOrders(spoken: name, match: match, customerName: nil, orders: [],
                                               ambiguousNames: ambiguous)
        }
        let orders = fetch(FetchDescriptor<CustomerOrder>(predicate: #Predicate { $0.customerId == customerId },
                                                          sortBy: [SortDescriptor(\.orderedAt)]))
        let pending = orders.filter { $0.status == .draft || $0.status == .confirmed }
        let facts = pending.map { order in
            VoiceOrderFact(cycle: order.cycle,
                           lines: (order.lines ?? []).map { VoiceStockFact(name: $0.productName, quantity: $0.quantity) })
        }
        return VoiceAnswers.customerOrders(spoken: name, match: match, customerName: names[customerId], orders: facts)
    }

    private func salesAnswer(_ period: VoicePeriod) -> VoiceAnswer {
        let interval = period.interval(containing: .now, calendar: .current)
        let id = sellerId
        let start = interval.start
        let end = interval.end
        let sales = fetch(FetchDescriptor<LocalSale>(predicate: #Predicate {
            $0.sellerId == id && $0.occurredAt >= start && $0.occurredAt < end
        })).filter { $0.syncState != .failed && $0.kind == .sale }
        let total = sales.reduce(Money.zero) { $0 + $1.total }
        return VoiceAnswers.sales(period: period, count: sales.count, total: total)
    }

    private func cycleAnswer() -> VoiceAnswer {
        let id = sellerId
        let customerCycles = fetch(FetchDescriptor<CustomerOrder>(predicate: #Predicate { $0.sellerId == id })).map(\.cycle)
        let naturaCycles = fetch(FetchDescriptor<NaturaOrder>(predicate: #Predicate { $0.sellerId == id })).map(\.cycle)
        let latest = (customerCycles + naturaCycles).filter { $0 >= 10_000 }.max()
        let settings = fetch(FetchDescriptor<SellerSettings>(predicate: #Predicate { $0.sellerId == id })).first
        let current = settings?.currentCycleCode.map {
            VoiceCycleFact(code: $0, start: settings?.currentCycleStart, end: settings?.currentCycleEnd)
        }
        return VoiceAnswers.cycle(current: current, latestKnown: latest)
    }

    /// Navegación por voz: cambia de pestaña o abre la pantalla en una hoja (cierra esta primero).
    private func navigate(_ destination: VoiceDestination) -> VoiceAnswer {
        let tab: AppTab?
        var screen: AppScreen?
        switch destination {
        case .sell: tab = .sell
        case .products: tab = .products
        case .receiving: tab = .receiving
        case .customers: tab = .customers
        case .settings: tab = .settings
        case .profit: tab = nil; screen = .profit
        case .salesHistory: tab = nil; screen = .salesHistory
        case .magazine: tab = nil; screen = .magazine
        case .orderDraft: tab = nil; screen = .orderDraft
        case .offers: tab = nil; screen = .offers
        case .account: tab = nil; screen = .account
        case .receivables: tab = nil; screen = .receivables
        case .customerOrder(let name):
            tab = nil
            let id = sellerId
            let customers = fetch(FetchDescriptor<Customer>(predicate: #Predicate { $0.sellerId == id }))
            let match = CustomerMatcher.resolve(name: name, in: customers.map { VoiceCandidate(id: $0.id, name: $0.displayName) })
            guard case .found(let customerId) = match else {
                return VoiceAnswer(text: "No encontré a “\(name)” entre tus clientes.")
            }
            var descriptor = FetchDescriptor<CustomerOrder>(predicate: #Predicate { $0.customerId == customerId },
                                                            sortBy: [SortDescriptor(\.orderedAt, order: .reverse)])
            descriptor.fetchLimit = 1
            guard let order = fetch(descriptor).first else {
                let display = customers.first { $0.id == customerId }?.displayName ?? name
                return VoiceAnswer(text: "\(display) no tiene pedidos.")
            }
            screen = .customerOrder(id: order.id)
        }
        let router = router
        if let tab { router.tab = tab }
        close()
        if let screen {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                router.pendingScreen = screen
            }
        }
        return VoiceAnswer(text: "Abriendo \(destination.label).")
    }

    private func receivablesAnswer(_ name: String?) -> VoiceAnswer {
        guard let name else {
            return VoiceAnswers.debtors(store.debtors(sellerId: sellerId).map { ($0.name, $0.debt.balancePesos) })
        }
        let id = sellerId
        let customers = fetch(FetchDescriptor<Customer>(predicate: #Predicate { $0.sellerId == id }))
        let match = CustomerMatcher.resolve(name: name, in: customers.map { VoiceCandidate(id: $0.id, name: $0.displayName) })
        guard case .found(let customerId) = match else { return VoiceAnswer(text: "No encontré a “\(name)” entre tus clientes.") }
        let display = customers.first { $0.id == customerId }?.displayName ?? name
        return VoiceAnswers.customerDebt(name: display, debt: store.customerDebt(sellerId: sellerId, customerId: customerId))
    }

    private func accountSnapshot() -> NaturaAccountSnapshot? {
        let id = sellerId
        return fetch(FetchDescriptor<NaturaAccountSnapshot>(predicate: #Predicate { $0.sellerId == id })).first
    }

    private func spokenText(_ reference: ProductRef) -> String {
        switch reference {
        case .sku(let code): "código \(code)"
        case .text(let text): text
        }
    }
}
