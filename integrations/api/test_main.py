"""
Orbit API — Paso 1: POST /issues
================================

Estos tests son la ESPECIFICACIÓN del paso 1: vos escribís models.py y main.py
hasta que pasen todos. Correlos con:
    uv run python test_main.py

Lo que tiene que existir:

models.py
  - IssueStatus: un Enum de strings con los MISMOS valores que Orbit (Swift):
        backlog, todo, inProgress, done, cancelled
  - IssuePriority: un Enum de enteros, igual que Orbit:
        none=0, low=1, medium=2, high=3, urgent=4
  - NewIssue (Pydantic), lo que manda el cliente:
        title      texto, obligatorio, no puede ser vacío
        project    texto, obligatorio (el NOMBRE del proyecto en Orbit)
        details    texto, opcional, por defecto ""
        status     IssueStatus, opcional, por defecto backlog
        priority   IssuePriority, opcional, por defecto none
        due_date   fecha (datetime.date), opcional, por defecto None

main.py
  - POST /issues: recibe un NewIssue y responde con status 201 (Created),
    devolviendo la issue recibida + un campo "id" nuevo (un UUID como texto).

Paso 2 — la bandeja de entrada
------------------------------
main.py
  - BANDEJA: una variable a nivel de módulo con la carpeta (un pathlib.Path):
        ~/Library/Application Support/Orbit/Inbox
    Los tests la reemplazan por una carpeta temporal (igual que reemplazábamos
    draft_reply en el agente de mails), así no te llenan la bandeja real.
  - Cada issue creada se guarda en BANDEJA / "<id>.json", con el MISMO
    contenido que devuelve la respuesta.
  - Si la carpeta no existe, la API la crea (con las carpetas de arriba).
  - Las tildes se guardan tal cual ("configuración", no "configuraci\\u00f3n").
  - Un request inválido (422) no escribe nada.
  La lista en memoria ya no hace falta: la bandeja pasa a ser el almacenamiento.

Paso 3 — GET /issues
--------------------
main.py
  - GET /issues/pendientes (antes era GET /issues; se mudó en el paso 7):
    responde 200 con una LISTA de las issues que hay en la
    bandeja (las que Orbit todavía no importó; en el paso 4 Orbit las borra).
  - Cada elemento es el contenido de un "<id>.json", tal cual.
  - Si la carpeta no existe todavía, responde [] (no un error).
  - Solo cuenta los .json: cualquier otro archivo de la carpeta se ignora.
  - El orden no importa (los tests no lo chequean).

Paso 5 — labels y solution
--------------------------
models.py
  - NewIssue suma dos campos opcionales:
        solution   texto, por defecto ""
        labels     LISTA de textos, por defecto [] (lista vacía)
  - Mandar labels como un texto suelto ("bug") en vez de una lista es 422.
"""

import json
import tempfile
from pathlib import Path

from fastapi.testclient import TestClient

import orbit_api.main


def nueva_bandeja():
    """Una carpeta temporal vacía, distinta cada vez."""
    return Path(tempfile.mkdtemp())


orbit_api.main.BANDEJA = (
    nueva_bandeja()
)  # los tests del paso 1 no tocan la bandeja real
client = TestClient(orbit_api.main.app)


def test_crea_issue_minima_con_defaults():
    respuesta = client.post(
        "/issues", json={"title": "Pagar el monotributo", "project": "Personal"}
    )
    assert respuesta.status_code == 201
    datos = respuesta.json()
    assert datos["title"] == "Pagar el monotributo"
    assert datos["project"] == "Personal"
    assert datos["details"] == ""
    assert datos["status"] == "backlog"
    assert datos["priority"] == 0
    assert datos["due_date"] is None
    assert len(datos["id"]) == 36, "Un UUID como texto tiene 36 caracteres"


def test_crea_issue_completa():
    issue = {
        "title": "Terminar el system prompt",
        "project": "Email agent",
        "details": "Pasarlo todo a inglés",
        "status": "inProgress",
        "priority": 3,
        "due_date": "2026-11-10",
    }
    respuesta = client.post("/issues", json=issue)
    assert respuesta.status_code == 201
    datos = respuesta.json()
    for campo, valor in issue.items():
        assert datos[campo] == valor, f"El campo {campo} no volvió igual"


def test_cada_issue_tiene_su_propio_id():
    a = client.post("/issues", json={"title": "A", "project": "P"}).json()
    b = client.post("/issues", json={"title": "B", "project": "P"}).json()
    assert a["id"] != b["id"]


def test_falta_titulo_da_422():
    assert client.post("/issues", json={"project": "P"}).status_code == 422


def test_titulo_vacio_da_422():
    assert client.post("/issues", json={"title": "", "project": "P"}).status_code == 422


def test_status_invalido_da_422():
    respuesta = client.post(
        "/issues", json={"title": "X", "project": "P", "status": "urgentisimo"}
    )
    assert respuesta.status_code == 422


def test_prioridad_fuera_de_rango_da_422():
    respuesta = client.post(
        "/issues", json={"title": "X", "project": "P", "priority": 9}
    )
    assert respuesta.status_code == 422


def test_fecha_invalida_da_422():
    respuesta = client.post(
        "/issues", json={"title": "X", "project": "P", "due_date": "mañana"}
    )
    assert respuesta.status_code == 422


# ---------------------------------------------------------------- paso 2


