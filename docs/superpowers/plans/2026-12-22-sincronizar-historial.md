# Botón "Sincronizar historial" con vista previa (INT-2) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Un botón en Orbit (macOS) que corre la vista previa del sync de historial de clientes del agente de mails, muestra el resumen por cliente en una ventana y, con "Subir", escribe en Neon exactamente lo que se mostró.

**Architecture:** Orbit no sabe nada de Neon ni de las reglas del sync: lanza el script `scripts/sync_orbit.py` del repo del agente como proceso hijo, decodifica el JSON que imprime y lo muestra. La lógica vive en piezas puras y testeables (modelo del JSON, armado del comando, interpretación del resultado, máquina de estados); lanzar el proceso queda detrás de un protocolo para que ningún test corra el script real. La vista solo consume el modelo de estados.

**Tech Stack:** SwiftUI, Foundation `Process`, Swift Testing. macOS 26, sin dependencias nuevas.

**Spec:** ticket INT-2 (workspace Orbit, proyecto Integraciones) + la sección "Diseño" de este documento, que fija lo que el ticket deja abierto. El contrato del script está en el docstring del módulo y en el de `render_json` de `scripts/sync_orbit.py` (repo del agente; solo lectura).

## Hechos verificados (22/12/2026)

- **La app puede lanzar procesos.** No hay archivo `.entitlements` ni `ENABLE_APP_SANDBOX` en `project.pbxproj`, y `codesign -d --entitlements - /Applications/Orbit.app` solo muestra `get-task-allow`. No hay App Sandbox.
- **La vista previa real funciona** desde esta máquina: `uv run --env-file .env python -m scripts.sync_orbit --dry-run --json` con `ORBIT_EXPORT_PATH` en el entorno sale con 0, imprime ~11 KB de JSON por stdout y nada por stderr.
- **El `.env` del agente no define `ORBIT_EXPORT_PATH`.** La tiene que pasar quien lanza el script.
- **Con uv 0.11.11, una variable que ya está en el entorno le gana a la de `--env-file`** (probado con una variable de prueba). Entonces Orbit puede fijar `ORBIT_EXPORT_PATH` sin leer ni tocar el `.env`.
- `uv` está en `/opt/homebrew/bin/uv`. Una app lanzada desde Finder no tiene ese directorio en su `PATH`.
- La app compila también para iOS (`SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx"`); `Process` no existe en iOS.

## Diseño

### Contrato con el script (no se modifica el repo del agente)

| | Vista previa | Subir |
| --- | --- | --- |
| Argumentos tras `uv` | `run --env-file .env python -m scripts.sync_orbit --dry-run --json` | `run --env-file .env python -m scripts.sync_orbit --json --yes HASH` |
| Directorio de trabajo | raíz del repo del agente | igual |
| Entorno | el de Orbit + `ORBIT_EXPORT_PATH` + `PATH` con el directorio de `uv` adelante | igual |
| stdin | `/dev/null` | igual |

- `HASH` es el campo `hash` del JSON de la última vista previa. Si el plan cambió, el script no escribe y sale con 1.
- Con `--yes`, el script imprime primero el mismo JSON del plan por stdout y después escribe.
- Códigos de salida: `0` todo aplicado (o vista previa limpia); `2` hay workspaces bloqueados (en "Subir", el resto sí se aplicó); `1` error, con el motivo en stderr. Cualquier otro código se trata como error.
- **En "Subir", un `1` no garantiza que no se escribió nada.** Puede ser un aborto sin escritura (hash distinto, Inbox pendiente, sin conexión) o una subida parcial: el script aplica cada workspace en su propia transacción y, si uno falla, sigue con los demás y sale con 1.
- El código `2` también lo usan `argparse` y el propio `uv` para sus errores. Por eso un `0` o un `2` solo valen como éxito si stdout decodifica como el JSON esperado.
- Todas las fechas del JSON tienen el formato `YYYY-MM-DDTHH:MM:SSZ` (UTC, sin fracción; función `_iso` del script).
- Orbit **nunca** pasa `--allow-pending-inbox`, `--allow-shrink`, `--allow-empty`, `--allow-sensitive` ni `--purge`. Lo que esos flags destraban se muestra como aviso y se resuelve desde la terminal.
- `ORBIT_EXPORT_PATH` es la carpeta de `InboxSync.shared.exporter.exportURL` (la que contiene `issues.json`).

### Decisiones

