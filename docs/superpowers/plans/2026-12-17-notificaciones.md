# Notificaciones en Orbit — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Orbit avisa todos los días a las 8:00 cuántos tickets hay por hacer, y recuerda cada vencimiento el día anterior y el mismo día; tocar un recordatorio abre ese ticket.

**Architecture:** Un Planificador puro decide qué avisos deben existir; un Programador aplica las diferencias contra el centro de notificaciones de macOS detrás de un protocolo; un Coordinador dispara los recálculos y un delegado atiende los toques. Los avisos quedan programados en macOS, así que salen con Orbit cerrado.

**Tech Stack:** Swift, SwiftUI, SwiftData, `UserNotifications`, AppKit (solo macOS), Swift Testing. Sin dependencias de terceros.

**Spec:** `docs/superpowers/specs/2026-12-17-notificaciones-design.md`. Leerla entera antes de empezar: este plan decide nombres, archivos y tests, la spec decide el comportamiento.

## Global Constraints

- Hora de los avisos: **8:00** local, definida una sola vez (`NotificationPlanner.hour = 8`, `minute = 0`).
- Tope de avisos pendientes: **60** (`NotificationPlanner.maxPending`). El resumen siempre entra.
- "Por hacer" = estado `.todo` o `.inProgress`. Los recordatorios cubren todo estado salvo `.done` y `.cancelled`.
- Toda comparación de fechas es **por día calendario local**, nunca por instante.
- Textos de los avisos en español, exactos:
  - Resumen: título `Orbit`, cuerpo `Tenés 1 ticket por hacer` / `Tenés N tickets por hacer`.
  - Vencimiento: título `Vence mañana` / `Vence hoy`, cuerpo `<código> · <título> · <fecha>`; sin código, se omite junto con su separador; título vacío → `Sin título`.
- Identificadores: `orbit.summary`, `orbit.due.<uuid>.tomorrow`, `orbit.due.<uuid>.today`. Todo lo que empieza con `orbit.` es de Orbit; nada más se toca.
- Todo lo que use AppKit va detrás de `#if os(macOS)`.
- Bajo `InboxImporter.isRunningUnderTests` nunca se usa el centro de notificaciones real ni se registra ningún disparador o delegado.
- Archivos nuevos en `Orbit/` se suman solos al target (el proyecto usa grupos sincronizados); no editar `project.pbxproj`.
- Tests con Swift Testing (`import Testing`, `#expect`). Comando base:
  `xcodebuild test -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests/<Suite> 2>&1 | tail -25`
- Cero dependencias de terceros.

## Review Focus

Condiciones que la spec implica y que más probablemente muerdan. Cada una tiene su test en la tarea indicada.

1. **Fecha cargada desde el selector con hora tardía** (p. ej. 23:30): debe contar como ese día local, no el siguiente. → Tarea 2.
2. **Ticket sin código o sin título**: el cuerpo del aviso no debe quedar con separadores sueltos ni vacío. → Tarea 2.
3. **Más de 59 vencimientos futuros**: se programan los 59 más próximos y el resumen sigue estando. → Tarea 2.
4. **Ticket reabierto** (Done → Todo) con vencimiento futuro: sus avisos vuelven a aparecer. → Tarea 4.
5. **Toque sobre un aviso cuyo ticket ya fue borrado**: Orbit se abre, no cambia la selección y no se cae. → Tarea 7.

---

## Estructura de archivos

| Archivo | Responsabilidad |
|---|---|
| `Orbit/Services/Notifications/NotificationPlan.swift` | Tipos de valor: `DayStamp`, `IssueFacts`, `NoticeKind`, `FireTime`, `PlannedNotice`, `StoredNotice`, `NotificationToggles` |
| `Orbit/Services/Notifications/NotificationPlanner.swift` | Reglas puras: `plan`, `isStillTrue`, `hasPassed` |
| `Orbit/Services/Notifications/NotificationCenterClient.swift` | Protocolo del centro + `SystemNotificationCenter` (adaptador real) |
| `Orbit/Services/Notifications/NotificationScheduler.swift` | Aplica diferencias, serializa, confirma |
| `Orbit/Services/Notifications/NotificationCoordinator.swift` | Disparadores, permiso, cierre, lectura de datos |
| `Orbit/Services/Notifications/NotificationTapHandler.swift` | Delegado del centro + `PendingNotificationTap` |
| `Orbit/App/OrbitAppDelegate.swift` | Registro temprano del delegado y espera al cerrar |
| `Orbit/Views/Settings/NotificationSettingsView.swift` | Sección de Ajustes |
| `OrbitTests/NotificationPlannerTests.swift`, `NotificationSchedulerTests.swift`, `NotificationWiringTests.swift`, `FakeNotificationCenter.swift` | Tests |

Se modifican: `Orbit/OrbitApp.swift`, `Orbit/Views/RootSplitView.swift`, `Orbit/ViewModels/Selection.swift`, `Orbit/Views/Content/IssueListView.swift`, `Orbit/App/OrbitCommands.swift`, `README.md`.

