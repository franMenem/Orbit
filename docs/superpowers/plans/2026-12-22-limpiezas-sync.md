# Limpiezas tras INT-2 — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tres arreglos chicos que quedaron de INT-2: el resumen posterior a "Subir" en pasado, el mensaje roto de `scripts/install.sh`, y dejar el plan de INT-2 dentro del repo.

**Architecture:** Sin cambios de diseño. Un texto nuevo en el helper puro de la ventana de sync, dos líneas en un script de shell y un commit de documentación.

**Tech Stack:** SwiftUI, Swift Testing, bash (el `/bin/bash` 3.2 de macOS).

**Spec:** pedido de Fran del 22/12/2026 ("hacé las limpiezas chicas") + este documento. Parte de `main` en `dddb9f9`, ya pusheado.

## Hechos verificados (22/12/2026)

- Tras subir, la ventana muestra `Se agregan 0 · Cambian 0 · Se borran 0 · Sin cambios 17` (captura de Fran). Ese texto sale de `HistorySyncSheetText.counts(_:)` (`Orbit/Views/HistorySync/HistorySyncSheetText.swift:66`), que usan **dos** lugares de `HistorySyncSheet.swift`: la línea de conteos de cada workspace en la vista previa (correcto en presente) y el resumen de `uploaded(_:)` (línea 120, el que hay que cambiar).
- `scripts/install.sh:19` es `echo "📦 Installing to $DEST…"`. Al correrlo imprimió `📦 Installing to ��`: bash 3.2 toma los primeros bytes de `…` como parte del nombre de la variable, que entonces queda vacía. La instalación en sí funcionó. La línea 11 (`$SCHEME (Release)…`) no tiene el problema porque a `$SCHEME` le sigue un espacio.
- En ese mismo script, `set -e` no frena una compilación fallida: el estado de `xcodebuild … | grep … | grep -v …` (líneas 12-17) es el del último `grep`. Si el build falla, el script sigue, borra `/Applications/Orbit.app` (línea 20) y copia lo que haya en `/tmp/orbit-release` de una corrida anterior, o falla en el `cp` y deja la máquina sin la app.
- `docs/superpowers/plans/` ya tiene dos planes versionados (`2026-12-17-notificaciones.md`, `2026-12-18-inbox-y-pulido.md`). El de INT-2 (`2026-12-22-sincronizar-historial.md`) está sin commitear.

## Global Constraints

- No editar `Orbit.xcodeproj/project.pbxproj`.
- Código, comentarios y datos de prueba en inglés; los textos de la interfaz en español, exactos.
- Texto nuevo, exacto: `Agregadas N · Cambiadas N · Borradas N · Sin cambios N`.
- El texto de la vista previa no cambia: `Se agregan N · Cambian N · Se borran N · Sin cambios N`.
- No correr `scripts/install.sh` (borra y reemplaza la app instalada), ni `uv`, ni el script de sync, ni abrir la app.
- `git add` con rutas explícitas. Sin push: lo decide Fran al final.
- Rama: `sync-cleanups`, desde `main` (`dddb9f9`).
- Tests: `xcodebuild test -project Orbit.xcodeproj -scheme Orbit -destination 'platform=macOS' -only-testing:OrbitTests`. Build de iOS: `xcodebuild build -project Orbit.xcodeproj -scheme Orbit -destination 'generic/platform=iOS Simulator'`.
- Commits con el trailer de coautoría que indique la sesión del agente que commitea.

## Review Focus

1. Que el cambio a pasado no se cuele en la vista previa (ahí las tareas todavía no se subieron). Test en Task 1.
2. Que el arreglo de `install.sh` no rompa el caso normal: con un build exitoso el script tiene que seguir instalando. Verificación en Task 2.
3. Que al commitear el plan de INT-2 no entre al repo público nada privado (rutas de esta máquina, nombres de clientes, host real). Verificación en Task 3.

---

### Task 1: Resumen en pasado después de subir

**Files:**
- Modify: `Orbit/Views/HistorySync/HistorySyncSheetText.swift` (función nueva junto a `counts(_:)`)
- Modify: `Orbit/Views/HistorySync/HistorySyncSheet.swift:120` (dentro de `uploaded(_:)`)
- Test: `OrbitTests/HistorySyncSheetTextTests.swift`

**Interfaces:**
- Produces: `static func uploadedCounts(_ counts: HistorySyncPreview.Counts) -> String` en `HistorySyncSheetText`.

- [ ] **Step 1: Escribir el test que falla** `uploadedCountsLineIsInThePastTense`: con `Counts(insert: 1, update: 2, delete: 3, unchanged: 4)`, `HistorySyncSheetText.uploadedCounts(counts) == "Agregadas 1 · Cambiadas 2 · Borradas 3 · Sin cambios 4"`. En el mismo test, comprobar que `HistorySyncSheetText.counts(counts)` sigue siendo `"Se agregan 1 · Cambian 2 · Se borran 3 · Sin cambios 4"` (Review Focus 1).
- [ ] **Step 2: Correr y ver que falla** (`-only-testing:OrbitTests/HistorySyncSheetTextTests`). Esperado: no compila, falta `uploadedCounts`.
- [ ] **Step 3: Implementar** `uploadedCounts(_:)` y usarla en `uploaded(_:)` en lugar de `counts(run.preview.totals)`. El uso de `counts(_:)` en la sección de cada workspace no se toca.
- [ ] **Step 4: Correr la suite completa y el build de iOS.** Esperado: todo pasa, sin warnings nuevos.
- [ ] **Step 5: Commit** `Report the uploaded totals in the past tense`.