1. **Solo macOS.** Todo el código nuevo va dentro de `#if os(macOS)`; la app de iOS tiene que seguir compilando.
2. **La ruta del repo del agente es un ajuste**, no una constante (el repo de Orbit es público). Se guarda en `UserDefaults` con la clave `historySync.agentRepoPath` y se elige con un selector de carpeta en Ajustes. Sin ruta, la ventana de sync lo dice y no corre nada.
3. **Validación de la carpeta:** tiene que existir `scripts/sync_orbit.py` y `.env` adentro. Solo se comprueba que existen; Orbit no abre el `.env`.
4. **`uv` se busca en una lista fija**, en este orden: `/opt/homebrew/bin/uv`, `/usr/local/bin/uv`, `~/.local/bin/uv`, `~/.cargo/bin/uv`. Se usa el primero que sea ejecutable. No se usa un shell (`zsh -lc`): los argumentos van como arreglo a `Process`, así no hay inyección ni dependencia del perfil del usuario.
5. **Antes de cada vista previa Orbit se pone al día:** llama a `InboxSync.shared.importNow()`, que importa el Inbox y reescribe el export de forma síncrona. Antes de "Subir" no: si algo cambió entre la vista previa y la subida, el hash del script lo frena.
6. **"Subir" se habilita** solo con una vista previa a la vista, `pending_inbox == 0` y al menos un workspace no bloqueado. Sigue habilitado aunque no haya cambios: subir actualiza la fecha de copia (`synced_at`).
7. **Tras un "Subir" que falla** (código 1 u otro, límite de tiempo, salida ilegible), la ventana dice exactamente: "La subida no terminó bien. Puede haberse escrito una parte. Corré la vista previa de nuevo para ver qué quedó.", debajo el detalle (stderr, si hay) y un botón "Vista previa de nuevo". Nunca afirma que no se escribió nada, y no interpreta el texto de stderr para distinguir "cambió el plan" de otros errores.
8. **stderr solo se muestra cuando la corrida falla**: código distinto de 0 y 2, o código 0/2 con un stdout que no decodifica. Va recortado a los últimos 4000 caracteres. En un caso exitoso se descarta: `uv` puede escribir avisos propios ahí.
9. **Límite de tiempo:** 120 s para la vista previa (la primera corrida puede instalar dependencias) y 600 s para "Subir" (un límite largo, para no cortar una escritura en curso salvo que esté realmente colgada). Al vencer, Orbit termina el proceso y muestra un error; en "Subir" es el de la decisión 7.
10. **Cerrar la ventana** durante una vista previa termina el proceso y el modelo vuelve a `.idle` sin mostrar error. Durante "Subir" la ventana no se puede cerrar: "Cerrar" y Escape quedan deshabilitados, además de `interactiveDismissDisabled`.
11. **Privacidad:** las notas `[client]` son datos de clientes. Orbit no las guarda en disco ni las escribe en el log (`Logger` registra solo el modo, el código de salida y la duración). Los datos de prueba usan nombres inventados (`Acme Robotics`, `Globex`).
12. **Presentación:** una hoja (`.sheet`) sobre la ventana principal, como la paleta de comandos, de 560 pt de ancho y hasta 620 pt de alto con scroll.
13. **Entradas:** ítem de menú en Archivo ("Sincronizar historial…"), comando en la paleta (⌘K) y un botón con ícono en el pie de la barra lateral.
14. **Textos de la interfaz en español**, igual que el Inbox (ver Global Constraints).

### Qué muestra la ventana

- Encabezado: host de destino (`host`) y fecha de la actividad más reciente del snapshot (`snapshot_latest`).
- Aviso general si `pending_inbox > 0`: "El Inbox de Orbit tiene N archivo(s) sin importar o fallidos (revisá Inbox/Failed). No se puede subir." Más cada texto de `warnings`.
- Por cada workspace (cliente), una sección con:
  - nombre, última copia (`last_synced_at`, o "nunca") y los cuatro conteos;
  - si `blocked`: la marca "Bloqueado: no se sincroniza; Neon conserva su última copia" y cada texto de `reasons`;
  - "Se agregan" (`inserts`) y "Cambian" (`updates`): título, estado y el texto completo de `client_note`;
  - "Se borran" (`deletes`): título y estado;
  - "No copiadas: sin nota [client]" (`no_note`): título y estado, plegado por defecto;
  - "Datos sensibles" (`sensitive`): proyecto, código, campos, tipos y si quedó "afuera" o "copiada";
  - cada texto de `warnings` del workspace.
- Pie: "Cerrar", "Vista previa de nuevo" y "Subir".
- Tras subir: "Subido a HOST" con los totales, y la lista de workspaces bloqueados si el código fue 2.

## Global Constraints