---

### Task 0: Rama de trabajo

- [ ] **Step 1:** `git switch -c feature/notifications` desde `main`.
- [ ] **Step 2:** Commitear la spec y este plan: `git add docs/superpowers && git commit -m "Add notifications design and plan"`.

---

### Task 1: Prueba inicial (descartable)

Responde la sección "A verificar primero" de la spec antes de construir. El código de esta tarea **no se conserva**.

**Files:**
- Create: `docs/superpowers/specs/2026-12-17-notificaciones-spike.md` (resultados; se conserva)
- Temporal, en rama `spike/notifications`: un comando de menú de depuración en `Orbit/App/OrbitCommands.swift`

- [ ] **Step 1:** Crear `spike/notifications` desde `feature/notifications`.
- [ ] **Step 2:** Agregar un menú "Debug" con acciones que, usando `UNUserNotificationCenter` directo: pidan permiso; programen un aviso de una vez a +1 min con `userInfo` de tipos simples; programen uno repetitivo por hora/minuto; lean y logueen pendientes y entregados; retiren un entregado y agreguen un pendiente con el mismo identificador en la misma pasada. Asignar un delegado mínimo en `applicationWillFinishLaunching` que loguee `didReceive`.
- [ ] **Step 3:** Instalar con `bash scripts/install.sh` y recorrer, **con Fran**, cada punto de "A verificar primero" (1 a 7 con sus sub-puntos). Anotar en el archivo de resultados, por punto: qué se hizo, qué pasó, y la decisión que deriva.
- [ ] **Step 4:** Clasificar resultados:
  - **Bloquean** (si fallan, volver a la spec antes de seguir): permiso con el build instalado; toque con Orbit cerrado llega al delegado y aparece ventana; ida y vuelta da idénticos; Mac dormida a las 8:00 en el mismo día.
  - **No bloquean** (se anotan cuando se puedan observar): Mac apagada; sueño de varios días.
  - **Deciden una variante** ya prevista: punto 4 (ajustar `maxPending`), punto 6 (cómo abrir ventana, Tarea 7), punto 7 (limpiar filtros al tocar, Tarea 7), pedido de permiso ignorado (botón de Ajustes, Tarea 8), mismo identificador entregado+pendiente (incluir el día en el identificador, Tarea 2).
- [ ] **Step 5:** Volver a `feature/notifications`, traer solo el archivo de resultados, commitear (`Record notifications spike results`) y borrar la rama `spike/notifications`.

---

### Task 2: Planificador — qué avisos deben existir

**Files:**
- Create: `Orbit/Services/Notifications/NotificationPlan.swift`, `Orbit/Services/Notifications/NotificationPlanner.swift`
- Test: `OrbitTests/NotificationPlannerTests.swift`

**Interfaces — Produces:**

```swift
struct DayStamp: Hashable, Comparable, Sendable {
    let year: Int, month: Int, day: Int
    init(year: Int, month: Int, day: Int)
    init(_ date: Date, calendar: Calendar)      // día local de ese instante
    init?(string: String)                        // "2026-12-19"
    var string: String
    func adding(days: Int, calendar: Calendar) -> DayStamp
}
struct IssueFacts: Equatable, Sendable {
    let id: UUID; let code: String; let title: String
    let status: IssueStatus; let dueDay: DayStamp?
}
enum NoticeKind: String, Sendable { case summary, dueTomorrow, dueToday }
enum FireTime: Equatable, Sendable {
    case daily(hour: Int, minute: Int)
    case once(DayStamp, hour: Int, minute: Int)
}
struct NotificationToggles: Equatable, Sendable { var summary: Bool; var due: Bool }
struct PlannedNotice: Equatable, Sendable {
    let id: String; let kind: NoticeKind
    let title: String; let body: String; let fire: FireTime
    let issueID: UUID?; let dueDay: DayStamp?; let count: Int?
    var fingerprint: String   // "\(title)|\(body)|" + "daily-08:00" o "2026-12-19T08:00"
    var stored: StoredNotice
}
struct StoredNotice: Equatable, Sendable {
    let id: String; let kind: NoticeKind
    let issueID: UUID?; let dueDay: DayStamp?; let count: Int?
    let fireDay: DayStamp?     // nil en el resumen
    let fingerprint: String
    init?(id: String, userInfo: [AnyHashable: Any])
    var userInfo: [String: String]   // claves orbit.kind, orbit.issue, orbit.dueDay, orbit.count, orbit.fireDay, orbit.fingerprint
}
enum NotificationPlanner {
    static let hour = 8, minute = 0, maxPending = 60
    static func plan(issues: [IssueFacts], now: Date, calendar: Calendar,
                     toggles: NotificationToggles) -> [PlannedNotice]
}
```

- [ ] **Step 1: Tests que fallan.** En `NotificationPlannerTests`, con un calendario gregoriano fijo en `America/Argentina/Buenos_Aires` y un helper `at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date`:

