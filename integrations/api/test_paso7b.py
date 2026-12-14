"""
Orbit API — Paso 7b: editar y borrar issues que ya están en Orbit
=================================================================

Correlos con:
    uv run python test_paso7b.py

Python no puede tocar la base de Orbit: le deja un COMANDO en la bandeja y
Orbit lo aplica (en ~1 segundo). Por eso estos endpoints responden 202
(Accepted = "recibido, se va a aplicar"), no 200.

models.py
  - IssueUpdate: los mismos campos que NewIssue (salvo id), TODOS opcionales
    con default None. title, si viene, no puede ser "".

bandeja.py
  - Una función que escriba CUALQUIER dict en la bandeja: le agrega un "id"
    nuevo, escribe atómico (.tmp + replace) y devuelve el dict con el id.
    guardar_en_bandeja pasa a usarla (así no repetís la escritura).

main.py
  - PATCH /issues/{code}  (body: IssueUpdate)
      * Si el code no está en el export: 404 y no escribe nada.
      * Manda SOLO los campos que vinieron en el body (si no mandan "title",
        el comando no lleva "title"). Ojo: "due_date": null SÍ viene (es
        "borrale la fecha") y tiene que estar en el comando.
      * Body vacío ({}): 422 y no escribe nada.
      * Escribe en la bandeja: {"action": "update", "code": <code de Orbit>,
        ...los campos} y responde 202 con eso (incluye el "id").
      * <code de Orbit> = el que tiene la issue en el export ("ORB-1"), aunque
        la URL diga "orb-1".
  - DELETE /issues/{code}
      * Si el code no está en el export: 404 y no escribe nada.
      * Escribe {"action": "delete", "code": <code de Orbit>} y responde 202
        con eso (incluye el "id").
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
    "due_date": "2026-11-20",
    "labels": ["api"],
    "created_at": "2026-11-06T09:00:00Z",
    "updated_at": "2026-11-06T09:00:00Z",
}


def nueva_carpeta():
    return Path(tempfile.mkdtemp())


def preparar():
    """Export de mentira con ISSUE_1 y bandeja vacía, las dos temporales."""
    main.EXPORT = nueva_carpeta() / "issues.json"
    main.EXPORT.write_text(json.dumps([ISSUE_1], ensure_ascii=False), encoding="utf-8")
    main.BANDEJA = nueva_carpeta()


def archivos_en_bandeja():
    return list(main.BANDEJA.glob("*.json"))


def leer_comando(datos):
    archivo = main.BANDEJA / f"{datos['id']}.json"
    return json.loads(archivo.read_text(encoding="utf-8"))


main.BANDEJA = nueva_carpeta()  # nunca la bandeja real
main.EXPORT = nueva_carpeta() / "no-existe.json"  # nunca el export real
client = TestClient(main.app)


# ------------------------------------------------------------------ PATCH


def test_patch_escribe_un_comando_update():
    preparar()
    respuesta = client.patch("/issues/ORB-1", json={"status": "done"})
    assert respuesta.status_code == 202
    datos = respuesta.json()
    assert datos["action"] == "update"
    assert datos["code"] == "ORB-1"
    assert datos["status"] == "done"
    assert len(datos["id"]) == 36
    assert set(datos) == {"action", "id", "code", "status"}, (
        f"Solo tiene que mandar lo que vino en el body, y mandó: {sorted(datos)}"
    )
    assert leer_comando(datos) == datos, "El archivo tiene que ser igual a la respuesta"


def test_patch_usa_el_codigo_de_orbit():
    preparar()
    datos = client.patch("/issues/orb-1", json={"priority": 4}).json()
    assert datos["code"] == "ORB-1"


def test_patch_varios_campos():
    preparar()
    cambios = {
        "title": "Revisar la config de nuevo",
        "priority": 4,
        "labels": ["api", "urgente"],
        "due_date": "2026-12-01",
    }
    datos = client.patch("/issues/ORB-1", json=cambios).json()
    for campo, valor in cambios.items():
        assert datos[campo] == valor, f"{campo} no llegó bien"


def test_patch_due_date_null_se_manda():
    preparar()
    datos = client.patch("/issues/ORB-1", json={"due_date": None}).json()
    assert "due_date" in datos, "due_date: null significa 'borrale la fecha'"
    assert datos["due_date"] is None


def test_patch_codigo_inexistente_da_404_y_no_escribe():
    preparar()
    respuesta = client.patch("/issues/ORB-99", json={"status": "done"})
    assert respuesta.status_code == 404
    assert archivos_en_bandeja() == []


def test_patch_invalido_da_422_y_no_escribe():
    preparar()
    assert (
        client.patch("/issues/ORB-1", json={"status": "urgentisimo"}).status_code == 422
    )
    assert client.patch("/issues/ORB-1", json={"title": ""}).status_code == 422
    assert client.patch("/issues/ORB-1", json={"priority": 9}).status_code == 422
    assert archivos_en_bandeja() == []


def test_patch_vacio_da_422_y_no_escribe():
    preparar()
    assert client.patch("/issues/ORB-1", json={}).status_code == 422
    assert archivos_en_bandeja() == []


# ----------------------------------------------------------------- DELETE


def test_delete_escribe_un_comando_delete():
    preparar()
    respuesta = client.delete("/issues/orb-1")
    print(respuesta.status_code)
    print(respuesta.json())
    assert respuesta.status_code == 202
    datos = respuesta.json()
    assert datos["action"] == "delete"
    assert datos["code"] == "ORB-1"
    assert set(datos) == {"action", "id", "code"}
    assert leer_comando(datos) == datos


def test_delete_codigo_inexistente_da_404_y_no_escribe():
    preparar()
    assert client.delete("/issues/ORB-99").status_code == 404
    assert archivos_en_bandeja() == []


# ---------------------------------------------------- lo de antes, intacto


def test_post_sigue_igual():
    preparar()
    datos = client.post("/issues", json={"title": "A", "project": "P"}).json()
    assert "action" not in datos
    assert leer_comando(datos) == datos


if __name__ == "__main__":
    test_patch_escribe_un_comando_update()
    test_patch_usa_el_codigo_de_orbit()
    test_patch_varios_campos()
    test_patch_due_date_null_se_manda()
    test_patch_codigo_inexistente_da_404_y_no_escribe()
    test_patch_invalido_da_422_y_no_escribe()
    test_patch_vacio_da_422_y_no_escribe()
    test_delete_escribe_un_comando_delete()
    test_delete_codigo_inexistente_da_404_y_no_escribe()
    test_post_sigue_igual()
    print("¡Paso 7 completo! La API está terminada 🎉")