- No modificar nada en el repo del agente de mails. No correr el script con `--yes` sin el OK explícito de Fran; la verificación manual llega hasta la vista previa.
- No editar `Orbit.xcodeproj/project.pbxproj`: el proyecto usa `PBXFileSystemSynchronizedRootGroup`, los archivos nuevos en `Orbit/` y `OrbitTests/` se incluyen solos.
- Aislamiento por defecto `MainActor` (`SWIFT_DEFAULT_ACTOR_ISOLATION`). Los tipos puros nuevos y el lanzador de procesos van `nonisolated`.
- Código, comentarios y datos de prueba en inglés (el repo es público). Sin rutas de esta máquina, nombres de clientes reales ni hosts reales en el código, los tests o la documentación.
- Textos de la interfaz en español, exactos: `Sincronizar historial…` (menú y paleta), `Sincronizar historial` (título de la hoja), `Subir`, `Vista previa de nuevo`, `Cerrar`, `Se agregan`, `Cambian`, `Se borran`, `No copiadas: sin nota [client]`, `Datos sensibles`, `Bloqueado: no se sincroniza; Neon conserva su última copia`.
- Colores y tipografías siempre desde `Nocturne.*`.
- Tests con Swift Testing (`import Testing`, `@testable import Orbit`). Ningún test lanza `uv` ni el script real, ni lee el Export real.
- `OrbitTests` también compila para iOS y no tiene `MainActor` por defecto: los archivos de test que usan tipos solo-macOS van enteros en `#if os(macOS)`, y las suites que tocan `HistorySyncModel` llevan `@MainActor`, como las existentes.
- Commits con el trailer `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- Rama: `history-sync-button`, creada desde `main` local (`07c8c38`). No se hace push.
- Tests: `xcodebuild test -project Orbit.xcodeproj -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests/<Suite>`.
- Compilación de iOS: `xcodebuild build -project Orbit.xcodeproj -scheme Orbit -destination 'generic/platform=iOS Simulator'` tiene que seguir pasando al final de cada tarea que toque `Orbit/`.

## Review Focus

1. **Salida grande:** un JSON de más de 64 KB no cuelga la app (el pipe se llena si nadie lee mientras el proceso corre). Test en Task 2.
2. **Proceso que no termina:** al pasar el límite de tiempo se termina el proceso y se informa; la interfaz no queda en "cargando". Test en Task 2.
3. **Salida que no es el JSON esperado** con código 0 o 2 (por ejemplo, el script cambió de forma): error claro, sin "Subir" habilitado. Test en Task 3.
4. **Subida parcial:** código 2 en "Subir" significa que los workspaces no bloqueados sí se escribieron; la ventana tiene que decir cuáles quedaron bloqueados, no "falló". Test en Task 4.
5. **Carpeta mal configurada o `uv` ausente:** mensaje que dice qué falta y dónde se arregla; no se lanza nada. Test en Task 3.
6. **`uv` falla antes de llegar al script** (sin red, dependencias): el motivo que escribió en stderr llega a la ventana aunque el código sea 2. Test en Task 3.
7. **El proceso hijo de `uv` sobrevive al `terminate()`** y mantiene abierto el pipe: el límite de tiempo y la cancelación igual devuelven. Test en Task 2.

---

## File Structure

| Archivo | Responsabilidad |
| --- | --- |
| `Orbit/Services/HistorySync/HistorySyncPreview.swift` | Tipos `Decodable` del JSON de `render_json`. Puro. |
| `Orbit/Services/HistorySync/CommandRunner.swift` | Protocolo `CommandRunning`, `CommandResult` y `ProcessCommandRunner` (macOS). |
| `Orbit/Services/HistorySync/HistorySyncService.swift` | Configuración, búsqueda de `uv`, armado del comando, interpretación del resultado. |
| `Orbit/Services/HistorySync/HistorySyncModel.swift` | Máquina de estados `@Observable` que consume la vista. |
| `Orbit/Views/HistorySync/HistorySyncSheet.swift` | La hoja. |
| `Orbit/Views/Settings/HistorySyncSettingsView.swift` | Selector de la carpeta del repo del agente. |
| `OrbitTests/HistorySyncPreviewTests.swift`, `CommandRunnerTests.swift`, `HistorySyncServiceTests.swift`, `HistorySyncModelTests.swift` | Tests de cada pieza. |
| `OrbitTests/FakeCommandRunner.swift` | Doble de `CommandRunning` para los tests. |

Todos los archivos nuevos bajo `Orbit/` van envueltos enteros en `#if os(macOS)` … `#endif`, salvo `HistorySyncPreview.swift` (es puro y compila en ambas plataformas).

---

### Task 1: Modelo del JSON de la vista previa

**Files:**
- Create: `Orbit/Services/HistorySync/HistorySyncPreview.swift`
- Test: `OrbitTests/HistorySyncPreviewTests.swift`

**Interfaces:**
- Produces:

```swift
nonisolated struct HistorySyncPreview: Decodable, Equatable, Sendable {
    let host: String
    let hash: String
    let pendingInbox: Int            // "pending_inbox"
    let snapshotLatest: Date?        // "snapshot_latest"
    let warnings: [String]
    let purges: [Purge]
    let workspaces: [Workspace]

    struct Purge: Decodable, Equatable, Sendable { let workspace: String; let rows: Int; let inNeon: Bool }  // "in_neon"
    struct Counts: Decodable, Equatable, Sendable { let insert, update, delete, unchanged: Int }
    struct Row: Decodable, Equatable, Sendable {
        let project, code, title, status: String
        let priority: Int?
        let clientNote: String?      // "client_note"
        let clientNoteAt: Date?      // "client_note_at"
        let createdAt, updatedAt: Date?
    }   // sin `id`: en `no_note` el par (project, code) puede repetirse; las vistas iteran por índice
    struct SensitiveHit: Decodable, Equatable, Sendable { let project, code: String; let fields, kinds: [String]; let allowed: Bool }
    struct Workspace: Decodable, Equatable, Sendable, Identifiable {
        let workspace: String
        let blocked: Bool
        let reasons, warnings: [String]
        let lastSyncedAt, snapshotLatest: Date?   // "last_synced_at", "snapshot_latest"
        let hash: String
        let counts: Counts
        let inserts, updates, deletes, noNote: [Row]   // "no_note"
        let sensitive: [SensitiveHit]
        var id: String { workspace }
    }

    static func decode(_ data: Data) throws -> HistorySyncPreview
    var canUpload: Bool { get }   // pendingInbox == 0 && workspaces.contains { !$0.blocked }
    var totals: Counts { get }    // suma de counts de los workspaces NO bloqueados
}
```

- [ ] **Step 1: Escribir los tests que fallan** en `HistorySyncPreviewTests`, con un JSON literal de dos workspaces (`Acme Robotics` sin bloquear con 1 insert, 1 update, 1 delete, 2 `no_note`, 1 `sensitive`; `Globex` bloqueado con una `reason`), host `example-host.neon.tech`, hash `0123456789abcdef`:
  - `decodesEveryField`: comprueba host, hash, `pendingInbox == 0`, los conteos, el `clientNote` del insert, `noNote.count == 2`, `sensitive[0].allowed == false`, `workspaces[1].blocked == true` y su `reasons`.
  - `decodesTheScriptDateFormat`: `"2026-12-19T15:26:01Z"` (el formato real; es el que usa todo el JSON de prueba) da esa fecha exacta en UTC; `null` da `nil`.
  - `toleratesOffsetAndFractionalSeconds`: `"2026-12-19T15:26:01+00:00"` y `"2026-12-19T15:26:01.123456Z"` también decodifican.
  - `malformedDateThrows`: `"yesterday"` hace lanzar a `decode`.
  - `ignoresUnknownKeys`: un campo extra en la raíz y en un workspace no rompe la decodificación.
  - `missingRequiredKeyThrows`: sin `hash` en la raíz, `decode` lanza.
  - `canUploadIsFalseWithPendingInbox` (`pending_inbox: 2`), `canUploadIsFalseWhenEveryWorkspaceIsBlocked`, `canUploadIsTrueWithNoChanges` (todos los conteos en 0, un workspace sin bloquear).
  - `totalsSkipBlockedWorkspaces`.
- [ ] **Step 2: Correr y ver que fallan.** `-only-testing:OrbitTests/HistorySyncPreviewTests`. Esperado: no compila, falta `HistorySyncPreview`.
- [ ] **Step 3: Implementar** los tipos con `CodingKeys` explícitas y `decode(_:)`. Las fechas llegan como `YYYY-MM-DDTHH:MM:SSZ`: usar una estrategia de fecha propia que acepte ese formato y, por tolerancia, offset numérico y fracción.
- [ ] **Step 4: Correr y ver que pasan.**
- [ ] **Step 5: Commit** `Add the decodable model of the history sync preview`.

### Task 2: Lanzador de procesos

**Files:**
- Create: `Orbit/Services/HistorySync/CommandRunner.swift`
- Create: `OrbitTests/FakeCommandRunner.swift`
- Test: `OrbitTests/CommandRunnerTests.swift`

**Interfaces:**
- Produces:

```swift
nonisolated struct CommandRequest: Equatable, Sendable {
    let executable: URL
    let arguments: [String]
    let directory: URL
    let environment: [String: String]
    let timeout: Duration
}
nonisolated struct CommandResult: Equatable, Sendable { let exitCode: Int32; let stdout: Data; let stderr: Data }
nonisolated enum CommandError: Error, Equatable { case couldNotLaunch(String); case timedOut }
nonisolated protocol CommandRunning: Sendable {
    func run(_ request: CommandRequest) async throws -> CommandResult
}
nonisolated struct ProcessCommandRunner: CommandRunning { init() }

// OrbitTests
final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    var results: [Result<CommandResult, CommandError>]   // se consumen en orden
    private(set) var requests: [CommandRequest]
}
```