| Test | Afirma |
|---|---|
| `summaryCountsTodoAndInProgressOnly` | 1 backlog, 2 todo, 1 inProgress, 1 done, 1 cancelled → resumen con `count == 3`, cuerpo `Tenés 3 tickets por hacer`, `fire == .daily(hour: 8, minute: 0)`, id `orbit.summary` |
| `summarySingular` | 1 todo → cuerpo `Tenés 1 ticket por hacer` |
| `noSummaryWhenZero` | solo backlog/done → ningún aviso de tipo `.summary` |
| `summaryOffByToggle` | `toggles.summary == false` → sin resumen, recordatorios intactos |
| `dueProducesTomorrowAndToday` | ticket que vence el 19, `now` = 17 a las 10:00 → `.once(18, 8:00)` con título `Vence mañana` y `.once(19, 8:00)` con `Vence hoy`; ids `orbit.due.<uuid>.tomorrow` / `.today`; ambos con `dueDay == 19` |
| `dueIncludesBacklog` | ticket en backlog con fecha → recibe recordatorios |
| `dueSkipsDoneAndCancelled` | esos estados → ningún recordatorio |
| `dueOffByToggle` | `toggles.due == false` → ninguno |
| `pastMomentsAreNotPlanned` | vence el 19, `now` = 18 a las 8:01 → solo `Vence hoy`; `now` = 19 a las 8:00 exactas → ninguno |
| `dueBodyFormat` | código `ORB-3`, título `Arreglar login`, vence sábado 2026-12-19 → cuerpo `ORB-3 · Arreglar login · ` + fecha formateada con `Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "es"))` |
| `dueBodyWithoutCodeOrTitle` *(Review Focus 2)* | código `""` → cuerpo empieza con el título, sin ` · ` inicial; título `""` → usa `Sin título` |
| `lateEveningDueDateStaysOnItsDay` *(Review Focus 1)* | `DayStamp(at(2026,12,19,23,30), calendar:)` == 19 de diciembre |
| `capKeepsSummaryAndNearest` *(Review Focus 3)* | 40 tickets todo con vencimientos futuros distintos (80 recordatorios) → 60 avisos, uno es el resumen, y los 59 restantes son los de `fire` más temprano |
| `fireComponentsSurviveDST` | calendario `America/New_York`, vencimiento el día del cambio de hora de marzo → `fire` sigue siendo `.once(ese día, hour: 8, minute: 0)` |
| `fingerprintChangesWithTextOrMoment` | mismo ticket con otro título, o con otra fecha → `fingerprint` distinto; sin cambios → igual |
| `storedRoundTrip` | `StoredNotice(id: n.id, userInfo: n.stored.userInfo) == n.stored` para un resumen y un recordatorio |

- [ ] **Step 2:** Correr `-only-testing:OrbitTests/NotificationPlannerTests`. Esperado: no compila (tipos inexistentes).
- [ ] **Step 3:** Implementar los tipos de `NotificationPlan.swift` y `NotificationPlanner.plan`. Orden de salida: resumen primero, luego recordatorios por `fire` ascendente y, a igual momento, por `id`. Si el resultado de la Tarea 1 obligó a incluir el día en el identificador, usar `orbit.due.<uuid>.<tipo>.<día>` y ajustar el test.
- [ ] **Step 4:** Correr la suite. Esperado: PASS.
- [ ] **Step 5:** Commit: `Add notification planner`.

---

### Task 3: Planificador — avisos que dejaron de ser ciertos

**Files:**
- Modify: `Orbit/Services/Notifications/NotificationPlanner.swift`
- Test: `OrbitTests/NotificationPlannerTests.swift`

**Interfaces — Consumes:** tipos de la Tarea 2. **Produces:**

```swift
extension NotificationPlanner {
    /// ¿Lo que dice este aviso (pendiente o entregado) sigue siendo cierto ahora?
    static func isStillTrue(_ notice: StoredNotice, issues: [IssueFacts], now: Date,
                            calendar: Calendar, toggles: NotificationToggles) -> Bool
    /// ¿Ya pasó su momento? Siempre false para el resumen.
    static func hasPassed(_ notice: StoredNotice, now: Date, calendar: Calendar) -> Bool
}
```

- [ ] **Step 1: Tests que fallan** (cada uno con su contrario):

| Test | Afirma |
|---|---|
| `summaryTrueOnlyWhileCountMatches` | resumen guardado con `count 3`: cierto si hoy hay 3 por hacer; falso con 2; falso con 0 |
| `toggleOffMakesItsKindFalse` | con `toggles.summary == false` el resumen es falso; con `toggles.due == false` cualquier recordatorio es falso |
| `dueFalseWhenIssueGoneDoneOrCancelled` | ticket ausente, `.done` o `.cancelled` → falso; `.todo` y `.backlog` → cierto |
| `dueFalseWhenDateMovedOrCleared` | `dueDay` guardado 19 y el ticket ahora vence el 22, o no tiene fecha → falso |
| `tomorrowFalseOnceDueDayArrives` | `Vence mañana` para el 19: cierto el 18 a cualquier hora; falso el 19 a las 00:00 |
| `todayFalseOnceDayIsOver` | `Vence hoy` para el 19: cierto el 19 a las 23:59; falso el 20 a las 00:00 |
| `hasPassedUsesFireDayAtEight` | `fireDay` 18: falso el 18 a las 7:59; cierto el 18 a las 8:00; el resumen siempre falso |