### Task 2: `scripts/install.sh`

**Files:**
- Modify: `scripts/install.sh`

- [ ] **Step 1: Arreglar el mensaje.** Línea 19: `echo "📦 Installing to ${DEST}…"`. Por coherencia, línea 11: `echo "🔨 Building ${SCHEME} (Release)…"`.
- [ ] **Step 2: Frenar si el build falla.** Tras `set -e` (línea 4) agregar `set -o pipefail`, para que un `xcodebuild` fallido corte el script antes del `rm -rf`. Para que ese corte no sea mudo (un fallo sin ninguna línea `error:` ni `BUILD FAILED`), cerrar el pipeline del build con `|| { echo "❌ Build failed" >&2; exit 1; }`. Antes del build, borrar el producto de una corrida anterior con `rm -rf "$APP"` (está en `/tmp/orbit-release`, no es la app instalada), para que una app vieja no pase por nueva. Además, entre el build y la línea de "Installing", comprobar que el build dejó la app: si `[ ! -d "$APP" ]`, imprimir `❌ Build did not produce ${APP}` por stderr y salir con 1.
- [ ] **Step 3: Verificar sin instalar.** No se corre el script real. Todo con `/bin/bash` (el 3.2 del sistema):
  - Sintaxis: `/bin/bash -n scripts/install.sh`.
  - Mensaje. El bug solo aparece con un locale UTF-8, así que se fija: `LC_ALL=en_US.UTF-8 /bin/bash -c 'DEST="/Applications/Orbit.app"; echo "Installing to ${DEST}…"'` imprime `Installing to /Applications/Orbit.app…`. Como control, el mismo comando con `$DEST…` (sin llaves) tiene que imprimir basura en lugar de la ruta; si imprime bien, la prueba no está midiendo nada y hay que reportarlo.
  - Corte por build fallido: `/bin/bash -c 'set -e; set -o pipefail; false | cat; echo NOT_REACHED'` no imprime `NOT_REACHED` y sale con 1. Control: sin `set -o pipefail` sí lo imprime.
  - Caso normal (Review Focus 2): `/bin/bash -c 'set -e; set -o pipefail; echo "** BUILD SUCCEEDED **" | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | grep -v "^ *warning:"; echo REACHED'` imprime `REACHED`.
  - Que el script quedó con los cambios: `grep -n '^set -o pipefail' scripts/install.sh` y `grep -n '\${DEST}…\|Build failed\|Build did not produce' scripts/install.sh` devuelven las líneas esperadas; `grep -n '\${SCHEME}' scripts/install.sh` también. Por número de línea, `Build failed` y `Build did not produce` tienen que quedar **antes** de `rm -rf "$DEST"`, y `rm -rf "$APP"` antes de `xcodebuild`.
- [ ] **Step 4: Commit** `Fix the install script's message and stop it on a failed build`.

### Task 3: Versionar los planes

**Files:**
- Add: `docs/superpowers/plans/2026-12-22-sincronizar-historial.md`
- Add: `docs/superpowers/plans/2026-12-22-limpiezas-sync.md`

- [ ] **Step 1: Revisar que no haya nada privado** en los dos archivos, buscando rutas del usuario de esta máquina, su correo, hosts reales de la base y la carpeta del repo del agente. El comando está en `Task 3 — comando de control`, al final de este documento. Coincidencias admitidas, y solo estas:
  - el host de ejemplo `example-host.neon.tech` y el sufijo genérico `.neon.tech`;
  - la ruta de ejemplo `/Users/x` (un dato de test del plan de INT-2);
  - las líneas de este mismo plan que nombran los patrones buscados (este Step y la sección del comando).

  Cualquier otra coincidencia (una ruta real bajo el directorio de usuario, un correo, un host `ep-….neon.tech`): frenar y reportar sin commitear.

  El comando no escribe el nombre de usuario ni el de la carpeta como literales (usa `$(id -un)` y una clase de caracteres), para que este plan no los publique. Como no puede buscar nombres de clientes, además hay que **leer los dos archivos enteros** y confirmar que los únicos nombres de cliente son los inventados (`Acme Robotics`, `Globex`).
- [ ] **Step 2: Commit** de los dos archivos, por ruta: `Add the history sync plan and its cleanup plan`.

---

## Decisiones tomadas

- **El plan se commitea.** Es la convención de este repo (los dos planes anteriores están versionados) y el documento no tiene datos privados; el Step 1 de Task 3 lo comprueba antes.
- **El corte por build fallido en `install.sh` es un agregado** que no estaba en el pedido original. Entra porque el mismo script, hoy, borra la app instalada aunque el build falle. Si Fran no lo quiere, se saca el Step 2 de Task 2 y el resto no cambia.
- **La rama `history-sync-button` ya está borrada** (estaba fusionada a `main`); no es parte de este plan.
- **Al terminar, `sync-cleanups` se fusiona a `main`** con `git merge --no-ff` (como las ramas anteriores) y se borra. Sin push: eso lo decide Fran.

## Fuera de alcance

- Cualquier otro texto de la ventana de sync.
- INT-3 y el repo del agente de mails.
- Push a origin.

## Task 3 — comando de control

```bash
grep -n -i "/Users/\|$(id -un)\|@gmail\|neon\.tech\|Progr[a]macion" docs/superpowers/plans/2026-12-22-sincronizar-historial.md docs/superpowers/plans/2026-12-22-limpiezas-sync.md
```
