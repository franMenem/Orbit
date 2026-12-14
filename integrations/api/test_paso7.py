"""
Orbit API — Paso 7a: leer lo que ya está en Orbit
=================================================

Correlos con:
    uv run python test_paso7.py

Orbit exporta TODAS sus issues a un archivo (lo escribe Orbit, nosotros solo
lo leemos):
    ~/Library/Application Support/Orbit/Export/issues.json
Es una LISTA de issues. Cada una tiene, entre otros, un "code" (ej. "ORB-12").

bandeja.py
  - EXPORT: constante con la ruta de ese archivo (al lado de BANDEJA).

main.py
  - EXPORT importado de bandeja.py (los tests lo reemplazan con main.EXPORT,
    igual que main.BANDEJA).
  - GET /issues: devuelve la lista que hay en EXPORT. Si el archivo no
    existe todavía, [].
  - GET /issues/pendientes: lo que antes hacía GET /issues (lo que hay en la
    bandeja). Los tests del paso 3 en test_main.py ya apuntan acá.
  - GET /issues/{code}: devuelve la issue con ese code. Sin importar
    mayúsculas: "orb-2" encuentra "ORB-2". Si no existe: 404.
  - OJO con el orden: /issues/pendientes y /issues/{code} se parecen.
    Corré los tests y, si "pendientes" te devuelve un 404, leé la sección
    "El orden importa" de la doc.
"""

import json
import tempfile
from pathlib import Path

from fastapi.testclient import TestClient

from orbit_api import main

ISSUE_1 = {
    "code": "ORB-1",
    "title": "Revisar la configuración",
    "project": "Orbit",
    "details": "",
    "solution": "",
    "status": "todo",
    "priority": 2,
    "due_date": None,
    "labels": ["api"],
    "created_at": "2026-11-06T09:00:00Z",
    "updated_at": "2026-11-06T09:00:00Z",
}
ISSUE_2 = {
    "code": "ORB-2",
    "title": "Arreglar el login",
    "project": "Orbit",
    "details": "",
    "solution": "",
    "status": "inProgress",
    "priority": 3,
    "due_date": "2026-11-10",
    "labels": ["bug"],
    "created_at": "2026-11-06T10:00:00Z",
    "updated_at": "2026-11-06T10:30:00Z",
}


def nueva_carpeta():
    return Path(tempfile.mkdtemp())


def exportar(issues):
    """Simula lo que hace Orbit: escribe la lista en un issues.json temporal."""
    main.EXPORT = nueva_carpeta() / "issues.json"
    main.EXPORT.write_text(json.dumps(issues, ensure_ascii=False), encoding="utf-8")


main.BANDEJA = nueva_carpeta()  # nunca la bandeja real
main.EXPORT = nueva_carpeta() / "no-existe.json"  # nunca el export real
client = TestClient(main.app)


def test_get_sin_export_devuelve_lista_vacia():
    main.EXPORT = nueva_carpeta() / "todavia" / "issues.json"
    respuesta = client.get("/issues")
    assert respuesta.status_code == 200
    assert respuesta.json() == []


def test_get_devuelve_lo_que_exporto_orbit():
    exportar([ISSUE_1, ISSUE_2])
    assert client.get("/issues").json() == [ISSUE_1, ISSUE_2]


def test_get_por_codigo():
    exportar([ISSUE_1, ISSUE_2])
    respuesta = client.get("/issues/ORB-2")
    assert respuesta.status_code == 200
    assert respuesta.json() == ISSUE_2


def test_get_por_codigo_sin_importar_mayusculas():
    exportar([ISSUE_1, ISSUE_2])
    assert client.get("/issues/orb-2").json()["code"] == "ORB-2"


def test_get_codigo_inexistente_da_404():
    exportar([ISSUE_1, ISSUE_2])
    assert client.get("/issues/ORB-99").status_code == 404


def test_get_codigo_sin_export_da_404():
    main.EXPORT = nueva_carpeta() / "issues.json"
    assert client.get("/issues/ORB-1").status_code == 404


def test_pendientes_sigue_funcionando():
    main.BANDEJA = nueva_carpeta()
    client.post("/issues", json={"title": "A", "project": "P"})
    respuesta = client.get("/issues/pendientes")
    assert respuesta.status_code == 200, "¿Se la está comiendo /issues/{code}?"
    assert len(respuesta.json()) == 1


if __name__ == "__main__":
    test_get_sin_export_devuelve_lista_vacia()
    test_get_devuelve_lo_que_exporto_orbit()
    test_get_por_codigo()
    test_get_por_codigo_sin_importar_mayusculas()
    test_get_codigo_inexistente_da_404()
    test_get_codigo_sin_export_da_404()
    test_pendientes_sigue_funcionando()
    print("¡Paso 7a completo! 🎉")