- [ ] **Step 2:** Correr la suite. Esperado: FAIL (funciones inexistentes).
- [ ] **Step 3:** Implementar ambas funciones.
- [ ] **Step 4:** Correr la suite. Esperado: PASS.
- [ ] **Step 5:** Commit: `Add truth rules for stored notices`.

---

### Task 4: Programador — aplicar diferencias

**Files:**
- Create: `Orbit/Services/Notifications/NotificationCenterClient.swift` (solo el protocolo en esta tarea), `Orbit/Services/Notifications/NotificationScheduler.swift`
- Test: `OrbitTests/FakeNotificationCenter.swift`, `OrbitTests/NotificationSchedulerTests.swift`

**Interfaces — Consumes:** Tareas 2 y 3. **Produces:**

```swift
enum NotificationAuthorization: Sendable { case authorized, denied, notDetermined }

protocol NotificationCenterClient: Sendable {
    func authorization() async -> NotificationAuthorization
    func requestAuthorization() async -> Bool
    func pending() async -> [StoredNotice]      // solo ids "orbit."
    func delivered() async -> [StoredNotice]    // solo ids "orbit."
    func add(_ notice: PlannedNotice) async throws
    func removePending(ids: [String]) async
    func removeDelivered(ids: [String]) async
}

struct NotificationInput: Sendable { let issues: [IssueFacts]; let toggles: NotificationToggles }

@MainActor final class NotificationScheduler {
    init(center: (any NotificationCenterClient)?,
         input: @escaping @MainActor () -> NotificationInput?,
         now: @escaping @Sendable () -> Date = { .now },
         calendar: Calendar = .current)
    var hasCenter: Bool { get }
    /// Pide un recálculo. Si hay uno corriendo, se encola uno solo y gana el más nuevo.
    func requestRecalculation()
    /// Pide un recálculo y espera a que no quede ninguno corriendo ni encolado.
    func recalculateAndWait() async
}
```

`FakeNotificationCenter` (actor, en tests): guarda pendientes y entregados; propiedades configurables `auth`, `dropAddsFor: Set<String>`, `addDelay: Duration?`, `hangAuthorizationRequest: Bool` (si es `true`, `requestAuthorization` no retorna nunca); contadores `addedIDs: [String]`, `removedPendingIDs`, `removedDeliveredIDs`, `authorizationRequests`.

**Algoritmo de una pasada** (lo que firma y tests no determinan):

1. Sin `center` o sin `input()` → no hacer nada.
2. `plan` = si `authorization() == .authorized`, `NotificationPlanner.plan(...)`; si no, `[]`.
3. Leer `pending()` y `delivered()`.
4. Para cada pendiente cuyo id **no** está en `plan`: si es `.summary` → quitar. Si `hasPassed` → quitar solo si `!isStillTrue`. En otro caso → quitar. Aplicar primero las bajas de los `hasPassed`.
5. Para cada aviso de `plan`: si hay un pendiente con el mismo id **y** la misma `fingerprint` → no tocar. Si no → `add` (agregar con el mismo id reemplaza; nunca quitar y volver a agregar el mismo id en una pasada). Un `add` que falla se loguea y sigue.
6. Quitar los entregados con `!isStillTrue`.
7. Confirmar: **una** relectura de `pending()`. Si sus ids+huellas no cubren el `plan` (salvo avisos cuyo momento pasó durante la pasada), loguear con `Logger(subsystem: "com.fran.Orbit", category: "Notifications")` y terminar igual.

El pedido de permiso **no** forma parte de la pasada (Tarea 6).

- [ ] **Step 1: Tests que fallan** (`NotificationSchedulerTests`, todos con `FakeNotificationCenter` e `input` controlado por el test):

