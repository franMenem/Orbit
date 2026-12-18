# Inbox de vencimientos, tilde de proyecto completo y selección sin azul

Aprobado por Fran el 18 dic 2026. Es un cambio chico: este diseño corto registra lo que se habló.

## Por qué

Fran quiere abrir Orbit y ver de un vistazo qué tickets vencen pronto, sin que se acumule un historial con varios avisos del mismo ticket. Quiere también ver sin entrar qué proyectos están terminados. Y la selección azul de la lista en el tema Papel le resulta fea.

## Enfoques considerados

- **Inbox calculado al momento, una fila por ticket** (elegido). Se arma con las fechas de vencimiento cada vez que se muestra, sin guardar nada. No se acumula, nunca hay dos filas del mismo ticket y no hay nada que limpiar.
- **Historial de avisos entregados.** Descartado por Fran: un mismo ticket juntaría cuatro avisos.
- **Inbox con cambios de estado ("terminado", "cambió a…").** Descartado por Fran ("no importa el tema de actualizar los estados").

## Qué se construye

### 1. Selección sin azul

En la lista de tickets (vista de proyecto y vistas guardadas), seleccionar un ticket no muestra el resaltado azul de macOS. Queda solo el fondo suave del color del tema con la barrita a la izquierda, que la fila ya dibuja. Vale para los dos temas.

Siguen andando: click para seleccionar, ↑/↓ para moverse entre tickets visibles, ⌫ para borrar con confirmación, menú contextual y el scroll al ticket seleccionado.

Causa: `List(selection:)` dibuja su propio resaltado con el color de acento del sistema, y `.listRowBackground(.clear)` no lo oculta. El tema Papel tiene acento naranja, así que el azul no sale del tema.

### 2. Tilde de proyecto completo

En la barra lateral, al lado del nombre del proyecto, aparece un tilde cuando el proyecto tiene al menos un ticket y todos están en Done o Cancelled. Basta uno en Backlog, Todo o In Progress para que no aparezca. Un proyecto sin tickets no lo lleva.

### 3. Inbox de vencimientos

- Hay una entrada "Inbox" arriba de los workspaces en la barra lateral. Su número es la cantidad de tickets vencidos, que vencen hoy o que vencen mañana; si es 0, no se muestra.
- Al elegirla, la columna central lista los tickets abiertos con fecha de vencimiento de todos los workspaces. Abierto quiere decir que no está en Done ni en Cancelled, el mismo criterio que usan los avisos.
- Hay una fila por ticket y van agrupados: **Vencidos**, **Hoy**, **Mañana**, **Próximos 7 días** (de 2 a 6 días) y **Más adelante**. Dentro de cada grupo se ordenan por fecha y, a igual fecha, por código.
- Cada fila muestra el ícono de estado, el código, el título, el proyecto y el texto relativo: "venció ayer", "venció hace 3 días", "vence hoy", "vence mañana", "vence el vie 25" o "vence el 8 ene". Los vencidos van en rojo.
- Tocar una fila selecciona el ticket y abre su detalle a la derecha, sin salir del Inbox.
- El día de vencimiento se calcula igual que en los avisos: el día local de `dueDate`.
- Al cambiar el día, el Inbox y el número se recalculan solos.
- Si no hay nada: "Nada por vencer".

## Decisiones mías (para que Fran las revise)

- El grupo se llama **"Próximos 7 días"** y no "Esta semana", porque abarca de 2 a 6 días hacia adelante y no depende del día en que arranca la semana.
- Tocar una fila del Inbox **no** te lleva al proyecto: abre el detalle y te deja en el Inbox, para que puedas revisar varios seguidos.
- El Inbox está en español, igual que los avisos. El resto de la interfaz sigue mezclada, como hoy (la localización está en el Roadmap).
- En el Inbox ↑/↓ mueven la selección y ⌫ borra con confirmación, igual que en la lista.
- Con el detalle abierto, la capa oscura tapa el Inbox: para pasar a otro ticket hay que cerrar el detalle y tocar el siguiente (dos clicks). Así funciona hoy el detalle en toda la app.
- ⌘N con el Inbox abierto crea el ticket en el primer proyecto, como hoy cuando no hay proyecto elegido. Como no tiene fecha, no aparece en el Inbox.
- El Inbox lista los mismos tickets que recorren los avisos: los que tienen proyecto y workspace.

## Fuera de alcance

Cambios de estado en el Inbox, historial de avisos, marcar como leído y push a `origin`. El push se hace después de esta rama.

## Verificación

18 dic 2026, en la app instalada (build Release), con Fran:

- Selección en la lista, en Papel y en Nocturne: sin azul; click en cualquier parte de la fila; ↑/↓ mueven la selección (la primera versión, con `List`, no las recibía: se pasó a `ScrollView` + `LazyVStack`); ⌫ pide confirmar; menú contextual y botón de IA andan; encabezados fijos; escribir en el detalle no mueve la lista.
- Tilde: aparece al pasar a Done el último ticket abierto y se va al reabrir uno.
- Inbox: grupos y textos correctos, vencidos en rojo, número en la barra lateral, click abre el detalle sin salir del Inbox, un ticket pasado a Done desaparece, ocultar y mostrar la barra lateral no saca del Inbox.
- Sin verificar a mano: tocar un aviso con el Inbox abierto (cubierto por el test `revealLeavesInbox`).
- Tests: 155, `** TEST SUCCEEDED **`.
