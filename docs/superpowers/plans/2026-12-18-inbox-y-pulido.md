# Inbox de vencimientos, tilde de proyecto y selección sin azul — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sacar el resaltado azul de la lista de tickets, marcar con un tilde los proyectos terminados y agregar un Inbox que lista los tickets abiertos por vencimiento.

**Architecture:** La lógica nueva vive en funciones puras y testeables: navegación de la lista, `Project.isComplete` y agrupación y textos del Inbox. Las vistas solo las consumen. El Inbox es un tercer modo de la columna central (junto a proyecto y vista guardada), manejado por `Selection.showsInbox`, y se calcula al momento a partir de `@Query`, sin guardar nada.

**Tech Stack:** SwiftUI, SwiftData, Swift Testing. macOS 26, sin dependencias.

**Spec:** `docs/superpowers/specs/2026-12-18-inbox-y-pulido-design.md`

## Global Constraints

- No editar `Orbit.xcodeproj/project.pbxproj`: el proyecto usa `PBXFileSystemSynchronizedRootGroup`, así que los archivos nuevos dentro de `Orbit/` y `OrbitTests/` se incluyen solos.
- El aislamiento por defecto es `MainActor` (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Los tipos puros nuevos van `nonisolated`, igual que `DayStamp`.
- Tests con Swift Testing (`import Testing`, `@testable import Orbit`). Si hace falta SwiftData, usar un `ModelContainer` en memoria con `ContainerFactory.schema` y `cloudKitDatabase: .none`, como en `OrbitTests/InboxImporterTests.swift`.
- Ningún test toca el `UNUserNotificationCenter` real.
- Ticket abierto = estado distinto de `.done` y `.cancelled`, el mismo criterio que `NotificationPlanner`.
- El día de vencimiento es `DayStamp(issue.dueDate, calendar:)`, igual que en `NotificationCoordinator`.
- Textos del Inbox en español, exactos: secciones `Vencidos`, `Hoy`, `Mañana`, `Próximos 7 días`, `Más adelante`; vacío `Nada por vencer`; entrada de la barra lateral `Inbox`.
- Colores siempre desde `Nocturne.*` (cambian con el tema): selección `Nocturne.accentSel` + barra `Nocturne.accent` de 2 pt; vencidos `Nocturne.urgent`.
- Todo modelo que pueda borrar el importador del inbox de MCP se lee solo si está vivo (`.live` / `isLive`).
- Commits con el trailer `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Tests: `xcodebuild test -project Orbit.xcodeproj -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests` (o `-only-testing:OrbitTests/<Suite>`).

## Review Focus

1. Un ticket que vence a las 23:30 cae en su día local, no en el siguiente (test en Task 3).
2. Cruce de mes y de año: con hoy 30 dic, un vencimiento el 2 ene va a "Próximos 7 días" con el texto "vence el sáb 2" (test en Task 3).
3. ↑/↓ saltean los grupos colapsados de la lista y no se salen de los extremos (test en Task 1).
4. Un proyecto cuyos tickets se borraron todos no muestra tilde (test en Task 2).
5. Un ticket borrado por el importador mientras el Inbox está a la vista no se lee: `DueSoonItem.from` devuelve nil si el modelo no está vivo (test en Task 3).

---

### Task 1: Selección sin azul en la lista de tickets

**Files:**
- Create: `Orbit/Views/Content/IssueListNavigation.swift`
- Modify: `Orbit/Views/Content/IssueListView.swift`
- Test: `OrbitTests/IssueListNavigationTests.swift`

**Interfaces:**
- Produces: `nonisolated enum ListStep { case previous, next }` y `nonisolated enum IssueListNavigation { static func neighbor(of current: UUID?, in order: [UUID], step: ListStep) -> UUID? }`.

Causa: `List(selection:)` dibuja el resaltado de selección del sistema (azul), y `.listRowBackground(.clear)` no lo oculta. `IssueRow` ya dibuja su propia selección.

- [ ] **Step 1: Write the failing tests** (`@Suite struct IssueListNavigationTests`). Con `let a = UUID(), b = UUID(), c = UUID()` y `order = [a, b, c]`:

```swift
@Test func nextFromNothingIsFirst()      { #expect(IssueListNavigation.neighbor(of: nil, in: order, step: .next) == a) }
@Test func previousFromNothingIsLast()   { #expect(IssueListNavigation.neighbor(of: nil, in: order, step: .previous) == c) }
@Test func nextMovesDown()               { #expect(IssueListNavigation.neighbor(of: a, in: order, step: .next) == b) }
@Test func previousMovesUp()             { #expect(IssueListNavigation.neighbor(of: b, in: order, step: .previous) == a) }
@Test func stopsAtTheEnds() {
    #expect(IssueListNavigation.neighbor(of: c, in: order, step: .next) == c)
    #expect(IssueListNavigation.neighbor(of: a, in: order, step: .previous) == a)
}
@Test func currentNotVisibleStartsOver() {   // p. ej. su grupo está colapsado
    #expect(IssueListNavigation.neighbor(of: UUID(), in: order, step: .next) == a)
}
@Test func emptyOrderGivesNil()          { #expect(IssueListNavigation.neighbor(of: a, in: [], step: .next) == nil) }
```

- [ ] **Step 2: Run** `-only-testing:OrbitTests/IssueListNavigationTests`. Expected: no compila (`IssueListNavigation` no existe).
- [ ] **Step 3: Implement `IssueListNavigation.neighbor`** en `IssueListNavigation.swift`.
- [ ] **Step 4: Run the tests.** Expected: pasan.
- [ ] **Step 5: Cambiar `IssueListView`:**
  - `List(selection: $sel.selectedIssue)` pasa a `List`: sin selección nativa, no hay resaltado del sistema.
  - Cada fila selecciona con `.onTapGesture { selection.selectedIssue = issue; listFocused = true }`. Sacar `.tag(issue)`. Mantener `.id(issue.id)` y el menú contextual.
  - La lista recibe el foco con `@FocusState private var listFocused: Bool`, `.focusable()`, `.focused($listFocused)` y `.focusEffectDisabled()`, así funcionan `.onMoveCommand` y el `.onDeleteCommand` que ya existe.
  - `.onMoveCommand { direction in … }`: `.up` es `.previous`, `.down` es `.next`, el resto se ignora. El orden visible es `groupedStatuses` sin los grupos de `collapsedGroups`, concatenando los `id` de cada grupo en el orden en que se dibujan. El resultado se asigna a `selection.selectedIssue`, buscando el `Issue` por `id` en `issues`.
  - Se mantiene el `.onChange(of: selection.selectedIssue)` que hace scroll al seleccionado.
  - Actualizar el comentario de cabecera ("Arrow-key navigation via List(selection:)") y el de `IssueRow.swift` línea 8 para que digan cómo funciona ahora.
- [ ] **Step 6: Run** toda la suite. Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 7: Commit** `Draw only the theme selection in the issue list`.

Verificación manual (la hace el controlador con Fran en Task 5): en Papel y en Nocturne, click selecciona sin azul, ↑/↓ mueven la selección, ⌫ pide confirmar, el menú contextual anda, y escribir en el detalle no mueve la lista.

### Task 2: Tilde de proyecto completo

**Files:**
- Modify: `Orbit/Models/Project.swift`
- Modify: `Orbit/Views/Sidebar/SidebarView.swift` (`ProjectRow`, ~línea 380)
- Test: `OrbitTests/ProjectCompletionTests.swift`

**Interfaces:**
- Produces: `extension Project { var isComplete: Bool }`: true si `unwrappedIssues` no está vacío y todos están en `.done` o `.cancelled`.

- [ ] **Step 1: Write the failing tests** (`@MainActor @Suite struct ProjectCompletionTests`, contenedor en memoria; cada ticket se agrega con `issue.project = project` e insert):

```swift
@Test func emptyProjectIsNotComplete()          // sin tickets → #expect(!project.isComplete)
@Test func doneAndCancelledIsComplete()         // [.done, .cancelled, .done] → #expect(project.isComplete)
@Test func anyOpenStatusIsNotComplete()         // para cada s en [.backlog, .todo, .inProgress]: [.done, s] → #expect(!project.isComplete)
@Test func deletingEveryIssueIsNotComplete()    // [.done], context.delete(issue) → #expect(!project.isComplete)
```

- [ ] **Step 2: Run** `-only-testing:OrbitTests/ProjectCompletionTests`. Expected: no compila.
- [ ] **Step 3: Implement `isComplete`** en `Project.swift`.
- [ ] **Step 4: Run the tests.** Expected: pasan.
- [ ] **Step 5: En `ProjectRow`**, después de `Text(project.name)`: si `project.isComplete`, `Image(systemName: "checkmark.circle.fill")` a 11 pt, color `IssueStatus.done.color`, con `.help("Todos los tickets están cerrados")` y `.accessibilityLabel("Completo")`.
- [ ] **Step 6: Run** toda la suite. Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 7: Commit** `Mark projects whose issues are all closed`.

### Task 3: Lógica del Inbox (pura)

**Files:**
- Create: `Orbit/Services/DueSoon.swift`
- Test: `OrbitTests/DueSoonTests.swift`

**Interfaces:**
- Consumes: `DayStamp` (`Orbit/Services/Notifications/NotificationPlan.swift`): `init(_:calendar:)`, `adding(days:calendar:)`, `<`.
- Produces (todo `nonisolated`):
  - `enum DueBucket: Int, CaseIterable, Comparable { case overdue, today, tomorrow, nextSevenDays, later }` con `var title: String`: `Vencidos`, `Hoy`, `Mañana`, `Próximos 7 días`, `Más adelante`.
  - `struct DueSoonItem: Equatable, Sendable { let issueID: UUID; let code: String; let dueDay: DayStamp }`.
  - `extension DueSoonItem { @MainActor static func from(_ issue: Issue, calendar: Calendar) -> DueSoonItem? }`: nil si el modelo no está vivo, si está cerrado o si no tiene `dueDate`.
  - `struct DueSoonSection: Equatable, Sendable { let bucket: DueBucket; let items: [DueSoonItem] }`.
  - `enum DueSoon`:
    - `static func bucket(for dueDay: DayStamp, today: DayStamp, calendar: Calendar) -> DueBucket`: antes de hoy, `overdue`; hoy, `today`; +1, `tomorrow`; +2 a +6, `nextSevenDays`; +7 o más, `later`.
    - `static func sections(_ items: [DueSoonItem], today: DayStamp, calendar: Calendar) -> [DueSoonSection]`: solo secciones con algo, en el orden del enum; dentro, por `dueDay` y luego por `code`.
    - `static func badgeCount(_ items: [DueSoonItem], today: DayStamp, calendar: Calendar) -> Int`: cuántos caen en `overdue`, `today` o `tomorrow`.
    - `static func relativeText(for dueDay: DayStamp, today: DayStamp, calendar: Calendar) -> String`.

Textos de `relativeText`, armados con arrays propios para no depender del idioma del sistema: días `["dom","lun","mar","mié","jue","vie","sáb"]`, indexados por `calendar.component(.weekday) - 1`; meses `["ene","feb","mar","abr","may","jun","jul","ago","sep","oct","nov","dic"]`.

| Días desde hoy | Texto |
|---|---|
| −1 | `venció ayer` |
| −N (N ≥ 2) | `venció hace N días` |
| 0 | `vence hoy` |
| +1 | `vence mañana` |
| +2 a +6 | `vence el <día> <n>`, p. ej. `vence el vie 25` |
| +7 o más | `vence el <n> <mes>`, p. ej. `vence el 8 ene` |

Para contar días, usar `calendar.dateComponents([.day], from:to:)` entre los mediodías de los dos `DayStamp` (`date(hour: 12, minute: 0, calendar:)`). Así los cambios de horario no corren la cuenta.

- [ ] **Step 1: Write the failing tests** (`@Suite struct DueSoonTests`). Usar `var cal = Calendar(identifier: .gregorian)` con `cal.timeZone = TimeZone(identifier: "America/Argentina/Buenos_Aires")!`, y `today = DayStamp(year: 2026, month: 12, day: 18)` (viernes):

```swift
@Test func buckets() {
    #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 17), today: today, calendar: cal) == .overdue)
    #expect(DueSoon.bucket(for: today, today: today, calendar: cal) == .today)
    #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 19), today: today, calendar: cal) == .tomorrow)
    #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 20), today: today, calendar: cal) == .nextSevenDays)
    #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 24), today: today, calendar: cal) == .nextSevenDays)
    #expect(DueSoon.bucket(for: .init(year: 2026, month: 12, day: 25), today: today, calendar: cal) == .later)
}
@Test func relativeTexts() {
    #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 17), today: today, calendar: cal) == "venció ayer")
    #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 15), today: today, calendar: cal) == "venció hace 3 días")
    #expect(DueSoon.relativeText(for: today, today: today, calendar: cal) == "vence hoy")
    #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 19), today: today, calendar: cal) == "vence mañana")
    #expect(DueSoon.relativeText(for: .init(year: 2026, month: 12, day: 23), today: today, calendar: cal) == "vence el mié 23")
    #expect(DueSoon.relativeText(for: .init(year: 2027, month: 1, day: 8), today: today, calendar: cal) == "vence el 8 ene")
}
@Test func crossesMonthAndYear() {   // Review Focus 2
    let dec30 = DayStamp(year: 2026, month: 12, day: 30)
    let jan2 = DayStamp(year: 2027, month: 1, day: 2)
    #expect(DueSoon.bucket(for: jan2, today: dec30, calendar: cal) == .nextSevenDays)
    #expect(DueSoon.relativeText(for: jan2, today: dec30, calendar: cal) == "vence el sáb 2")
}
@Test func sectionsSkipEmptyAndSort() {
    // items: ORB-2 due 20, ASY-1 due 20, PY-1 due 17, X-1 due 30
    // → [.overdue: [PY-1]], [.nextSevenDays: [ASY-1, ORB-2]], [.later: [X-1]]  (sin .today ni .tomorrow)
}
@Test func badgeCountsOverdueTodayTomorrow() {
    // items due 17, 18, 19, 20 → 3
}
@MainActor @Test func fromSkipsClosedUndatedAndDeleted() {   // contenedor en memoria; Review Focus 5
    // .todo con dueDate → no nil, con issueID, code y dueDay correctos
    // .done con dueDate → nil;  .cancelled con dueDate → nil;  .todo sin dueDate → nil
    // .todo con dueDate, context.delete(issue) → nil
}
@MainActor @Test func lateNightDueDateKeepsItsLocalDay() {   // Review Focus 1
    // dueDate = 18 dic 2026 23:30 en cal.timeZone → DueSoonItem.from(issue, calendar: cal)?.dueDay == today
}
```

- [ ] **Step 2: Run** `-only-testing:OrbitTests/DueSoonTests`. Expected: no compila.
- [ ] **Step 3: Implement** `DueSoon.swift` con las interfaces de arriba.
- [ ] **Step 4: Run the tests.** Expected: pasan.
- [ ] **Step 5: Run** toda la suite. Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 6: Commit** `Add due-soon grouping for the inbox`.

### Task 4: Inbox en la barra lateral y en la columna central

**Files:**
- Modify: `Orbit/ViewModels/Selection.swift`
- Create: `Orbit/Views/Inbox/InboxView.swift` (vista central, fila y reloj de día)
- Create: `Orbit/Views/Sidebar/InboxSidebarRow.swift`
- Modify: `Orbit/Views/Sidebar/SidebarView.swift` (poner la fila arriba del encabezado "Workspaces", dentro del `List`)
- Modify: `Orbit/Views/Content/ContentPaneView.swift` (`body`, ~línea 17)
- Test: `OrbitTests/SelectionInboxTests.swift`

**Interfaces:**
- Consumes: todo lo de Task 3; `Nocturne.accentSel`, `Nocturne.accent`, `Nocturne.urgent`; `IssueStatus.glyph` y `.color`.
- Produces: `Selection.showsInbox: Bool`.

Reglas de `Selection`:
- Poner `showsInbox` en `true` (si antes era `false`) deja en nil `selectedProject`, `selectedSavedView` y `selectedIssue`.
- Asignar un `selectedProject` o un `selectedSavedView` distinto de nil pone `showsInbox` en `false`.
- `reveal(_:)`, que usa el toque de un aviso, pone `showsInbox` en `false` y después hace lo de siempre. La notificación sigue llevando al proyecto.
- Elegir un ticket en el Inbox solo asigna `selectedIssue`: el Inbox no se cierra y el detalle se abre a la derecha.

- [ ] **Step 1: Write the failing tests** (`@MainActor @Suite struct SelectionInboxTests`, contenedor en memoria con un workspace, un proyecto y un ticket):

```swift
@Test func openingInboxClearsOtherModes()   // con project e issue elegidos: showsInbox = true → selectedProject == nil, selectedSavedView == nil, selectedIssue == nil
@Test func choosingProjectClosesInbox()     // showsInbox = true; selectedProject = p → showsInbox == false
@Test func choosingSavedViewClosesInbox()   // showsInbox = true; selectedSavedView = v → showsInbox == false
@Test func pickingIssueKeepsInbox()         // showsInbox = true; selectedIssue = i → showsInbox == true
@Test func revealLeavesInbox()              // showsInbox = true; reveal(i) → showsInbox == false, selectedProject == i.project, selectedIssue == i
```

- [ ] **Step 2: Run** `-only-testing:OrbitTests/SelectionInboxTests`. Expected: no compila.
- [ ] **Step 3: Implement** `showsInbox` y las reglas en `Selection.swift`.
- [ ] **Step 4: Run the tests.** Expected: pasan.
- [ ] **Step 5: Vistas:**
  - **Reloj de día:** en `InboxView.swift`, un modificador o vista chica que mantiene `today: DayStamp` con `Calendar.autoupdatingCurrent` y lo recalcula al recibir `.NSCalendarDayChanged` (en el hilo principal) y `NSApplication.didBecomeActiveNotification`. Lo usan `InboxView` e `InboxSidebarRow`.
  - **`InboxSidebarRow`:** `@Query` de todos los `Issue`, sin predicado; filtrar en Swift con `DueSoonItem.from`. Muestra ícono `tray` y texto `Inbox`. A la derecha, el número de `DueSoon.badgeCount`, solo si es mayor que 0. Selección y hover con el mismo estilo que `ProjectRow`: `accentSel`, barra de 2 pt, `surface` en hover. Con un click, `selection.showsInbox = true`. Insets, fondo y separador de fila como el resto de las filas de la barra.
  - **`InboxView`:** `@Query` de todos los `Issue`; `DueSoon.sections`. Cada sección tiene un encabezado con su `title` y la cantidad. Cada fila muestra `status.glyph` en `status.color`, el código, el título (`Untitled` si está vacío), el nombre del proyecto en `Nocturne.textDim` y, a la derecha, `relativeText`, en `Nocturne.urgent` si es `overdue`. La fila seleccionada se dibuja como `IssueRow`. Click asigna `selection.selectedIssue`, sin `List(selection:)`. Para pasar de `DueSoonItem` a `Issue`, usar un diccionario `issueID → Issue` armado con los vivos de la query. Arriba, un encabezado simple con `Inbox`. Vacío: `ContentUnavailableView` con `Nada por vencer` e ícono `tray`.
  - **`ContentPaneView.body`:** primer caso `if selection.showsInbox { InboxView() }`, antes del de proyecto.
- [ ] **Step 6: Run** toda la suite. Expected: `** TEST SUCCEEDED **`.
- [ ] **Step 7: Commit** `Add the due-date inbox`.

### Task 5: README, verificación manual e instalación (controlador, con Fran)

- [ ] **Step 1: README:** en Features, agregar `- **Inbox** — every open issue with a due date, grouped into overdue, today, tomorrow, the next 7 days and later` y `- **Completed projects** — a check next to a project whose issues are all done or cancelled`.
- [ ] **Step 2: Instalar:** con Orbit cerrado (`pgrep -x Orbit` vacío), `bash scripts/install.sh`.
- [ ] **Step 3: Verificar con Fran:** la selección de Task 1 en los dos temas; el tilde, que aparece al pasar el último ticket a Done y se va al reabrir uno; el Inbox (grupos, textos, rojo en vencidos, número en la barra, click abre el detalle sin salir del Inbox, un ticket pasado a Done desaparece, tocar un aviso lleva al proyecto).
- [ ] **Step 4: Anotar resultados** al final del spec, bajo "Verificación", y commitear `Document the inbox and record verification`.