| Test | Afirma |
|---|---|
| `firstRunAddsThePlan` | centro vacío → pendientes == plan |
| `identicalPendingIsNotReAdded` | segunda pasada sin cambios → `addedIDs` no crece |
| `changedTitleReplacesWithoutRemoving` | cambia el título del ticket → un `add` con el mismo id, y ese id **no** aparece en `removedPendingIDs` |
| `doneIssueLosesItsPendingNotices` | ticket pasa a `.done` → sus dos ids quitados |
| `reopenedIssueGetsNoticesBack` *(Review Focus 4)* | después del anterior, vuelve a `.todo` con vencimiento futuro → sus avisos se agregan otra vez |
| `pastPendingStillTrueIsKept` | pendiente `Vence hoy` de hoy 8:00, `now` = hoy 9:00, ticket vivo → no se quita |
| `pastPendingNoLongerTrueIsRemoved` | igual, pero el ticket está `.done` → se quita |
| `summaryRemovedWheneverNotInPlan` | resumen pendiente, hoy 0 por hacer, `now` = 10:00 → se quita |
| `toggleOffRemovesPendingAndDelivered` | `toggles.due = false` → se quitan todos los `orbit.due.*` pendientes y entregados |
| `unauthorizedAddsNothingButStillRemoves` | `auth = .denied`, hay un pendiente de un ticket ya `.done` → `addedIDs` vacío y ese pendiente quitado |
| `deliveredNoLongerTrueIsWithdrawn` | entregado `Vence mañana` cuyo día ya llegó → en `removedDeliveredIDs`; un entregado `Vence hoy` de hoy con ticket vivo → no |
| `staleDeliveredSummaryIsWithdrawn` | entregado con `count 3`, hoy hay 2 → retirado |
| `overlappingRequestsEndOnNewestPlan` | `addDelay` de 50 ms; `requestRecalculation()`, cambiar el input, `requestRecalculation()`, `await recalculateAndWait()` → pendientes == plan del input nuevo |
| `droppedAddDoesNotBlockNextRun` | `dropAddsFor` un id → la pasada termina; una pasada siguiente también termina y vuelve a intentar ese `add` |
| `noCenterIsANoOp` | `center: nil` → `recalculateAndWait()` retorna y `hasCenter == false` |

- [ ] **Step 2:** Correr `-only-testing:OrbitTests/NotificationSchedulerTests`. Esperado: no compila.
- [ ] **Step 3:** Implementar protocolo, `FakeNotificationCenter` y `NotificationScheduler` según el algoritmo. Serialización con dos banderas (`isRunning`, `rerunRequested`) en el actor principal.
- [ ] **Step 4:** Correr la suite. Esperado: PASS.
- [ ] **Step 5:** Commit: `Add notification scheduler with diffing`.

---

### Task 5: Centro real y lectura de datos

**Files:**
- Modify: `Orbit/Services/Notifications/NotificationCenterClient.swift`
- Create: `Orbit/Services/Notifications/NotificationCoordinator.swift` (solo `IssueFacts.collect` en esta tarea)
- Test: `OrbitTests/NotificationWiringTests.swift`

**Interfaces — Produces:**

```swift
#if os(macOS)
struct SystemNotificationCenter: NotificationCenterClient { init() }   // envuelve UNUserNotificationCenter.current()
#endif

extension IssueFacts {
    /// Solo tickets que la interfaz puede mostrar: workspace → proyecto → ticket, todos vivos.
    @MainActor static func collect(from context: ModelContext, calendar: Calendar) -> [IssueFacts]
}
```

`SystemNotificationCenter`:
- `add`: `UNMutableNotificationContent` con `title`, `body`, `sound = .default`, `userInfo = notice.stored.userInfo`, `threadIdentifier = "orbit"`. Disparador `UNCalendarNotificationTrigger`: `.daily` → componentes hora+minuto, `repeats: true`; `.once` → año/mes/día/hora/minuto **sin zona horaria**, `repeats: false`.
- `pending` / `delivered`: filtrar ids con prefijo `orbit.` y convertir con `StoredNotice(id:userInfo:)`; descartar los que no convierten.
- `authorization`: `.authorized` y `.provisional` → `.authorized`; `.denied` → `.denied`; resto → `.notDetermined`.
- `requestAuthorization`: opciones `[.alert, .sound]`.

- [ ] **Step 1: Tests que fallan** (`NotificationWiringTests`, con un contenedor en memoria armado como en `InboxImporterTests`):

| Test | Afirma |
|---|---|
| `collectWalksWorkspaceProjectIssue` | 1 workspace, 1 proyecto, 2 tickets → 2 `IssueFacts` con `code`, `title`, `status` correctos |
| `collectSkipsIssuesWithoutProject` | un `Issue` insertado sin proyecto → no aparece |
| `collectUsesLocalDayOfDueDate` | `dueDate` = 19 de diciembre 23:30 locales → `dueDay` 19 |
| `collectSeesUnsavedChanges` | cambiar `status` sin `save()` → el cambio se refleja |

- [ ] **Step 2:** Correr la suite. Esperado: FAIL.
- [ ] **Step 3:** Implementar `IssueFacts.collect` y `SystemNotificationCenter`. El adaptador real no tiene test automático: lo cubre la Tarea 9.
- [ ] **Step 4:** Correr la suite. Esperado: PASS. Compilar la app: `xcodebuild build -scheme Orbit -destination 'platform=macOS' 2>&1 | tail -5` → `BUILD SUCCEEDED`.
- [ ] **Step 5:** Commit: `Add system notification center adapter and issue collection`.

---

### Task 6: Coordinador — disparadores, permiso y cierre

**Files:**
- Modify: `Orbit/Services/Notifications/NotificationCoordinator.swift`, `Orbit/OrbitApp.swift`, `Orbit/Views/RootSplitView.swift`
- Create: `Orbit/App/OrbitAppDelegate.swift`
- Test: `OrbitTests/NotificationWiringTests.swift`

