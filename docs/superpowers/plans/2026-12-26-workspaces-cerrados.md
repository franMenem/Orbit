# Workspaces cerrados al abrir — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Que al abrir Orbit todos los workspaces de la barra lateral aparezcan cerrados (sin mostrar sus proyectos). Hoy aparecen todos abiertos.

**Architecture:** El estado abierto/cerrado de cada workspace deja de vivir en cada fila (`WorkspaceRow`, `@State isExpanded = true`) y pasa a un valor puro, `SidebarExpansion`, que guarda el conjunto de workspaces abiertos y arranca vacío. Lo guarda `RootSplitView` (que no se desmonta al ocultar la barra) y se lo pasa a `SidebarView` como `@Binding`; la fila recibe un `Binding<Bool>`. Un solo caso abre un workspace sin que el usuario toque la flecha: crear un proyecto nuevo desde el menú "+".

**Tech Stack:** SwiftUI, SwiftData, Swift Testing.

**Spec:** pedido de Fran del 26/12/2026 ("quiero que aparezcan cerrados, solo eso") + este documento. Parte de `main` en `2e955c8`.

## Hechos verificados (26/12/2026)

- El estado vive en `Orbit/Views/Sidebar/SidebarView.swift:270`: `@State private var isExpanded = true`, dentro de `private struct WorkspaceRow`. Se usa en un solo lugar: `DisclosureGroup(isExpanded: $isExpanded)` (línea 287).
- No se guarda en ningún lado (ni `@AppStorage` ni `UserDefaults`): cada vez que se abre la app, todos vuelven a abiertos.
- La flecha la dibuja `NocturneDisclosureStyle` (líneas 227-251), que hace `configuration.isExpanded.toggle()` dentro de `withAnimation`. Funciona igual con un binding que venga de afuera.
- `Workspace` tiene `var id: UUID` (`Orbit/Models/Workspace.swift:6`), estable desde que se crea el objeto.
- `SidebarView.onAppear` (líneas 131-136) selecciona el primer proyecto si no hay nada seleccionado. Es decir: al abrir la app hay un proyecto seleccionado, y con este cambio queda dentro de un workspace cerrado. El panel de contenido lo muestra igual; lo único que no se ve es su fila resaltada.
- Lugares que cambian el proyecto seleccionado: el `onAppear` anterior, `addProject(to:)` (`SidebarView.swift:145-153`), el clic en una fila de proyecto (`toggleSelect`, línea 447), la paleta de comandos (`CommandRegistry.swift:48`) y el toque en una notificación (`RootSplitView.swift:42`, vía `Selection.reveal`).
- El proyecto de Xcode usa grupos sincronizados con el disco (`PBXFileSystemSynchronizedRootGroup`): un archivo nuevo dentro de `Orbit/` o de `OrbitTests/` entra al target sin tocar `project.pbxproj`.
- `SidebarView` se crea en un solo lugar, `Orbit/Views/RootSplitView.swift:89`, dentro de `if sidebarVisible { … }` (línea 88). Ocultar la barra (botón de la barra de título o ⌃⌘S) la saca de la jerarquía y destruye su `@State`; `RootSplitView` sobrevive. Por eso el estado no puede vivir en `SidebarView`.
- `RootSplitView` está dentro de un `WindowGroup` (`Orbit/OrbitApp.swift`): cada ventana tiene su propio estado.
- El target de la app compila con `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; el de tests no. Los valores puros que se testean van marcados `nonisolated` (`nonisolated enum IssueListNavigation`, `nonisolated struct DueSoonItem`) para poder usarlos desde suites sin `@MainActor`.
- `SidebarView` se compila para macOS e iOS (tiene `#if os(macOS)` adentro). El cambio vale para las dos plataformas.

## Comportamiento

1. Al abrir la app, todos los workspaces están cerrados.
2. La flecha de cada workspace abre y cierra como hoy, con la misma animación. Lo que el usuario abre queda abierto mientras esa ventana esté abierta, también si oculta la barra lateral y la vuelve a mostrar. Cada ventana lleva su propio estado; una ventana nueva arranca con todo cerrado.
3. No se recuerda entre aperturas: al lanzar la app de nuevo, o al abrir una ventana nueva, todos cerrados otra vez. Volver a la app desde segundo plano (iOS) o reactivarla (macOS) no es "abrir": conserva lo que estaba abierto.
4. Un workspace recién creado ("New Workspace") aparece cerrado.
5. "New Project in X" (menú "+") abre el workspace X, para que el proyecto nuevo se vea en la barra. Es el único caso de apertura automática, con la misma animación que la flecha.
6. Elegir un proyecto desde la paleta de comandos o llegar a uno por una notificación **no** abre su workspace. El panel de contenido cambia; la barra queda como estaba.
7. El proyecto que se selecciona solo al abrir la app (regla existente de `onAppear`) tampoco abre su workspace.

