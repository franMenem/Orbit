"""
bandeja.py: lo único que sabe hablar con Orbit a través de archivos.

Python no puede tocar la base de datos de Orbit, así que se comunican con
archivos dentro de ~/Library/Application Support/Orbit/:

    Python (esta API / el script)                      Orbit (app macOS)
    ─────────────────────────────                      ─────────────────
    ESCRIBE un .json por orden  ──►  Inbox/  ──────►   la vigila en vivo,
                                      (bandeja)         aplica la orden y
                                                        borra el archivo
                                      Inbox/Failed/ ◄── los archivos malos
    LEE (nunca escribe)         ◄──  Export/issues.json ◄── Orbit escribe un
                                                        snapshot de todas sus
                                                        issues ~1 s después
                                                        de cualquier cambio

Tipos de orden que se dejan en la bandeja:
  - crear:  el dict de una issue nueva.
  - editar / borrar: {"action": "update" | "delete", "code": ...}.

Este módulo solo conoce archivos: no sabe nada de HTTP. Cuando algo no existe
devuelve None y es main.py quien decide qué código de estado responder.

Todas las funciones reciben la carpeta/archivo como parámetro (en vez de leer
BANDEJA / EXPORT adentro) para que los tests puedan pasarles carpetas
temporales y nunca toquen la bandeja real.
"""

import json
import pathlib as pl
import uuid

# Carpeta donde Orbit mira las órdenes nuevas.
BANDEJA = pl.Path.home() / "Library" / "Application Support" / "Orbit" / "Inbox"
# Snapshot de las issues de Orbit. Solo lectura desde acá.
EXPORT = (
    pl.Path.home()
    / "Library"
    / "Application Support"
    / "Orbit"
    / "Export"
    / "issues.json"
)


def escribir_en_bandeja(datos, carpeta):
    """Escribe un dict como `<id>.json` en la bandeja y lo devuelve con su `id`.

    Sirve para cualquier orden (crear, editar, borrar).
    - datos: dict a escribir (se le agrega la clave "id", se modifica en el lugar).
    - carpeta: Path de la bandeja donde dejar el archivo.
    Devuelve el mismo dict, ya con el "id" (un UUID nuevo).
    """
    datos["id"] = str(uuid.uuid4())
    # parents=True crea también las carpetas de arriba; exist_ok=True evita el
    # error si ya existe (la segunda vez que escribimos siempre va a existir).
    carpeta.mkdir(exist_ok=True, parents=True)
    p = carpeta / f"{datos['id']}.json"

    # Escritura atómica: Orbit vigila la carpeta en vivo y no puede leer un
    # archivo a medio escribir. Escribimos primero un ".tmp" (que no matchea
    # "*.json", así que Orbit lo ignora) y recién cuando está completo lo
    # renombramos a ".json" de un solo paso.
    provisorio = p.with_suffix(".tmp")

    # ensure_ascii=False + utf-8: guarda los acentos y la ñ tal cual, en vez de
    # escaparlos como \u00e1 (barra, u y números).
    provisorio.write_text(json.dumps(datos, ensure_ascii=False), encoding="utf-8")
    provisorio.replace(p)

    return datos


def guardar_en_bandeja(issue, carpeta):
    """Deja en la bandeja la orden para crear una issue nueva.

    - issue: un NewIssue (Pydantic) ya validado.
    - carpeta: Path de la bandeja.
    Devuelve el dict escrito, con su "id".
    """
    # mode="json" convierte fechas y enums a tipos que json.dumps entiende
    # (la date pasa a "2026-11-06", el enum a su valor). Sin esto, json.dumps falla.
    issue_dict = issue.model_dump(mode="json")

    return escribir_en_bandeja(issue_dict, carpeta)


def get_all_issues(archivo):
    """Lee todas las issues del export de Orbit.

    - archivo: Path de `Export/issues.json`.
    Devuelve la lista de issues (dicts), o [] si el export todavía no existe
    (por ejemplo, si Orbit nunca generó el snapshot).
    """
    todos_los_issues = []
    if archivo.exists():
        todos_los_issues = json.loads(archivo.read_text(encoding="utf-8"))
    return todos_los_issues


def get_issue_pendientes(carpeta) -> list:
    """Lista las órdenes que están en la bandeja esperando que Orbit las aplique.

    - carpeta: Path de la bandeja.
    Devuelve una lista de dicts (uno por cada `.json`), o [] si la carpeta no existe.
    """
    issues_pendientes = []
    if carpeta.exists():
        # "*.json" ignora los ".tmp" (escrituras a medio hacer) y la carpeta Failed.
        for archivo in carpeta.glob("*.json"):
            # read_text devuelve un string; json.loads lo convierte en dict.
            issues_pendientes.append(json.loads(archivo.read_text(encoding="utf-8")))
    return issues_pendientes


def get_issue(archivo, code):
    """Busca una issue por su código en el export de Orbit.

    - archivo: Path de `Export/issues.json`.
    - code: código a buscar (ej. "ORB-1"); no distingue mayúsculas.
    Devuelve el dict de la issue o None si no existe.
    """
    for ticket in get_all_issues(archivo):
        # .lower() en ambos lados: en la URL alguien puede escribir "orb-1"
        # aunque Orbit lo guarde como "ORB-1".
        if ticket["code"].lower() == code.lower():
            return ticket
    return None


def update_issue(code, cambios, archivo_export, carpeta_bandeja):
    """Deja en la bandeja la orden para editar una issue que ya existe en Orbit.

    - code: código de la issue (ej. "orb-1").
    - cambios: dict solo con los campos a cambiar.
    - archivo_export: Path de `Export/issues.json`, para comprobar que existe.
    - carpeta_bandeja: Path de la bandeja.
    Devuelve la orden escrita (con "id") o None si el código no existe (no escribe nada).
    """
    ticket = get_issue(archivo_export, code)
    if ticket is None:
        return None
    # Usamos ticket["code"] y no el `code` recibido: Orbit busca por el código
    # exacto que él tiene ("ORB-1"), aunque la URL diga "orb-1".
    orden = {"action": "update", "code": ticket["code"], **cambios}
    return escribir_en_bandeja(orden, carpeta_bandeja)


def delete_issue(code, archivo_export, carpeta_bandeja):
    """Deja en la bandeja la orden para borrar una issue que existe en Orbit.

    - code: código de la issue (no distingue mayúsculas).
    - archivo_export: Path de `Export/issues.json`, para comprobar que existe.
    - carpeta_bandeja: Path de la bandeja.
    Devuelve la orden escrita (con "id") o None si el código no existe (no escribe nada).
    """
    ticket = get_issue(archivo_export, code)
    if ticket is None:
        return None
    # Mismo motivo que en update_issue: mandamos el código como lo tiene Orbit.
    orden = {"action": "delete", "code": ticket["code"]}
    return escribir_en_bandeja(orden, carpeta_bandeja)