**Interfaces — Consumes:** `NotificationScheduler`, `SystemNotificationCenter`, `IssueFacts.collect`. **Produces:**

```swift
enum NotificationPrefs {
    static let summaryKey = "notifications.summaryEnabled"   // default true
    static let dueKey = "notifications.dueEnabled"           // default true
    static func toggles(_ defaults: UserDefaults = .standard) -> NotificationToggles
}

@MainActor @Observable final class NotificationCoordinator {
    static let shared: NotificationCoordinator   // centro real, o nil bajo tests
    init(center: (any NotificationCenterClient)?, defaults: UserDefaults = .standard)
    private(set) var authorization: NotificationAuthorization
    var isActive: Bool { get }                    // false si no hay centro
    func start(context: ModelContext)             // idempotente; no-op sin centro
    func settingsChanged()                        // interruptores de Ajustes
    func requestPermission()                      // nunca se espera
    func refreshAuthorization() async
    func finalRecalculation(timeout: Duration = .seconds(2)) async
}

#if os(macOS)
final class OrbitAppDelegate: NSObject, NSApplicationDelegate
#endif
```

Comportamiento:
- `shared` se crea con `InboxImporter.isRunningUnderTests ? nil : SystemNotificationCenter()`.
- `start(context:)` guarda el contexto (el mismo de la interfaz), registra los disparadores una sola vez y pide un recálculo. Sin centro, retorna sin registrar nada.
- Disparadores → `requestRecalculation()`: `ModelContext.didSave` con retardo de 1 s (agrupando); `NSApplication.didBecomeActiveNotification` y `didResignActiveNotification`; `.NSCalendarDayChanged`; `NSWorkspace.didWakeNotification` en **`NSWorkspace.shared.notificationCenter`**; `settingsChanged()`.
- Permiso: tras cada recálculo, si `authorization == .notDetermined`, hay algo que se programaría y todavía no se pidió en esta ejecución → `requestPermission()`. Este lanza un `Task` suelto que llama a `requestAuthorization()`, luego `refreshAuthorization()` y `requestRecalculation()`. Nada espera ese `Task`.
- `finalRecalculation`: `try context.save()`; si falla, loguear y retornar sin recalcular. Si no, correr `recalculateAndWait()` contra el `timeout` y retornar lo que ocurra primero.
- `OrbitAppDelegate.applicationShouldTerminate`: si `!NotificationCoordinator.shared.isActive` → `.terminateNow`. Si no, lanzar un `Task` que espera `finalRecalculation()` y llama `NSApp.reply(toApplicationShouldTerminate: true)`; devolver `.terminateLater`. No bloquear el hilo principal.
- `OrbitApp`: `@NSApplicationDelegateAdaptor(OrbitAppDelegate.self)` detrás de `#if os(macOS)`.
- `RootSplitView`: en el `.task` existente, después de `InboxSync.shared.startFromUI(context:)`, llamar `NotificationCoordinator.shared.start(context: modelContext)`.

- [ ] **Step 1: Tests que fallan** (`NotificationWiringTests`):

| Test | Afirma |
|---|---|
| `sharedCoordinatorHasNoCenterUnderTests` | `NotificationCoordinator.shared.isActive == false` |
| `startWithoutCenterRegistersNothing` | coordinador con `center: nil`, `start(context:)`, guardar un cambio, esperar 1,2 s → no se cae y `isActive == false` |
| `togglesDefaultToTrue` | `NotificationPrefs.toggles(UserDefaults(suiteName: único)!)` == `(summary: true, due: true)` |
| `saveTriggersRecalculation` | coordinador con `FakeNotificationCenter` autorizado y un ticket `.todo` → tras `start` y esperar, hay un `orbit.summary` pendiente; marcar el ticket `.done`, `save()`, esperar 1,5 s → ya no está |
| `settingsChangedRecalculates` | apagar `summaryKey` en los defaults del test y llamar `settingsChanged()` → el resumen pendiente se quita |
| `undeterminedPermissionIsRequestedOnceAndNotAwaited` | fake con `auth = .notDetermined` cuyo `requestAuthorization` nunca retorna → `finalRecalculation()` retorna en menos de 2,5 s y `authorizationRequests == 1` tras dos recálculos |
| `finalRecalculationSavesFirst` | cambio sin guardar (ticket a `.done`) → tras `finalRecalculation()`, `context.hasChanges == false` y los avisos del ticket no están |
| `finalRecalculationRespectsTimeout` | fake con `addDelay` de 5 s y `timeout: .milliseconds(200)` → retorna en menos de 1 s |

- [ ] **Step 2:** Correr la suite. Esperado: FAIL.
- [ ] **Step 3:** Implementar coordinador, delegado de app y el cableado en `OrbitApp` y `RootSplitView`.
- [ ] **Step 4:** Correr `-only-testing:OrbitTests`. Esperado: PASS en todo, incluidas las suites existentes (`InboxImporterTests`, `StructureOrdersTests`).
- [ ] **Step 5:** Commit: `Wire notification coordinator, triggers and quit flush`.

