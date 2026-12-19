# Notificaciones en Orbit — diseño

Fecha: 2026-12-17 · Estado: pendiente de aprobación

## Para qué

Hoy Orbit no avisa nada: para saber qué hay pendiente o qué vence hay que abrir
la app y mirar. Fran quiere que Orbit le avise solo, en dos momentos:

1. **Resumen diario** a las 8:00: cuántos tickets tiene por hacer.
2. **Recordatorio de vencimiento**: el día anterior y el mismo día en que vence
   un ticket.

Al tocar un aviso de vencimiento, Orbit se abre en ese ticket.

## Objetivos

- Resumen diario a las 8:00 hora local: "Tenés X tickets por hacer".
  - "Por hacer" = estado **Todo** o **In Progress** (decidido por Fran).
  - Si X es 0, no llega aviso (decidido por Fran).
- Por cada ticket con fecha de vencimiento: un aviso el día anterior y otro el
  mismo día (decidido por Fran).
- Tocar un aviso de vencimiento abre Orbit con ese ticket seleccionado
  (pedido por Fran).
- Los avisos llegan aunque Orbit esté cerrado.
- Sin dependencias de terceros, igual que el resto de la app.

## Fuera de alcance

- Elegir la hora desde la app (queda fija en 8:00; ver "Decisiones mías").
- Posponer, botones de acción dentro del aviso, globo con número en el Dock.
- Insistir con tickets ya vencidos (después del día de vencimiento no hay más
  avisos para ese ticket).
- iPhone / iPad.
- Avisos disparados por la API o el MCP.

## Lo que haría que esto fracase aunque "funcione"

- Un aviso con un número que no coincide con lo que se ve al abrir Orbit.
- Avisos de tickets ya terminados, cancelados o borrados.
- Avisos duplicados del mismo ticket el mismo día.
- Que tocar el aviso abra Orbit pero no muestre el ticket.

## Restricciones y estado actual

- No existe código de notificaciones. La app no está en sandbox ni tiene
  archivo de entitlements; se instala con `scripts/install.sh` (build Release
  copiado a `/Applications`), firma automática, bundle `com.fran.Orbit`.
- `Issue.dueDate` ya existe y **ya se puede cargar desde la app**: el detalle
  del ticket tiene un selector de fecha ("Due", en `IssueDetailView.swift`).
  No hace falta construirlo.
- Las fechas de vencimiento son por día. Las que entran por la API quedan en
  las 00:00 locales; las del selector de la app pueden traer una hora
  cualquiera. Toda la lógica debe comparar **por día calendario local**, nunca
  por instante.
- Los datos solo cambian con Orbit abierto: lo que llega por la API espera en
  `Inbox/` hasta que la app lo importa. Esto vale mientras CloudKit esté
  apagado (ver "Límites conocidos").
- `InboxSync` ya observa `ModelContext.didSave` y reacciona con un retardo de
  ~1 s. Ese retardo vive solo en memoria: si la app se cierra antes, no corre.
- `Selection` es por ventana (dueño: `RootSplitView`). Asignar un
  `selectedProject` distinto borra `selectedIssue` y `selectedSavedView`, así
  que el orden importa. `SidebarView` además selecciona el primer proyecto al
  aparecer.
- `AppActions` es una sola instancia compartida por todas las ventanas. No
  existe un delegado de app.
- `IssueListView` enlaza su lista directamente a `selection.selectedIssue`, y
  su diálogo de borrado lee `selection.selectedIssue` recién al confirmar.
- El target también compila para iOS (fuera de alcance acá). Todo lo nuevo que
  dependa de AppKit va detrás de `#if os(macOS)`, como el código existente.
- Los tests usan Swift Testing y la app corre como host de tests con el bundle
  real `com.fran.Orbit`: el centro de notificaciones que verían es el real. La
  guarda `InboxImporter.isRunningUnderTests` solo cubre `startFromUI`; varios
  tests llaman a `InboxSync.start(context:)` directamente.

## Enfoques considerados

