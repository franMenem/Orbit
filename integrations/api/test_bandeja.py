"""
Orbit API — Paso 6a: sacar la escritura a bandeja.py
====================================================

Correlos con:
    uv run python test_bandeja.py

bandeja.py
  - BANDEJA: la constante con la carpeta (se MUDA desde main.py; main.py la
    importa de acá).
  - guardar_en_bandeja(issue, carpeta) -> dict
        issue    un NewIssue ya validado
        carpeta  un Path (la carpeta donde escribir)
    Hace lo que hoy hace el endpoint: arma el dict con el id, crea la
    carpeta si falta, escribe "<id>.json" y devuelve el dict.
  - La escritura tiene que ser ATÓMICA: primero escribís un archivo con otro
    nombre (que NO termine en .json) y al final lo renombrás a "<id>.json".
    Así Orbit nunca ve un .json a medio escribir.

main.py
  - El endpoint POST /issues pasa a ser una línea: llama a
    guardar_en_bandeja(issue, BANDEJA). Los 20 tests de test_main.py tienen
    que seguir pasando SIN tocarlos.
"""

import json
import tempfile
from pathlib import Path

from orbit_api.bandeja import guardar_en_bandeja
from orbit_api.models import NewIssue


def nueva_carpeta():
    return Path(tempfile.mkdtemp())


def test_devuelve_la_issue_con_id():
    datos = guardar_en_bandeja(NewIssue(title="A", project="P"), nueva_carpeta())
    assert datos["title"] == "A"
    assert datos["status"] == "backlog"
    assert len(datos["id"]) == 36


def test_escribe_el_json_con_fecha_y_tildes():
    carpeta = nueva_carpeta()
    issue = NewIssue(title="Configuración", project="P", due_date="2026-11-10")
    datos = guardar_en_bandeja(issue, carpeta)
    texto = (carpeta / f"{datos['id']}.json").read_text(encoding="utf-8")
    assert json.loads(texto) == datos
    assert "Configuración" in texto


def test_crea_la_carpeta_si_falta():
    carpeta = nueva_carpeta() / "Orbit" / "Inbox"
    datos = guardar_en_bandeja(NewIssue(title="A", project="P"), carpeta)
    assert (carpeta / f"{datos['id']}.json").exists()


def test_no_deja_archivos_temporales():
    carpeta = nueva_carpeta()
    datos = guardar_en_bandeja(NewIssue(title="A", project="P"), carpeta)
    nombres = [archivo.name for archivo in carpeta.iterdir()]
    assert nombres == [f"{datos['id']}.json"], f"Quedó algo de más: {nombres}"


if __name__ == "__main__":
    test_devuelve_la_issue_con_id()
    test_escribe_el_json_con_fecha_y_tildes()
    test_crea_la_carpeta_si_falta()
    test_no_deja_archivos_temporales()
    print("¡Paso 6a completo! Ahora corré también test_main.py 🎉")