---

### Task 7: Tocar un aviso abre el ticket

**Files:**
- Create: `Orbit/Services/Notifications/NotificationTapHandler.swift`
- Modify: `Orbit/ViewModels/Selection.swift`, `Orbit/Views/RootSplitView.swift`, `Orbit/Views/Content/IssueListView.swift`, `Orbit/App/OrbitAppDelegate.swift`, `Orbit/App/OrbitCommands.swift`, `Orbit/OrbitApp.swift`
- Test: `OrbitTests/NotificationWiringTests.swift`

**Interfaces — Produces:**

```swift
@MainActor @Observable final class PendingNotificationTap {
    static let shared: PendingNotificationTap
    private(set) var issueID: UUID?
    func set(_ id: UUID)
    func consume() -> UUID?          // devuelve y limpia; la segunda llamada da nil
}

#if os(macOS)
final class NotificationTapHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared: NotificationTapHandler
    /// Extrae el ticket del userInfo. nil para el resumen o datos inválidos.
    nonisolated static func issueID(from userInfo: [AnyHashable: Any]) -> UUID?
}
#endif

extension Selection {
    /// Proyecto primero, después el ticket. Sale de la vista guardada si había una.
    func reveal(_ issue: Issue)
}

/// El ticket vivo con ese id, o nil si no existe o fue borrado.
@MainActor func resolveTappedIssue(_ id: UUID, in context: ModelContext) -> Issue?
```

Comportamiento:
- `NotificationTapHandler`: métodos del delegado `nonisolated`, variante con completion handler. `willPresent` → `[.banner, .list, .sound]`. `didReceive` → extraer el `UUID` (valor simple), pasar al actor principal, `PendingNotificationTap.shared.set(id)` si hay, `NSApp.activate()`, y llamar al completion.
- `OrbitAppDelegate.applicationWillFinishLaunching`: si no es bajo tests, `UNUserNotificationCenter.current().delegate = NotificationTapHandler.shared`.
- `RootSplitView` consume el toque: observa `PendingNotificationTap.shared.issueID` y también lo revisa al aparecer. Consume **solo** si la ventana está activa (`@Environment(\.appearsActive)`) y su `NSWindow` no tiene hoja adjunta (`attachedSheet == nil`). Reintenta al volverse activa y en `NSWindow.didEndSheetNotification`. Al consumir: buscar el `Issue` por `id` en el contexto; si existe y está vivo, `selection.reveal(issue)`; si no, nada.
- Durante el arranque el toque queda guardado y lo consume la primera ventana que se vuelve activa; la regla siguiente **no corre** hasta que `applicationDidFinishLaunching` haya ocurrido (si el toque llegó antes, el plazo se cuenta desde ahí).
- Si nadie consume (sin ventana activa): 0,5 s después del toque, si `issueID` sigue puesto, traer al frente la primera ventana de `NSApp.orderedWindows` que pueda ser principal y no sea la de Ajustes (`deminiaturize` + `makeKeyAndOrderFront`); si no hay ninguna, abrir una. Para abrirla: `WindowGroup(id: "main")` en `OrbitApp`, y `OrbitCommands` guarda `@Environment(\.openWindow)` en un punto de acceso compartido. **Si la Tarea 1 mostró que macOS ya crea o restaura la ventana solo, omitir la apertura manual y dejar solo el traer al frente.**
- `IssueListView`: el diálogo de borrado recuerda el ticket al abrirse (`@State private var issuePendingDelete: Issue?`), y tanto el título del diálogo como `deleteSelected()` usan ese valor en vez de leer `selection.selectedIssue` al confirmar.
- **Si la Tarea 1 mostró que la lista escribe `nil` en la selección cuando el ticket no está visible:** al consumir el toque, limpiar los filtros de `FilterState` antes de `reveal`, y expandir el grupo de estado del ticket (mover `collapsedGroups` a un lugar que `RootSplitView` pueda alcanzar).

- [ ] **Step 1: Tests que fallan** (`NotificationWiringTests`):

| Test | Afirma |
|---|---|
| `revealSelectsProjectThenIssue` | `Selection` con otro proyecto elegido → tras `reveal(issue)`, `selectedProject` es el del ticket y `selectedIssue` es el ticket |
| `revealKeepsIssueWhenProjectAlreadySelected` | proyecto ya elegido → `selectedIssue` es el ticket (no queda en `nil`) |
| `revealLeavesSavedView` | con `selectedSavedView` puesto → queda `nil`, y proyecto y ticket seleccionados |
| `revealIssueWithoutProjectSelectsOnlyIssue` | ticket sin proyecto → `selectedIssue` es el ticket y `selectedProject` no cambia |
| `tapIsConsumedOnce` | `set(id)`, `consume() == id`, `consume() == nil` |
| `issueIDParsedFromUserInfo` | `issueID(from: recordatorio.stored.userInfo)` == id del ticket; con el `userInfo` del resumen → `nil`; con `["orbit.issue": "no-es-uuid"]` → `nil` |
| `tapOnDeletedIssueChangesNothing` *(Review Focus 5)* | `resolveTappedIssue` da `nil` para un id inexistente y para un ticket borrado, y el ticket para uno vivo |

