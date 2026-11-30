# MyNatura — Funcionalidades

> Resumen de lo que hace la app hoy (2026-11-30). El detalle de cada parte está en los documentos enlazados.
> Lo marcado con *(sin verificar)* está implementado pero aún no se ha probado en el iPhone (ver `pending.md`).

MyNatura es la app de trabajo diario de **una consultora Natura**: vender, recibir pedidos, llevar el inventario y los clientes, y saber cuánto gana.
Todo vive en el iPhone (SwiftData), funciona **sin conexión** y habla directo con Natura (minegocio y GSP) solo cuando hace falta. No hay backend propio ni cuenta en la app.

---

## 1. Vender (pestaña **Vender**)

- **Lista de productos con stock**, con foto, precio sugerido y unidades disponibles. Búsqueda por nombre, SKU o EAN. Con varias bodegas, **"Vendiendo desde"**: primero lo de esa bodega y aparte lo que está en otras.
- **Agregar al carro** con un toque, con el **escáner** de código de barras o **dictando** la venta ("dos Kaiak a nueve noventa para María").
- **Carro:**
  - **vender desde** una bodega (la última usada); si falta ahí y hay en otra, **"Traer y vender"**;
  - cantidad (hasta el stock), precio final editable y precio sugerido;
  - si el precio queda bajo el sugerido o en cero, pide un **motivo** (descuento, regalo, etc.);
  - **cliente** opcional: elegir uno existente o **crear uno nuevo** ahí mismo;
  - **fiado**: la venta queda por cobrar al cliente;
  - nota general y total.
- **Obsequios** a terceros: salen del stock y se registran como pérdida.
- **Historial de ventas**: cliente, fecha, total y líneas con foto; badges *Obsequio* y *Fiado*; marcar o quitar fiado.

## 2. Productos (pestaña **Productos**)

- **Catálogo** armado con los pedidos Natura y el catálogo del ciclo vigente (no se crean productos a mano).
- Cada fila: **foto**, nombre, SKU, stock, precio de compra y sugerido, categoría y ciclo.
- **Detalle del producto:**
  - **foto grande** que se abre a pantalla completa con **zoom** (pellizcar y doble toque);
  - precios, **EAN asociados** (agregar con teclado o escáner);
  - **stock por bodega** y **mover entre bodegas** (sin cambiar el costo);
  - **conciliación física** por bodega: stock teórico y operativo, conteo (también por voz), diferencia y observación;
  - **lotes** con su costo y bodega, y **kardex** (entradas, salidas y saldo), filtrable por bodega.
- **Bodegas** (Ajustes › Bodegas): Casa, Negocio y Maleta por defecto; renombrar, ordenar, agregar y archivar; unidades y **valor a costo** por bodega. Ver `warehouses-proposal.md`.
- **Filtro por bodega** en la lista (o desglose "Casa 3 · Maleta 1"), **mover entre bodegas** con escáner (armar la maleta) y **reponer bodega** hasta un mínimo por producto.
- **Foto de producto**: con el escáner o una foto de la etiqueta reconoce el producto (EAN, código Natura o nombre) y ofrece acciones: tomar inventario, asociar EAN, agregar a la venta o a un pedido de cliente, recibir, ver ficha. Incluye **inventario de repisa** (cada lectura suma 1). Ver `product-photo-proposal.md`.
- Las fotos vienen del catálogo del ciclo de Natura y quedan en caché para verlas sin conexión.

## 3. Recepción (pestaña **Recepción**)

- **Pedidos Natura** entregados, con número, fecha, ciclo y progreso de recepción.
- **Recibir en** una bodega (la última usada).
- **Recibir por línea**: cantidad recibida, precio de venta y faltantes; "Aplicar faltantes al stock".
- **Recibir por código**: escáner continuo; cada lectura suma 1 a su línea. También **por voz** y en **modo sin manos**.
- **Cerrar / reabrir** pedido.
- **Armar pedido** del ciclo (borrador local): encargos confirmados de clientes − stock (y quién los pidió), ofertas y reposición, **barra de puntos** con tope, compra estimada y **compartir la lista** para cargarla en GSP. El envío a Natura aún no está (ver `natura-order-placement.md`).