- `ProcessCommandRunner.run`: `Process` con `executableURL`, `arguments`, `currentDirectoryURL`, `environment` (reemplaza el entorno entero: quien llama pasa el completo), `standardInput = FileHandle.nullDevice`. Lee stdout y stderr hasta el final en dos tareas concurrentes **mientras** el proceso corre, y recién después espera la salida. Si se cancela la `Task` que llama o vence `timeout`, hace `terminate()`; el vencimiento lanza `CommandError.timedOut` y la cancelación lanza `CancellationError`. `terminate()` solo le llega al proceso directo (`uv`), no a sus hijos: tras terminar, el runner **no** espera el fin de los pipes (un nieto vivo los mantiene abiertos); cierra sus extremos de lectura y devuelve en no más de 2 s.

- [ ] **Step 1: Escribir los tests que fallan** en `CommandRunnerTests` (usan `/bin/sh`, `/bin/sleep`, `/usr/bin/head`, que existen en todo macOS):
  - `capturesExitCodeStdoutAndStderr`: `/bin/sh -c 'printf out; printf err >&2; exit 2'` → `exitCode == 2`, stdout `"out"`, stderr `"err"`.
  - `largeOutputDoesNotDeadlock`: `/bin/sh -c 'head -c 300000 /dev/zero'` → `stdout.count == 300_000`, con `timeout` de 10 s.
  - `passesDirectoryAndEnvironment`: `/bin/sh -c 'pwd; printf %s "$ORBIT_PROBE"'` en un directorio temporal con `ORBIT_PROBE=x`.
  - `stdinIsClosed`: `/bin/sh -c 'cat; echo done'` termina (no queda esperando entrada) con stdout `"done\n"`.
  - `timeoutTerminatesTheProcess`: `/bin/sleep 5` con `timeout: .milliseconds(200)` lanza `.timedOut` en menos de 2 s.
  - `cancellationTerminatesTheProcess`: cancelar la tarea que corre `/bin/sleep 5` devuelve en menos de 2 s.
  - `timeoutReturnsEvenIfAGrandchildKeepsThePipeOpen` (Review Focus 7): `/bin/sh -c 'sleep 30 & wait'` con `timeout: .milliseconds(200)` lanza `.timedOut` en menos de 3 s.
  - `missingExecutableThrowsCouldNotLaunch`: `/nonexistent/tool`.
- [ ] **Step 2: Correr y ver que fallan.**
- [ ] **Step 3: Implementar** `CommandRunner.swift` (dentro de `#if os(macOS)`) y `FakeCommandRunner`.
- [ ] **Step 4: Correr y ver que pasan.** Correr también el build de iOS.
- [ ] **Step 5: Commit** `Add a process runner with timeout and cancellation`.

### Task 3: Servicio de sync (comando y lectura del resultado)

**Files:**
- Create: `Orbit/Services/HistorySync/HistorySyncService.swift`
- Test: `OrbitTests/HistorySyncServiceTests.swift`

**Interfaces:**
- Consumes: `CommandRunning`, `CommandRequest`, `CommandResult`, `CommandError` (Task 2); `HistorySyncPreview` (Task 1).
- Produces:

```swift
nonisolated enum HistorySyncMode: Equatable, Sendable { case preview; case upload(hash: String) }

nonisolated enum HistorySyncError: Error, Equatable {
    case notConfigured                 // no hay ruta guardada
    case scriptNotFound(String)        // falta scripts/sync_orbit.py en esa carpeta
    case envFileNotFound(String)       // falta .env en esa carpeta
    case uvNotFound
    case couldNotLaunch(String)
    case timedOut
    case scriptFailed(exitCode: Int32, message: String)   // message = cola de stderr (≤ 4000 caracteres)
    case unexpectedOutput(message: String)                // código 0/2 pero stdout no es el JSON; message = cola de stderr
    var userMessage: String { get }    // texto en español para la ventana
}

nonisolated struct HistorySyncRun: Equatable, Sendable {
    let preview: HistorySyncPreview
    let hasBlockedWorkspaces: Bool     // exit code 2
}

nonisolated struct HistorySyncService: Sendable {
    static let repoPathDefaultsKey = "historySync.agentRepoPath"
    static func timeout(for mode: HistorySyncMode) -> Duration   // .preview: 120 s; .upload: 600 s
    static let uvCandidates: [String]  // las cuatro rutas del Diseño, con ~ sin expandir

    init(runner: any CommandRunning = ProcessCommandRunner(),
         repoPath: @escaping @Sendable () -> String?,
         exportFolder: URL,
         baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
         fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
         isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
         homeDirectory: String = NSHomeDirectory())

    static func arguments(for mode: HistorySyncMode) -> [String]
    func makeRequest(for mode: HistorySyncMode) throws -> CommandRequest
    static func interpret(_ result: CommandResult) throws -> HistorySyncRun
    func run(_ mode: HistorySyncMode) async throws -> HistorySyncRun   // lanza HistorySyncError, o CancellationError si se canceló
}
```