## Global Constraints

- No editar `Orbit.xcodeproj/project.pbxproj`.
- Código, comentarios y datos de prueba en inglés.
- No cambia nada visual fuera del estado inicial: mismos estilos, misma animación, mismos menús.
- No correr `scripts/install.sh` ni abrir la app: la prueba a mano la hace Fran.
- `git add` con rutas explícitas. Sin push.
- Rama: `sidebar-collapsed`, desde `main` (`2e955c8`).
- Tests: `xcodebuild test -project Orbit.xcodeproj -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests`. Build de iOS: `xcodebuild build -project Orbit.xcodeproj -scheme Orbit -destination 'generic/platform=iOS Simulator'`.
- Commits con el trailer de coautoría que indique la sesión del agente que commitea.

## Review Focus

1. Que al abrir la app no se abra ningún workspace por un camino indirecto (regla 7). Por eso la apertura automática es una llamada explícita dentro de `addProject(to:)` y **no** un `.onChange` sobre la selección: el `onAppear` cambia la selección de `nil` al primer proyecto y un `.onChange` lo tomaría como un cambio.
2. Que la flecha siga abriendo y cerrando con animación.
3. Que lo abierto sobreviva a ocultar y mostrar la barra (regla 2): el `@State` tiene que estar en `RootSplitView`, no en `SidebarView`.

---

### Task 1: `SidebarExpansion` (valor puro, con tests)

**Files:**
- Create: `Orbit/ViewModels/SidebarExpansion.swift` (junto a `Selection.swift` y `FilterState.swift`, el otro estado que guarda `RootSplitView`)
- Create: `OrbitTests/SidebarExpansionTests.swift`

**Interfaces:**
- Produces:

```swift
/// Which workspaces are expanded in the sidebar. Starts empty: every
/// workspace is collapsed until the user opens it. Not persisted.
nonisolated struct SidebarExpansion: Equatable {
    private(set) var expandedWorkspaceIDs: Set<UUID> = []

    func isExpanded(_ workspaceID: UUID) -> Bool
    mutating func setExpanded(_ expanded: Bool, for workspaceID: UUID)
    /// Opens the workspace (no-op if already open). Used when a project is created in it.
    mutating func expand(_ workspaceID: UUID)
}
```

- [ ] **Step 1: Escribir los tests que fallan** (Swift Testing, mismo estilo que `OrbitTests/IssueListNavigationTests.swift`):
  - `everythingStartsCollapsed`: en un `SidebarExpansion()` nuevo, `isExpanded(UUID())` es `false`.
  - `expandingOneLeavesTheOthersCollapsed`: tras `setExpanded(true, for: a)`, `isExpanded(a)` es `true` y `isExpanded(b)` es `false`.
  - `collapsingClosesIt`: `setExpanded(true, for: a)` y luego `setExpanded(false, for: a)` → `isExpanded(a)` es `false`.
  - `expandIsIdempotent`: `expand(a)` dos veces → `isExpanded(a)` es `true` y `expandedWorkspaceIDs.count == 1`.
  - `collapsingSomethingCollapsedIsANoOp`: `setExpanded(false, for: a)` sobre uno nuevo → igual a `SidebarExpansion()`.
- [ ] **Step 2: Correr y ver que fallan** (`-only-testing:OrbitTests/SidebarExpansionTests`). Esperado: no compila, falta el tipo.
- [ ] **Step 3: Implementar** el tipo.
- [ ] **Step 4: Correr los tests del Step 1.** Esperado: pasan.
- [ ] **Step 5: Commit** `Add the sidebar expansion state, collapsed by default`.

### Task 2: Usarlo en la barra lateral

**Files:**
- Modify: `Orbit/Views/RootSplitView.swift`
- Modify: `Orbit/Views/Sidebar/SidebarView.swift`