- [ ] **Step 2:** Correr la suite. Esperado: FAIL.
- [ ] **Step 3:** Implementar todo lo listado en Comportamiento.
- [ ] **Step 4:** Correr `-only-testing:OrbitTests`. Esperado: PASS.
- [ ] **Step 5:** Commit: `Open the ticket when a due notice is tapped`.

---

### Task 8: Ajustes

**Files:**
- Create: `Orbit/Views/Settings/NotificationSettingsView.swift`
- Modify: `Orbit/OrbitApp.swift` (escena `Settings`)

**Interfaces — Consumes:** `NotificationPrefs`, `NotificationCoordinator.shared` (`authorization`, `settingsChanged()`, `requestPermission()`, `refreshAuthorization()`).

- [ ] **Step 1:** Crear `NotificationSettingsView`: un `Form` con sección "Notifications" que contiene:
  - `Toggle("Daily summary at 8:00", ...)` sobre `@AppStorage(NotificationPrefs.summaryKey)` (default `true`).
  - `Toggle("Due date reminders", ...)` sobre `@AppStorage(NotificationPrefs.dueKey)` (default `true`).
  - `.onChange` de cada uno → `NotificationCoordinator.shared.settingsChanged()`.
  - Estado del permiso según `authorization`:
    - `.authorized` → texto "Notifications are allowed".
    - `.denied` → texto "Notifications are turned off for Orbit" + botón "Open System Settings" que abre `x-apple.systempreferences:com.apple.Notifications-Settings.extension`.
    - `.notDetermined` → texto "Orbit hasn't been allowed to send notifications yet" + botón "Allow Notifications" → `requestPermission()`. **Si la Tarea 1 mostró que volver a pedir no muestra nada, este botón abre Ajustes del Sistema como en `.denied`.**
  - `.task` → `refreshAuthorization()`; repetir al volver a estar activa la app.
  - Etiquetas en inglés, como el resto de Ajustes ("Theme"); solo los textos de los avisos van en español.
- [ ] **Step 2:** En `OrbitApp`, la escena `Settings` muestra el selector de tema existente y debajo `NotificationSettingsView`, con los mismos componentes Nocturne y el mismo ancho (320).
- [ ] **Step 3:** Compilar: `xcodebuild build -scheme Orbit -destination 'platform=macOS' 2>&1 | tail -5` → `BUILD SUCCEEDED`. Correr `-only-testing:OrbitTests` → PASS.
- [ ] **Step 4:** Commit: `Add notification settings`.

---

### Task 9: Verificación de punta a punta

Con el build instalado (`bash scripts/install.sh`) y **con Fran**, porque varios pasos requieren mirar la pantalla. Anotar el resultado de cada uno en `docs/superpowers/specs/2026-12-17-notificaciones-spike.md`, bajo un título "Verificación final".

- [ ] **Step 1 — Permiso:** primer arranque con al menos un ticket Todo → aparece el pedido; al aceptar, Ajustes muestra "Notifications are allowed".
- [ ] **Step 2 — Resumen:** cambiar temporalmente `NotificationPlanner.hour`/`minute` a dos minutos adelante, instalar, cerrar Orbit → llega `Tenés N tickets por hacer` con el N que muestra la app. Restaurar 8:00 al terminar este paso y el siguiente.
- [ ] **Step 3 — Vencimiento y toque:** con la hora de prueba, un ticket que vence hoy → llega `Vence hoy` con código, título y fecha. Con Orbit **cerrado**, tocarlo → Orbit abre con ese ticket en el detalle. Repetir con Orbit abierto en otro proyecto y con una vista guardada activa.
- [ ] **Step 4 — Sin avisos falsos:** marcar ese ticket Done y cerrar Orbit de inmediato (⌘Q en menos de un segundo) → al llegar la hora de prueba, no llega su aviso.
- [ ] **Step 5 — Interruptores:** apagar "Daily summary" → no llega el resumen a la hora de prueba; volver a encender.
- [ ] **Step 6 — Tests no tocan lo real:** con la hora de prueba puesta 10 minutos adelante y un ticket que vence hoy, cerrar Orbit; correr `xcodebuild test -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests` (termina antes de esa hora); **sin abrir Orbit**, esperar → el resumen y el `Vence hoy` llegan igual.
- [ ] **Step 7:** Restaurar `hour = 8`, `minute = 0`; correr toda la suite → PASS; instalar el build definitivo.
- [ ] **Step 8:** En `README.md`: marcar hecho "macOS notifications for upcoming due dates", agregar "Daily summary notification" a Features, y `UserNotifications` al Tech Stack.
- [ ] **Step 9:** Commit: `Document notifications and record final verification`.
