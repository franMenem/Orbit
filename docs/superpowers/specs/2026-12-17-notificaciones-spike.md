# Notificaciones: spike y verificación final

## Spike

No se hizo. Fran eligió saltearlo y verificar directo con el build real (17 dic 2026). Las variantes por defecto del plan quedaron como decisiones: apertura manual de la ventana principal, sin limpiar filtros al revelar un ticket, y el botón de Ajustes vuelve a pedir permiso.

## Verificación final

Hecha con Fran el 17 dic 2026, sobre el build Release instalado en `/Applications/Orbit.app`. Para no esperar a las 8:00 se usó una hora de prueba temporal que no quedó en el código.

| Qué se probó | Resultado |
|---|---|
| Pedido de permiso, pantalla de Ajustes, resumen diario, aviso "Vence hoy" y toque que abre el ticket (Orbit abierto) | Bien |
| Resumen apagado y un ticket marcado Done: llega solo el "Vence hoy" del ticket pendiente, y el toque lo abre | Bien |
| Orbit cerrado y la suite de tests corrida antes de la hora: llegan igual el resumen ("Tenés 21 tickets por hacer") y el "Vence hoy" | Bien; los tests no tocan los avisos reales |
| Suite completa con la hora en 8:00 | 121 tests, todos pasan |

### Sin verificar

- Toque sobre un aviso con Orbit totalmente cerrado (arranque en frío) y que abra una sola ventana.
- Toque con la ventana principal minimizada o con un sheet abierto.
- Aviso del día anterior ("Vence mañana") en pantalla; está cubierto solo por tests.
- Mac dormida a la hora del aviso.
- Build de iOS: ya estaba roto antes de esta rama (`ClipboardService.swift` importa AppKit).

### Pendientes menores conocidos

- Dos toques muy seguidos pueden abrir dos ventanas.
- Un build viejo borraría avisos de un tipo que no conoce, creados por un build más nuevo.
- El banner que aparece y se va solo es el estilo "Tiras" de macOS; se cambia a "Alertas" en Ajustes del Sistema → Notificaciones → Orbit.