## 4. Clientes (pestaña **Clientes**)

- **Pedidos de clientes** por ciclo (borrador, confirmado, cumplido, cancelado): no mueven stock, alimentan el pedido a Natura. Se pueden **dictar**.
- **Fichas de clientes**: nombre, RUT, teléfono, notas, pedidos y compras.
- **Por cobrar (fiado):** cuánto debe cada cliente, compras pendientes, **registrar pagos** (abonos a la compra más antigua) y **recordar cobro por WhatsApp**. Lista general en Ajustes › Por cobrar.
- **Revista del ciclo:** abrir y compartir el link oficial (con el código de consultora), PDF completo, envío por WhatsApp a cada cliente y **"Mi selección del ciclo"** en PDF (foto, nombre, código, precio y oferta).

## 5. Natura (desde Ajustes)

- **Importar desde Natura** con código y contraseña (la contraseña se puede guardar en el Keychain con **Touch ID**; nunca sale del iPhone):
  - todos los **pedidos entregados** con sus líneas (Excel del pedido; página como respaldo);
  - **ciclo vigente** con fechas;
  - **catálogo del ciclo**: categoría, precios de compra y venta, puntos, oferta y foto.
- **Agregar inventario actual** (una vez), **por bodega**: el conteo queda guardado hasta registrarlo; lo contado pasa a ser el stock de cada bodega y la diferencia con lo comprado se registra como ventas previas.
- **Cuenta Natura:** crédito disponible, bloqueo, documentos y vencimientos de pago.
- **Ofertas del ciclo**, con búsqueda.
- Detalle técnico en `natura-integration.md`.

## 6. Costos y ganancias

- **Inventario por lotes** con el costo real de cada pedido.
- Método de costeo a elección: **FIFO, LIFO o Mayor precio**. Los regalos de Natura (costo 0) se valorizan según el método.
- **Reporte de ganancias**: ventas − costo de lo vendido, y obsequios como pérdida.
- Reglas en `local-first-migration.md` §4.

## 7. Voz, Asistente y Siri

- **Dictado** en el carro, pedidos de clientes, recepción y conciliación; **consultas habladas** desde cualquier pantalla ("¿cuánto me queda del Ekos?", "¿quién me debe?", "¿cuándo cierra el ciclo?"); **navegación por voz** ("abre la revista"); **bodegas por voz** ("¿cuántos Ekos hay en la maleta?", "mueve tres Kaiak a la maleta", con confirmación).
- **Vocabulario propio** con los productos y clientes, para reconocer mejor marcas y nombres.
- **Asistente** (✨): una sola hoja para escanear, hablar o escribir; reconoce el producto o cliente y ofrece las acciones que aplican (vender, cobrar, llamar, WhatsApp, compartir). Ver `unified-assistant-proposal.md`.
- **Atajos de Siri** (10), algunos responden **sin abrir la app**: consultar, quién me debe, cuándo cierra el ciclo, cuánto crédito tengo, cuánto vendí hoy; otros abren la app en la acción (foto de producto, asistente, etc.).
- Ajustes › Voz: servidores de Apple (opcional), respuestas habladas, recepción sin manos y registro local de frases no entendidas. Ver `voice-interaction-proposal.md`.

## 8. Ajustes, respaldo y diagnóstico

- **Respaldo** JSON: exportar e importar, con recordatorio semanal. No incluye la contraseña de Natura.
- Método de costeo, bodegas, voz, Natura, por cobrar, historial y reportes.
- **Borrar datos del iPhone** (deja la app como recién instalada).
- **Diagnóstico**: red, último error y log para compartir.

## 9. Límites conocidos

- Instalación con Apple ID gratuito (Sideloadly): la app caduca a los **7 días** y hay que reinstalarla (los datos se conservan). Sin widgets, push ni iCloud.
- El pedido a Natura se arma en la app pero se **carga a mano** en GSP.
- Solo hay fotos de productos que están en el catálogo del ciclo vigente (o lo estuvieron en una importación anterior).
- Sin Apple Intelligence en el iPhone SE 3: la interpretación por voz usa reglas propias, no un modelo de lenguaje.
- Lo que falta y lo que hay que verificar en el iPhone está en `pending.md`.
