# Propuesta — Bodegas y stock por bodega

> **Estado:** B1, B2 y B3 implementadas el 2026-11-30, sin probar en iPhone.
> Respeta los principios de `ios-app-design.md`: offline primero, `Core` solo Foundation, reglas con tests.

---

## 1. Idea

La consultora guarda productos en varios lugares: **Casa, Negocio y Maleta**. La app muestra cuánto hay en cada uno,
vende y recibe en la bodega elegida, cuenta por bodega y mueve unidades entre bodegas **sin cambiar costos ni ganancias**.

Decisiones (2026-11-30):
- Bodegas por defecto: **Casa** (principal), **Negocio** y **Maleta**. Se pueden renombrar, ordenar, agregar y archivar (vacías).
- **Bodega en uso = la última usada** (para vender, recibir o contar), y se puede cambiar en cada pantalla.
- Si en la bodega de venta falta stock y hay en otra, la app ofrece **"Traer y vender"** (traspaso + venta).
- El **inventario inicial** se cuenta **por bodega**.

## 2. Modelo

**La bodega es un atributo del lote.** El stock de una bodega es la suma de sus lotes; no hay un saldo aparte.

| Cambio | Detalle |
|---|---|
| `Warehouse` (@Model) | `id`, `sellerId`, `name`, `sortOrder` (la primera es la principal), `createdAt`, `archivedAt` |
| `InventoryLotRecord.warehouseId?` | nil = principal (datos anteriores). `ensureWarehouses` los fija en la principal al abrir la app. |
| `InventoryEventRecord.warehouseId?`, `transferId?` | Kardex por bodega; un traspaso es una salida y una entrada con el mismo `transferId`. |
| `InventoryEventKind.transfer` | "Traspaso". En el kardex total suma 0. |
| `SellerSettings.activeWarehouseId?` | Última bodega usada. |
| `InitialInventoryCount` (@Model) | Conteo en curso del inventario inicial (bodega × producto). Se borra al registrar. |
| `StockItem` | Sigue siendo el **total** del producto. |

**Traspaso:** divide el lote: el original queda con lo que no se movió y un lote nuevo en la otra bodega con el **mismo
costo, fecha de recepción, origen, línea de pedido y sugerido**. Se mueven primero las unidades que el método de costeo
haría salir primero (`WarehouseRules.transferPlan`). Las salidas usan los lotes de la bodega, pero el precio de referencia
de las unidades gratis se calcula con el historial completo del producto (`CostingEngine.consume(history:)`).
Completar el costo de un lote desconocido completa también sus partes en otras bodegas.

## 3. Flujos

| Flujo | Comportamiento |
|---|---|
| **Inventario inicial** (Ajustes › Natura) | Se elige "Contando en" y se cuenta (escáner +1 o a mano); queda guardado. Al registrar: ventas previas = comprado − total contado (FIFO); lo que queda se reparte por bodega, lo más antiguo en la bodega en uso; lo contado de más entra como lote "Inventario inicial" en esa bodega (`WarehouseRules.initialInventoryPlan`). Los repartos quedan como traspasos "Inventario inicial" en el kardex. |
| **Vender / obsequiar** | Carro: "Vender desde". Las salidas consumen solo esa bodega. Si falta y hay en otras: "Traer y vender". |
| **Recibir** | Detalle del pedido: "Recibir en". Recibir por línea, código, voz o foto usan esa bodega. Faltantes: concilian la bodega en uso. |
| **Conciliar** | Ficha del producto: se elige la bodega; el conteo pasa a ser el stock de esa bodega. Foto e inventario de repisa concilian la bodega en uso. |
| **Mover** | Ficha del producto › Stock por bodega › "Mover entre bodegas". |
| **Respaldo** | Versión 2: bodegas, bodega de lotes y movimientos, traspasos, bodega en uso y conteo en curso. Un respaldo v1 queda todo en la principal. |

Con una sola bodega (archivando las demás) no se ven selectores ni desgloses.

## 4. Etapas

| Etapa | Contenido | Estado |
|---|---|---|
| B1 | Modelo, Core (`WarehouseRules` + tests), Ajustes › Bodegas, inventario inicial por bodega con borrador, stock por bodega y "Mover" en la ficha, respaldo v2 | ✅ 2026-11-30 (sin verificar) |
| B2 | Vender, recibir y conciliar por bodega; "Traer y vender"; kardex y lotes por bodega | ✅ 2026-11-30 (sin verificar) |
| B3 | Filtro por bodega en Productos y Vender; pantalla de traspaso con escáner (armar la maleta); reposición; voz; valor del inventario por bodega | ✅ 2026-11-30 (sin verificar) |

## 5. B3 en detalle

- **Productos:** selector "Bodega" (Todas / cada una). Con una bodega elegida, solo lo que tiene stock ahí y su cantidad; con "Todas", el desglose "Casa 3 · Maleta 1" en cada fila. Menú 🏢 con "Mover entre bodegas" y "Reponer bodega".
- **Vender:** "Vendiendo desde" (la bodega en uso, la misma del carro). Primero lo que hay en esa bodega; abajo, "En otras bodegas" (el carro ofrece "Traer y vender").
- **Mover entre bodegas** (armar la maleta): desde / hacia, escáner continuo (+1 por lectura, hasta lo que hay en el origen) o búsqueda; "Mover N a Maleta" mueve todo junto (`LocalStore.transferStock(lines:)`, valida antes de mover).
- **Reponer bodega:** elige la bodega y un mínimo por producto (se recuerda); propone lo que está bajo el mínimo y hay en otras (`WarehouseRules.replenishment`), se pueden desmarcar y "Traer N u." los mueve desde las otras bodegas en su orden.
- **Valor por bodega** (Ajustes › Bodegas): unidades y valor a costo de cada lote (`WarehouseRules.value`); las unidades sin costo no suman y se avisan.
- **Voz** ("Preguntar"):
  - "¿Cuántos Ekos hay en la maleta?" → `VoiceQuery.stockIn`: stock de esa bodega y el total. Si la bodega no existe, responde el total.
  - "Mueve tres Kaiak a la maleta" · "pasa dos del 12345 desde casa al negocio" → `VoiceCommand.transfer`. La respuesta propone el traspaso ("¿Mover 3 Kaiak de Casa a Maleta?") y se confirma con el botón **Mover**. Sin "desde", sale de la primera bodega que tenga suficiente.
  - El Asistente y los Atajos de Siri no mueven stock: indican usar Preguntar.