def test_crea_un_json_por_issue():
    orbit_api.main.BANDEJA = nueva_bandeja()
    datos = client.post("/issues", json={"title": "A", "project": "P"}).json()
    archivo = orbit_api.main.BANDEJA / f"{datos['id']}.json"
    assert archivo.exists(), f"No encontré {archivo.name} en la bandeja"
    assert json.loads(archivo.read_text(encoding="utf-8")) == datos, (
        "El archivo tiene que tener lo mismo que devuelve la respuesta"
    )


def test_json_con_fecha_y_tildes():
    orbit_api.main.BANDEJA = nueva_bandeja()
    issue = {
        "title": "Revisar la configuración",
        "project": "Orbit",
        "due_date": "2026-11-10",
    }
    datos = client.post("/issues", json=issue).json()
    texto = (orbit_api.main.BANDEJA / f"{datos['id']}.json").read_text(encoding="utf-8")
    assert "2026-11-10" in texto
    assert "configuración" in texto, "Las tildes tienen que quedar tal cual"


def test_crea_la_carpeta_si_no_existe():
    orbit_api.main.BANDEJA = nueva_bandeja() / "Orbit" / "Inbox"
    datos = client.post("/issues", json={"title": "A", "project": "P"}).json()
    assert (orbit_api.main.BANDEJA / f"{datos['id']}.json").exists()


def test_request_invalido_no_escribe_nada():
    orbit_api.main.BANDEJA = nueva_bandeja()
    client.post("/issues", json={"title": "", "project": "P"})
    assert list(orbit_api.main.BANDEJA.iterdir()) == []


def test_cada_issue_es_un_archivo_distinto():
    orbit_api.main.BANDEJA = nueva_bandeja()
    client.post("/issues", json={"title": "A", "project": "P"})
    client.post("/issues", json={"title": "B", "project": "P"})
    assert len(list(orbit_api.main.BANDEJA.glob("*.json"))) == 2


# ---------------------------------------------------------------- paso 3


def test_get_sin_carpeta_devuelve_lista_vacia():
    orbit_api.main.BANDEJA = nueva_bandeja() / "todavia" / "no" / "existe"
    respuesta = client.get("/issues/pendientes")
    assert respuesta.status_code == 200
    assert respuesta.json() == []


def test_get_devuelve_las_issues_creadas():
    orbit_api.main.BANDEJA = nueva_bandeja()
    a = client.post("/issues", json={"title": "A", "project": "P"}).json()
    b = client.post("/issues", json={"title": "B", "project": "P"}).json()
    lista = client.get("/issues/pendientes").json()
    assert len(lista) == 2
    assert {issue["id"] for issue in lista} == {a["id"], b["id"]}


def test_get_devuelve_el_contenido_completo():
    orbit_api.main.BANDEJA = nueva_bandeja()
    creada = client.post(
        "/issues",
        json={
            "title": "Revisar la configuración",
            "project": "Orbit",
            "status": "todo",
            "priority": 2,
            "due_date": "2026-11-20",
        },
    ).json()
    assert client.get("/issues/pendientes").json() == [creada]


def test_get_ignora_lo_que_no_es_json():
    orbit_api.main.BANDEJA = nueva_bandeja()
    client.post("/issues", json={"title": "A", "project": "P"})
    (orbit_api.main.BANDEJA / ".DS_Store").write_text("basura de macOS")
    (orbit_api.main.BANDEJA / "notas.txt").write_text("esto no es una issue")
    assert len(client.get("/issues/pendientes").json()) == 1


# ---------------------------------------------------------------- paso 5


def test_labels_y_solution_por_defecto():
    orbit_api.main.BANDEJA = nueva_bandeja()
    datos = client.post("/issues", json={"title": "A", "project": "P"}).json()
    assert datos["solution"] == ""
    assert datos["labels"] == []


def test_labels_y_solution_se_guardan():
    orbit_api.main.BANDEJA = nueva_bandeja()
    issue = {
        "title": "Arreglar el login",
        "project": "Orbit",
        "solution": "Faltaba renovar el token",
        "labels": ["bug", "api"],
    }
    datos = client.post("/issues", json=issue).json()
    assert datos["solution"] == "Faltaba renovar el token"
    assert datos["labels"] == ["bug", "api"]
    en_archivo = json.loads(
        (orbit_api.main.BANDEJA / f"{datos['id']}.json").read_text(encoding="utf-8")
    )
    assert en_archivo["labels"] == ["bug", "api"], (
        "Los labels tienen que llegar al archivo"
    )


def test_labels_tiene_que_ser_una_lista():
    respuesta = client.post(
        "/issues", json={"title": "A", "project": "P", "labels": "bug"}
    )
    assert respuesta.status_code == 422


if __name__ == "__main__":
    test_crea_issue_minima_con_defaults()
    test_crea_issue_completa()
    test_cada_issue_tiene_su_propio_id()
    test_falta_titulo_da_422()
    test_titulo_vacio_da_422()
    test_status_invalido_da_422()
    test_prioridad_fuera_de_rango_da_422()
    test_fecha_invalida_da_422()
    print("Paso 1 OK")

    test_crea_un_json_por_issue()
    test_json_con_fecha_y_tildes()
    test_crea_la_carpeta_si_no_existe()
    test_request_invalido_no_escribe_nada()
    test_cada_issue_es_un_archivo_distinto()
    print("Paso 2 OK")

    test_get_sin_carpeta_devuelve_lista_vacia()
    test_get_devuelve_las_issues_creadas()
    test_get_devuelve_el_contenido_completo()
    test_get_ignora_lo_que_no_es_json()
    print("Paso 3 OK")

    test_labels_y_solution_por_defecto()
    test_labels_y_solution_se_guardan()
    test_labels_tiene_que_ser_una_lista()
    print("¡Paso 5 de la Orbit API completo! 🎉")