- [ ] **Step 1: Escribir los tests que fallan** en `HistorySyncServiceTests`:
  - `previewArguments`: exactamente `["run", "--env-file", ".env", "python", "-m", "scripts.sync_orbit", "--dry-run", "--json"]`.
  - `uploadArguments`: exactamente `["run", "--env-file", ".env", "python", "-m", "scripts.sync_orbit", "--json", "--yes", "0123456789abcdef"]`.
  - `argumentsNeverCarryAllowOrPurgeFlags`: en ambos modos, ningún argumento empieza con `--allow` ni es `--purge`.
  - `requestSetsDirectoryExportPathAndPath`: con `repoPath` `/tmp/agent`, `exportFolder` `/tmp/Export`, `baseEnvironment ["PATH": "/usr/bin", "HOME": "/Users/x"]` y `uv` en `/opt/homebrew/bin/uv`: `directory.path == "/tmp/agent"`, `environment["ORBIT_EXPORT_PATH"] == "/tmp/Export"`, `environment["PATH"] == "/opt/homebrew/bin:/usr/bin"`, `environment["HOME"] == "/Users/x"`, `timeout == .seconds(120)`.
  - `uploadRequestHasTheLongTimeout`: `.seconds(600)`.
  - `requestOverridesAnInheritedExportPath`: si `baseEnvironment` ya trae `ORBIT_EXPORT_PATH`, gana la de Orbit.
  - `picksTheFirstExecutableUvCandidate`: solo `~/.local/bin/uv` es ejecutable → se usa esa, con `~` expandido a `homeDirectory`.
  - `throwsNotConfigured` (ruta `nil` o solo espacios), `throwsScriptNotFound`, `throwsEnvFileNotFound`, `throwsUvNotFound`; en los cuatro casos `runner.requests` queda vacío.
  - `interpretExit0` y `interpretExit2`: stdout con el JSON del Task 1 → `HistorySyncRun` con `hasBlockedWorkspaces` `false` / `true`. stderr con texto en ambos casos se ignora.
  - `interpretExit1CarriesStderrTail`: stderr de 5000 caracteres → `.scriptFailed(exitCode: 1, message:)` con los últimos 4000.
  - `interpretOtherExitCodeIsFailure`: código 127 → `.scriptFailed(exitCode: 127, …)`.
  - `interpretGarbageOutputWithExit0`: stdout `"not json"` → `.unexpectedOutput(message: "")`.
  - `interpretExit2WithEmptyStdoutCarriesStderr` (Review Focus 6): código 2, stdout vacío, stderr `"error: failed to resolve"` → `.unexpectedOutput(message: "error: failed to resolve")`.
  - `runMapsRunnerErrors`: `CommandError.timedOut` → `.timedOut`; `.couldNotLaunch("x")` → `.couldNotLaunch("x")`.
  - `everyErrorHasASpanishUserMessage`: `userMessage` no vacío para cada caso; el de `.notConfigured` contiene `Ajustes`.
- [ ] **Step 2: Correr y ver que fallan.**
- [ ] **Step 3: Implementar** `HistorySyncService.swift` dentro de `#if os(macOS)`. `run` registra con `Logger(subsystem: "com.fran.Orbit", category: "HistorySync")` solo el modo (sin el hash), el código de salida y la duración; nunca stdout ni stderr.
- [ ] **Step 4: Correr y ver que pasan.** Build de iOS.
- [ ] **Step 5: Commit** `Add the history sync service: command, environment and result`.

### Task 4: Máquina de estados

**Files:**
- Create: `Orbit/Services/HistorySync/HistorySyncModel.swift`
- Test: `OrbitTests/HistorySyncModelTests.swift`

**Interfaces:**
- Consumes: `HistorySyncService`, `HistorySyncMode`, `HistorySyncRun`, `HistorySyncError` (Task 3); `FakeCommandRunner` (Task 2).
- Produces:

```swift
@Observable final class HistorySyncModel {
    enum State: Equatable {
        case idle
        case loadingPreview
        case preview(HistorySyncPreview)
        case uploading(HistorySyncPreview)
        case uploaded(HistorySyncRun)
        case failed(HistorySyncError, duringUpload: Bool)
    }
    private(set) var state: State

    init(service: HistorySyncService, refreshOrbit: @escaping () -> Void)

    func loadPreview()            // refreshOrbit(), luego service.run(.preview) en una Task que guarda el modelo
    func upload()                 // solo desde .preview con canUpload; usa el hash de ESA vista previa
    func cancel()                 // cancela la vista previa en curso y deja .idle; no hace nada durante .uploading
    func waitUntilSettled() async // para los tests: espera a que termine la Task en curso
    var canUpload: Bool { get }
    var canClose: Bool { get }    // false solo en .uploading
    static let uploadFailureText: String   // el texto exacto de la decisión 7
}
```