**A. La propia app programa los avisos (elegido por Fran).** Con
`UserNotifications`, Orbit deja programados en macOS los avisos cada vez que
cambian los datos. macOS los muestra aunque la app esté cerrada. Funciona
porque Orbit es la única que escribe sus datos: si está cerrada, nada cambia y
lo programado sigue siendo cierto. Tocar el aviso abre Orbit directamente. La
parte delicada es reprogramar bien en cada cambio.

**B. Un ayudante aparte que corre a las 8.** Un programa lanzado por macOS que
lee `Export/issues.json` y avisa. Calcula el número en el momento, pero es una
segunda pieza para instalar y mantener, y abrir el ticket al tocar requiere
agregarle a Orbit un enlace propio. Más trabajo por una ventaja que A ya cubre.

**C. Un script con las integraciones de Python.** Lo más rápido, pero esos
avisos no pueden abrir el ticket al tocarlos. Descartado.

## Diseño

### Piezas

1. **Planificador** (lógica pura, sin sistema). Recibe los tickets, la fecha
   actual y el calendario, y devuelve la lista completa de avisos que deberían
   estar programados: identificador, título, texto, cuándo, y a qué ticket
   apunta. Es donde viven todas las reglas y lo que se testea.
   - "Cuándo" son **componentes de calendario sin zona horaria** (año, mes,
     día, hora, minuto), nunca un instante. Así un cambio de zona o de horario
     de verano no corre el aviso.
   - Lee siempre los datos del mismo contexto que usa la interfaz (el que ya
     tiene `InboxSync`), nunca uno propio: otro contexto no vería los cambios
     sin guardar. Hoy ese contexto solo se obtiene a través de una ventana.
   - Solo considera tickets que la interfaz puede mostrar (workspace →
     proyecto → ticket). Un ticket sin proyecto no cuenta ni avisa.
2. **Programador**. Aplica esa lista al centro de notificaciones de macOS.
   Habla con el sistema a través de un protocolo, para reemplazarlo en tests.
   - Aplica **diferencias**, nunca borra todo para volver a cargar:
     - un aviso pendiente con el mismo identificador, contenido y momento **no
       se toca** (reemplazarlo podría descartar una entrega de hoy que macOS
       todavía no hizo);
     - si el identificador coincide pero cambió el contenido o el momento, se
       reemplaza. Reemplazar es **agregar con el mismo identificador** (el
       sistema sustituye); nunca quitar y volver a agregar el mismo
       identificador en un mismo recálculo, porque quitar es asíncrono y
       puede borrar el nuevo;
     - "mismo contenido y momento" y "momento pasado" se deciden solo con
       datos propios de Orbit guardados en el aviso (una huella de texto +
       año/mes/día/hora/minuto, en tipos simples), nunca comparando objetos
       del sistema, que pueden volver distintos de como se cargaron;
     - un aviso pendiente que no está en la lista se quita, **salvo** que su
       momento ya haya pasado: ese es un aviso que macOS todavía no entregó
       (por ejemplo, la Mac durmió a las 8:00) y solo se quita si la función
       de "dejó de ser cierto" lo indica. Esta excepción vale **solo para
       avisos de una vez**; el resumen repetitivo no tiene "momento pasado" y
       se quita siempre que no esté en la lista.
     - Si el interruptor de un tipo está apagado, se quitan todos sus avisos
       pendientes, sin excepción, y también se retiran los ya entregados.
     - Al recalcular, primero se quitan los pendientes de momento pasado que
       dejaron de ser ciertos, antes que cualquier otra cosa.
   - Un recálculo termina recién cuando el centro confirma el resultado: **una
     sola** relectura de los pendientes después de agregar y quitar, con
     tiempo acotado. Quitar avisos no avisa cuándo terminó, y cerrar la app
     justo después podría perderlo. Si la relectura no coincide con la lista
     (un aviso se disparó en el medio, macOS rechazó o descartó un pedido), se
     registra en el log y el recálculo **termina igual**; el próximo disparo
     reintenta. Nunca se queda reintentando ni traba los recálculos siguientes.
   - Los recálculos van **de a uno**: si llega otro mientras uno corre, se
     ejecuta después y gana el más nuevo.
   - También retira los avisos **ya entregados** que dejaron de ser ciertos.
     Esa decisión no sale de la lista de pendientes (un aviso entregado nunca
     está en ella): la toma una función pura del Planificador que recibe cada
     aviso entregado y el estado actual. Para eso cada aviso lleva en sus datos
     el ticket, el tipo y el día de vencimiento (o el N, en el resumen).
   - Antes de programar lee el estado actual del permiso. Si no está
     concedido, no agrega nada, pero **sí aplica las bajas**: trata la lista
     como vacía, con las mismas reglas. Si no, avisos viejos quedarían
     guardados y saldrían al volver a activar el permiso.