- [ ] **Step 1: Estado en `RootSplitView`.** Agregar `@State private var sidebarExpansion = SidebarExpansion()` junto a `sidebarVisible`, con un comentario que diga por qué vive ahí (sobrevive a ocultar la barra). En `SidebarView`, agregar `@Binding var expansion: SidebarExpansion` y pasarlo en la única creación: `SidebarView(expansion: $sidebarExpansion)` (`RootSplitView.swift:89`). No va por `.environment`: es un valor, no un objeto `@Observable`.
- [ ] **Step 2: `WorkspaceRow` recibe el binding.** Reemplazar `@State private var isExpanded = true` por `@Binding var isExpanded: Bool`. El `DisclosureGroup(isExpanded: $isExpanded)` no cambia. En `SidebarView`, pasarle a cada fila:

```swift
let id = workspace.id   // read once here, not inside the closures
…
isExpanded: Binding(
    get: { expansion.isExpanded(id) },
    set: { expansion.setExpanded($0, for: id) }
)
```

  El `id` se captura fuera de las closures: un binding puede evaluarse después de que el importador borró el workspace, y leer un modelo borrado hace trap (ver el comentario de `SidebarView.swift:19-20`).

- [ ] **Step 3: Abrir al crear un proyecto.** En `addProject(to:)`, agregar `withAnimation(.easeInOut(duration: 0.15)) { expansion.expand(workspace.id) }` (la misma animación que usa `NocturneDisclosureStyle`). Es la única apertura automática; no agregar ningún `.onChange` sobre `selection` (Review Focus 1).
- [ ] **Step 4: Correr la suite completa y el build de iOS.** Esperado: todo pasa, sin warnings nuevos.
- [ ] **Step 5: Commit** `Start the sidebar with every workspace collapsed`.

### Task 3: Prueba a mano (Fran)

No la hace el agente. Tras instalar el build:

- [ ] Abrir la app: todos los workspaces cerrados, se ve el panel de contenido con un proyecto.
- [ ] Abrir y cerrar un workspace con la flecha: anima igual que antes, sin saltos en el resto de la lista ni en el panel de contenido.
- [ ] Abrir uno con la flecha, salir de la app (⌘Q) y volver a abrirla: cerrado otra vez.
- [ ] Abrir un workspace, ocultar la barra (⌃⌘S) y volver a mostrarla: sigue abierto.
- [ ] "+" → "New Project in X" con X cerrado: X se abre y se ve "New Project" resaltado.
- [ ] "+" → "New Workspace": aparece cerrado.

---

## Decisiones tomadas

- **No se recuerda qué estaba abierto entre aperturas.** El pedido es que aparezcan cerrados; recordar el estado haría que vuelvan a aparecer abiertos los que el usuario dejó así. Hoy tampoco se recuerda.
- **Crear un proyecto abre su workspace** (regla 5). No estaba en el pedido. Entra porque, sin eso, "New Project in X" con X cerrado no muestra nada nuevo en la barra y el proyecto queda con el nombre "New Project" sin que se vea dónde renombrarlo. Si Fran no lo quiere, se saca el Step 3 de Task 2 y el resto no cambia.
- **La paleta de comandos y las notificaciones no abren el workspace** (regla 6). El panel de contenido ya muestra a dónde se fue; abrir la barra por cada salto iría contra el pedido de tenerla cerrada. Si Fran lo quiere al revés, es un cambio aparte.
- **El proyecto seleccionado al abrir la app queda sin fila visible** (regla 7). Es consecuencia directa del pedido y se acepta. Vale también para la primera vez que alguien abre la app: ve el workspace de ejemplo cerrado y su proyecto en el panel de contenido.
- **El estado se sube a `RootSplitView`** en lugar de solo cambiar `true` por `false` en la fila. Cambiar el valor alcanzaría para la regla 1, pero la regla 5 necesita que `addProject(to:)`, que está en `SidebarView`, pueda abrir una fila, y la regla 2 necesita que el estado sobreviva a ocultar la barra, cosa que un `@State` de `SidebarView` o de la fila no hace.
- **Los ids de workspaces borrados quedan en el conjunto.** No tienen efecto (nadie pregunta por ellos) y se van al cerrar la app.
- **Sin test de interfaz.** La lógica está en `SidebarExpansion`, que sí tiene tests; el cableado se verifica con el build y la prueba a mano.
- **Al terminar, `sidebar-collapsed` se fusiona a `main`** con `git merge --no-ff` (como las ramas anteriores) y se borra. Sin push: eso lo decide Fran.

## Fuera de alcance

- Las secciones de vistas guardadas (`SavedViewsSection`) y los grupos por estado de la lista de tareas.
- Un ajuste en Preferencias para elegir abierto o cerrado.
- Recordar el estado entre aperturas.