- El modelo es dueño de sus tareas: `loadPreview()` y `upload()` son síncronos y lanzan una `Task` no estructurada que el modelo guarda. Así `cancel()` puede cancelarla, y la subida **no** se cancela si la vista desaparece.
- Un `CancellationError` nunca se muestra: el estado queda en `.idle`.

- [ ] **Step 1: Escribir los tests que fallan** en `HistorySyncModelTests` (servicio real con `FakeCommandRunner`, `fileExists` e `isExecutable` siempre `true`; cada test llama a `waitUntilSettled()` antes de comprobar el estado):
  - `loadPreviewRefreshesOrbitFirst`: `refreshOrbit` se llamó una vez y antes del primer `request` del runner.
  - `loadPreviewEndsInPreview` y `canUpload == true`.
  - `previewWithPendingInboxCannotUpload`.
  - `uploadSendsTheHashOfTheShownPreview`: el segundo `request` termina en `["--json", "--yes", "0123456789abcdef"]`.
  - `uploadDoesNotRefreshOrbit`: `refreshOrbit` sigue en una llamada tras `upload()`.
  - `uploadExit0EndsInUploaded` con `hasBlockedWorkspaces == false`.
  - `uploadExit2EndsInUploadedWithBlocked` (Review Focus 4): estado `.uploaded` con `hasBlockedWorkspaces == true`, no `.failed`.
  - `uploadExit1EndsInFailedDuringUpload`: `.failed(.scriptFailed(exitCode: 1, …), duringUpload: true)`.
  - `uploadIsIgnoredOutsidePreview`: desde `.idle`, `.failed` y `.uploaded`, `upload()` no agrega `requests`.
  - `uploadIsIgnoredWhenCanUploadIsFalse`.
  - `failedPreviewCanBeRetried`: `.failed(…, duringUpload: false)` → `loadPreview()` → `.preview`.
  - `canCloseIsFalseOnlyWhileUploading`.
  - `secondLoadPreviewWhileLoadingIsIgnored`: una sola corrida.
  - `cancelDuringPreviewEndsIdle`: con un runner que no devuelve hasta ser cancelado, `cancel()` deja `.idle`, sin `.failed`.
  - `cancelDuringUploadDoesNothing`: el estado sigue en `.uploading` y la corrida termina normalmente.
  - `uploadTimeoutEndsInFailedDuringUpload`: `.failed(.timedOut, duringUpload: true)`.
  - `uploadFailureTextNeverClaimsNothingWasWritten`: `uploadFailureText` es exactamente el texto de la decisión 7.
- [ ] **Step 2: Correr y ver que fallan.**
- [ ] **Step 3: Implementar** `HistorySyncModel.swift` dentro de `#if os(macOS)`.
- [ ] **Step 4: Correr y ver que pasan.** Build de iOS.
- [ ] **Step 5: Commit** `Add the history sync state machine`.

### Task 5: Ventana, ajustes y entradas

**Files:**
- Create: `Orbit/Views/HistorySync/HistorySyncSheet.swift`
- Create: `Orbit/Views/Settings/HistorySyncSettingsView.swift`
- Modify: `Orbit/App/AppActions.swift` (nueva señal)
- Modify: `Orbit/App/OrbitCommands.swift` (ítem de menú en el grupo de Archivo, tras "New Workspace", con un `Divider()` antes)
- Modify: `Orbit/Views/CommandPalette/CommandRegistry.swift` (comando nuevo, solo macOS)
- Modify: `Orbit/Views/RootSplitView.swift` (`.sheet` junto al de la paleta, solo macOS)
- Modify: `Orbit/Views/Sidebar/SidebarView.swift` (`SidebarFooter`: botón con ícono a la derecha, solo macOS)
- Modify: `Orbit/OrbitApp.swift` (`ThemeSettingsView`: agregar `HistorySyncSettingsView()` al `Form`)
- Modify: `integrations/README.md` (sección nueva)
- Test: `OrbitTests/HistorySyncEntryPointsTests.swift`

**Interfaces:**
- Consumes: `HistorySyncModel` (Task 4), `HistorySyncService.repoPathDefaultsKey` (Task 3).
- Produces: `AppActions.showHistorySync: Bool`; `struct HistorySyncSheetHost: View` (crea y retiene el modelo); `struct HistorySyncSheet: View { init(model: HistorySyncModel) }`; `struct HistorySyncSettingsView: View`.