3. **Disparo**. Se recalcula:
   - al iniciar la app;
   - cuando vuelve a estar activa y cuando deja de estarlo;
   - después de cada guardado, pudiendo agrupar con el mismo retardo de ~1 s;
   - cuando cambia el día calendario y cuando la Mac despierta (ese aviso de
     despertar llega por el centro de `NSWorkspace`, no por el
     `NotificationCenter.default` que usa el resto de la app);
   - cuando se responde el pedido de permiso y cuando cambia cualquiera de los
     dos interruptores de Ajustes (esos no pasan por un guardado de datos);
   - **antes de cerrarse la app, siempre**: primero se guardan los datos (un
     deshacer deja cambios sin guardar) y después se hace un recálculo final;
     si el guardado falla, no se reprograma. La app espera a que termine, con
     un máximo de 2 segundos. El retardo
     sirve para agrupar, no puede ser el único camino. La espera no puede
     bloquear el hilo principal (el Planificador lee los datos ahí): el cierre
     se posterga y se completa cuando el recálculo confirma.
4. **Respuesta al toque**. Un delegado del centro de notificaciones recibe el
   toque, busca el ticket y lo selecciona.
   - El delegado se asigna **antes de que la app termine de arrancar** (en el
     arranque de `OrbitApp` o con un delegado de app), nunca desde una vista.
     Si no, el toque que lanza a Orbit cerrado se pierde. Hoy todo el arranque
     de la app cuelga de vistas; este es el único punto que no puede.
   - El proyecto aísla todo al hilo principal por defecto
     (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`) y macOS puede llamar al
     delegado desde otro hilo. Los métodos del delegado son `nonisolated`,
     usan la variante con completion handler, extraen solo valores simples
     (identificador del ticket, tipo) y pasan explícitamente al hilo principal
     antes de tocar estado compartido.

### Reglas del resumen diario

- Un único aviso **repetitivo**, todos los días a las 8:00 hora local (hora y
  minuto, con repetición).
- Texto: "Tenés 1 ticket por hacer" / "Tenés N tickets por hacer".
- N = tickets vivos en Todo o In Progress, de todos los workspaces.
- Si N = 0, el aviso repetitivo se elimina.
- Como es repetitivo y el número solo cambia con Orbit abierto, sigue siendo
  correcto aunque Orbit pase días cerrado.
- Tocarlo abre Orbit sin cambiar la selección.
- Si N cambia, el resumen ya entregado que siga en el Centro de Notificaciones
  se retira.

### Reglas de los recordatorios de vencimiento

- Para cada ticket con `dueDate` cuyo estado no sea Done ni Cancelled:
  - 8:00 del día anterior: "Vence mañana" + código y título.
  - 8:00 del día de vencimiento: "Vence hoy" + código y título.
  - El texto incluye además **la fecha de vencimiento** (por ejemplo "sáb 19
    dic"). Si la Mac estuvo dormida varios días y el aviso llega tarde, la
    fecha deja claro de cuándo era.
- Cada uno es un aviso de una sola vez, por componentes de calendario.
- No se programa ningún aviso cuyo momento ya pasó.
- Identificador estable por ticket y tipo, para que reprogramar nunca duplique.
- Cambiar la fecha, terminar, cancelar o borrar el ticket hace que en el
  siguiente recálculo sus avisos pendientes desaparezcan o se muevan.
- Hay un resumen por día, cada uno con su propio identificador
  (`orbit.summary.<aaaa-mm-dd>`), programado para los próximos 7 días a las
  08:00. Así, recalcular tras un cambio de cantidad nunca pisa el resumen que ya
  llegó hoy. Ese resumen queda en el Centro de notificaciones hasta que llega el
  del día siguiente (el anterior se retira entonces), aunque cambie la
  cantidad. Si nada lo reemplaza (por ejemplo, la cantidad bajó a 0), un resumen
  entregado con más de un día de antigüedad se retira igualmente. Como los
  resúmenes se programan 7 días adelante, si Orbit no se abre durante más de una
  semana dejan de llegar hasta que se abra de nuevo. El identificador antiguo
  `orbit.summary` (repetitivo) se elimina una vez, pendiente y entregado. Los
  avisos de
  vencimiento que ya llegaron se retiran si el ticket se cierra, se borra o le
  cambian la fecha. En concreto, un aviso de vencimiento ya entregado se retira
  cuando deja de ser cierto:
  - el ticket se terminó, canceló o borró;
  - la fecha del ticket ya no es el día que el aviso lleva guardado;
  - es un "Vence mañana" y ya llegó el día de vencimiento;
  - es un "Vence hoy" y ese día ya pasó.
- **Tope**: como mucho 60 avisos pendientes en total. El resumen siempre entra;
  el resto se ordena por fecha y se programan los más próximos.

### Al tocar un aviso de vencimiento

- Orbit se activa y trae la ventana al frente; se lanza si estaba cerrada y se
  abre una ventana si no había ninguna.
- El ticket tocado se guarda en un objeto compartido al que el delegado puede
  llegar (no en `AppActions`, que vive como estado de la app y el delegado no
  alcanza). Las ventanas lo leen al aparecer y también observan si cambia,
  porque el toque puede llegar antes o después de que exista la ventana.
- Durante el arranque, el toque queda guardado hasta que la primera ventana
  principal esté activa, y esa lo consume. "Abrir una nueva" vale solo con la
  app ya arrancada y sin ninguna ventana; eso incluye el caso en que el
  arranque termina y no apareció ninguna. Orbit no tiene el comando estándar
  de Nueva Ventana (`OrbitCommands` lo reemplaza), así que no se puede abrir
  por ahí.
- **Una sola ventana** lo consume y lo borra: la ventana principal activa. Si
  ninguna lo está (Ajustes al frente, o todas minimizadas), lo consume la
  última ventana principal que estuvo activa, que se trae al frente; si no hay
  ninguna, se abre una nueva.
- Se selecciona el proyecto del ticket y después el ticket, en ese orden. Debe
  funcionar tanto si corre antes como después de que la barra lateral
  seleccione sola el primer proyecto.
- Si se estaba en una vista guardada, se sale de ella. Es lo esperado.
- El ticket debe verse en el panel de detalle aunque los filtros activos o un
  grupo de estado colapsado lo oculten de la lista.
- Si hay una hoja o un diálogo abierto, el toque se aplica recién cuando se
  cierra. Además, el diálogo de borrado debe recordar qué ticket iba a borrar
  cuando se abrió, y no leer la selección al confirmar.
- Si el ticket ya no existe, Orbit simplemente se abre.

### Permiso

- La primera vez que hay algo para programar, Orbit pide el permiso de
  notificaciones de macOS. El pedido corre **aparte** de los recálculos: nunca
  se espera su respuesta, ni en un recálculo ni al cerrar la app.
- Hay tres estados: concedido, negado y **sin responder** (en macOS el pedido
  es un aviso que se puede ignorar).
  - Negado: Orbit no programa nada y no insiste.
  - Sin responder: Orbit no programa nada; Ajustes ofrece un botón para volver
    a pedirlo.
- Ajustes muestra el estado y, si está negado, cómo activarlo desde Ajustes del
  Sistema.

### Ajustes

Una sección "Notificaciones" en la ventana de Ajustes existente, con dos
interruptores (resumen diario, recordatorios de vencimiento), ambos encendidos
por defecto, y el estado del permiso.

## Decisiones mías (no las pidió Fran; corregibles)

- **Los recordatorios de vencimiento también llegan a las 8:00**, junto con el
  resumen: un solo momento del día.
- **Los recordatorios incluyen tickets en Backlog.** Si le pusiste fecha a
  algo, querés enterarte aunque no lo hayas pasado a Todo. El resumen, en
  cambio, no cuenta Backlog.
- **Hora fija en 8:00**, definida en un solo lugar del código. Sin selector de
  hora hasta que haga falta.
- **Textos de los avisos en español**, como los pidió Fran, aunque el resto de
  la interfaz está mayormente en inglés. La localización general ya está en el
  roadmap.
- **Con Orbit al frente los avisos se muestran igual** (por defecto macOS los
  oculta cuando la app está activa).
- **Varios vencimientos el mismo día = varios avisos**, uno por ticket,
  agrupados por macOS bajo Orbit. No se fusionan en uno solo, para que cada uno
  abra su ticket.
- **Dos interruptores en Ajustes** para poder apagar cada tipo.
- **Ticket sin código**: el código se omite del texto.
- **Tickets creados tarde**: consecuencia de no programar avisos pasados, un
  ticket creado después de las 8:00 que vence hoy no avisa, y uno que vence
  mañana solo avisa "Vence hoy".
- **Sin recuperación de avisos perdidos al abrir Orbit.** Si un aviso de las
  8:00 no llegó, Orbit no lo muestra tarde al abrirse: en ese momento ya estás
  mirando la app. Depende de lo que dé la prueba inicial (ver abajo).

## Límites conocidos

- Si se crean o cambian tickets por la API con Orbit cerrado, los avisos no se
  enteran hasta que Orbit se abre e importa.
- Con más de 60 avisos pendientes, los más lejanos no quedan programados hasta
  un recálculo posterior, que solo ocurre con Orbit abierto.
- Con Orbit cerrado, un aviso entregado que dejó de ser cierto (por ejemplo el
  "Vence mañana" de ayer) sigue en el Centro de Notificaciones hasta que Orbit
  se abre.
- Con Orbit cerrado y la Mac dormida varios días, al despertar pueden llegar
  avisos atrasados cuyo "hoy" o "mañana" ya no es literal. La fecha en el
  texto lo aclara.
- Un cambio de zona horaria puede correr un día el vencimiento de un ticket,
  porque la fecha se guarda como instante. El aviso sigue coincidiendo con lo
  que Orbit muestra.
- El diseño supone CloudKit apagado. `ContainerFactory` lo enciende solo si
  aparece el entitlement de iCloud; si eso pasa, los datos pueden cambiar con
  Orbit cerrado y este diseño hay que revisarlo.

## A verificar primero

El primer paso del plan es una prueba mínima, antes de construir el resto. Si
algo falla, se vuelve a este documento.

1. **Permiso con la app instalada por `scripts/install.sh`** (firma local,
   fuera de la App Store): que macOS lo conceda y muestre avisos, y que el
   permiso sobreviva a una reinstalación, ya que el script borra y vuelve a
   copiar la app.
   - **Pedido de permiso ignorado**: qué estado queda, y si volver a pedirlo
     desde el botón de Ajustes muestra el pedido otra vez. Si no lo muestra,
     el botón abre Ajustes del Sistema, igual que en el estado negado.
   - **Tocar un aviso con Orbit totalmente cerrado**: que el toque llegue al
     delegado y que aparezca una ventana con el ticket en el detalle. Repetir
     habiendo cerrado Orbit sin ninguna ventana abierta. Probarlo con el build Release de `scripts/install.sh`, y
     también que un aviso se muestre con Orbit al frente.
   - **Resumen repetitivo**: que el de hoy reemplace al de ayer en el Centro de
     Notificaciones. Si se apilan, con Orbit cerrado varios días quedarían
     varios resúmenes y hay que resolverlo.
2. **Mac dormida a las 8:00**, probado dos veces: con Orbit cerrado y con
   Orbit abierto durante el sueño. Criterio de aceptación: al despertarla más
   tarde, los avisos de ese día aparecen en ambos casos.
   - Probar también un sueño de más de un día (una medianoche y dos 8:00, con
     Orbit cerrado) y anotar qué aparece al despertar. Si no aparecen, este diseño no cumple
   y hay que decidir una recuperación antes de seguir.
3. **Mac apagada o sin sesión a las 8:00.** Anotar qué pasa. Si no llegan, se
   documenta como límite conocido.
4. **Tope de avisos pendientes en macOS**: si descarta pedidos más allá de
   cierto número, ajustar el tope de 60.
5. **Qué copia se abre al tocar** cuando conviven un build de Xcode,
   `/Applications/Orbit.app` y la copia que `scripts/install.sh` deja en
   `/tmp/orbit-release/`.
   - **Ida y vuelta**: programar un aviso de una vez y el repetitivo, leerlos
     de vuelta y confirmar que la comparación los da por idénticos.
   - **Retirar un entregado y cargar un pendiente con el mismo identificador**
     en una misma pasada: confirmar que el pendiente sobrevive. Si no, el
     identificador del aviso de vencimiento incluye el día.
6. **Toque sin ninguna ventana abierta, con todas minimizadas y con Ajustes al
   frente**: si macOS crea o restaura una ventana, o hay que hacerlo a mano (hoy no hay delegado de app y `openWindow` solo existe
   dentro de vistas y comandos).
7. **Seleccionar un ticket que la lista no muestra**: si la lista escribe
   `nil` de vuelta en la selección y cierra el detalle. Si pasa, al tocar se
   limpian los filtros o se expande el grupo.

## Tests

- Planificador: conteo por estado, N = 0, singular/plural, día anterior y día
  de vencimiento, avisos en el pasado, fechas con hora distinta de 00:00,
  tickets Done/Cancelled/borrados/sin proyecto, cambio de fecha,
  identificadores estables, tope de 60, y un cambio de horario de verano.
- Planificador, avisos entregados: cada caso de "deja de ser cierto" y sus
  contrarios (un "Vence hoy" de hoy con el ticket vivo se queda).
- Programador, con un centro falso: aplica diferencias sin duplicar; dos
  recálculos superpuestos terminan en el plan más nuevo; un pendiente idéntico
  no se vuelve a cargar; un pendiente con momento pasado no se quita por no
  estar en la lista; el resumen se quita siempre que no esté en la lista;
  apagar un interruptor quita pendientes y entregados de ese tipo; un centro
  que descarta un pedido no traba el recálculo siguiente; retira los entregados
  que el Planificador marca; sin permiso no agrega nada pero quita los
  pendientes que ya no corresponden; con el interruptor apagado no programa; un pedido de permiso sin responder no traba los recálculos.
- **Aislamiento**: la dependencia del centro de notificaciones no tiene valor
  real por defecto (es nula o no hace nada). El centro real se inyecta solo en
  el punto de entrada de la app, y **no bajo tests**: ese punto de entrada
  también corre cuando la app es host de tests, con una base vacía, y un
  recálculo ahí borraría los avisos reales. Bajo `isRunningUnderTests` no se
  inyecta el centro real, no se registra ningún disparador (activación, cambio
  de día, despertar, cierre), ni el delegado, ni se pide permiso. Un test
  comprueba que bajo tests el programador de la app tiene el centro nulo.

## Queda a criterio de quien lo construya

- Nombres y ubicación de los archivos (siguiendo `Services/`).
- Si el disparo vive dentro de `InboxSync` o en un servicio hermano, siempre
  que se respete el aislamiento de tests.
- Formato exacto de los identificadores y del texto secundario del aviso.
- El mecanismo concreto para asignar el delegado en el arranque y para esperar
  el recálculo al cerrar, dentro de las reglas de arriba.