- [ ] **Step 1: Escribir el test que falla** `HistorySyncEntryPointsTests.paletteOffersTheSyncCommand`: `CommandRegistry.build(query: "", …)` incluye un comando con título `Sincronizar historial…` cuya acción deja `appActions.showHistorySync == true`; con `query: "sinc"` también aparece; con `query: "board"` no.
- [ ] **Step 2: Correr y ver que falla.**
- [ ] **Step 3: Agregar la señal y las entradas.** `AppActions.showHistorySync` (con su comentario, como las demás señales). Menú: `Button("Sincronizar historial…") { actions.showHistorySync = true }`, sin atajo. Paleta: ícono `arrow.triangle.2.circlepath`, subtítulo `Historial de clientes → Neon`. Pie de la barra lateral: botón con el mismo ícono, `.buttonStyle(.plain)`, `help("Sincronizar historial…")`; `SidebarFooter` recibe la acción como cierre.
- [ ] **Step 4: Implementar `HistorySyncSettingsView`.** Sección "Historial de clientes" con la ruta actual (o "Sin configurar"), un botón "Elegir carpeta…" (`NSOpenPanel`, solo carpetas) y "Quitar". Guarda en `@AppStorage(HistorySyncService.repoPathDefaultsKey)`. Debajo, en `Nocturne.Font_.meta`: "Carpeta del repo del agente de mails. Orbit corre su script de sync; las credenciales quedan en el .env de esa carpeta."
- [ ] **Step 5: Implementar `HistorySyncSheet`** según "Qué muestra la ventana". El modelo vive en un `@State` de una vista contenedora propia de la hoja (`HistorySyncSheetHost`, en el mismo archivo), creado una sola vez por presentación; **no** se instancia dentro del cierre de `.sheet` de `RootSplitView`, que se re-evalúa en cada render. Se crea con `HistorySyncService(repoPath: { UserDefaults.standard.string(forKey: HistorySyncService.repoPathDefaultsKey) }, exportFolder: InboxSync.shared.exporter.exportURL.deletingLastPathComponent())` y `refreshOrbit: { InboxSync.shared.importNow() }`. `.onAppear { model.loadPreview() }`; `.interactiveDismissDisabled(!model.canClose)`; el botón "Cerrar" (con `.keyboardShortcut(.cancelAction)`) va `.disabled(!model.canClose)`; `.onDisappear { model.cancel() }`. Las listas de filas se iteran por índice (`Array(rows.enumerated())`, `id: \.offset`). En `.failed(_, duringUpload: true)` se muestra `HistorySyncModel.uploadFailureText` y debajo el `userMessage` del error. "Subir" lleva `.keyboardShortcut(.defaultAction)` solo si `model.canUpload`. Las notas `client_note` se muestran completas y seleccionables (`.textSelection(.enabled)`).
- [ ] **Step 6: Correr la suite completa** (`-only-testing:OrbitTests`) y el build de iOS. Esperado: todo pasa.
- [ ] **Step 7: Verificación manual, sin subir.** Correr la app desde Xcode, elegir en Ajustes la carpeta del repo del agente, abrir "Sincronizar historial…" por las tres entradas y comprobar: aparece el host y los workspaces; los conteos coinciden con los de `uv run --env-file .env python -m scripts.sync_orbit --dry-run --json` corrido a mano; las tareas sin nota figuran como "No copiadas"; cerrar durante la carga termina el proceso (`pgrep -f scripts.sync_orbit` no devuelve nada); con la carpeta sin configurar aparece el mensaje que manda a Ajustes. **No tocar "Subir"**: eso lo prueba Fran, o se hace con su OK explícito.
- [ ] **Step 8: Documentar** en `integrations/README.md` una sección "History sync button": qué corre, que la carpeta se elige en Ajustes, que Orbit fija `ORBIT_EXPORT_PATH`, que no lee el `.env` ni pasa flags `--allow-*`, los tres códigos de salida, y que `uv run` (sin `--frozen`) puede actualizar `.venv` o `uv.lock` del repo del agente, igual que al correrlo a mano.
- [ ] **Step 9: Commit** `Add the "Sincronizar historial" sheet, its setting and entry points`.

---

## Decisiones tomadas en revisión

- **No se agrega `--frozen` al comando de `uv`.** El comando lo fijó Fran; que `uv run` pueda tocar `.venv` o `uv.lock` es el mismo comportamiento que al correrlo a mano. Queda documentado en el README.
- **No se manda SIGKILL ni se mata el grupo de procesos.** Al vencer o cancelar, Orbit termina `uv` y deja de esperar. Si el hijo Python siguiera vivo, en vista previa no escribe nada y en "Subir" la ventana ya avisa que el estado es desconocido.

## Fuera de alcance

- Pasar `--allow-*` o `--purge` desde Orbit (se resuelve en la terminal).
- Sync automático sin botón y credenciales en el Llavero (INT-3).
- Versión para iOS.
- Cualquier cambio en el repo del agente de mails.
