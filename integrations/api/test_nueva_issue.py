"""
Orbit API — Paso 6b: nueva_issue.py (cargar una issue sin servidor)
===================================================================

Correlos con:
    uv run python test_nueva_issue.py

Uso real (cuando esté terminado):
    uv run python nueva_issue.py "Pagar el monotributo" --project Personal

nueva_issue.py
  - main(argumentos) -> int
        argumentos  la lista de textos de la terminal SIN el nombre del
                    script (o sea, sys.argv[1:]). Los tests le pasan la lista
                    directo, así no hace falta abrir una terminal.
        devuelve    0 si salió bien, 1 si los datos son inválidos.
  - Argumentos:
        titulo        posicional, obligatorio
        --project     obligatorio
        --details     opcional
        --solution    opcional
        --status      opcional (si no viene, el default de NewIssue)
        --priority    opcional, un número
        --due         opcional, fecha AAAA-MM-DD
        --label       opcional, se puede REPETIR (--label bug --label api)
        --bandeja     opcional, la carpeta donde escribir; si no viene, la
                      BANDEJA de bandeja.py. Los tests la usan para no tocar
                      la bandeja real.
  - Si sale bien: escribe con guardar_en_bandeja e imprime el id.
  - Si NewIssue rechaza los datos: imprime un mensaje de error entendible,
    NO escribe nada y devuelve 1 (sin traceback).
  - Si falta un argumento obligatorio, argparse corta solo (no hace falta
    hacer nada: eso ya lo hace él).
  - Al final del archivo, para que funcione desde la terminal:
        if __name__ == "__main__":
            sys.exit(main(sys.argv[1:]))
"""

import json
import tempfile
from pathlib import Path

from orbit_api.nueva_issue import main


def nueva_carpeta():
    return Path(tempfile.mkdtemp())


def leer_unica_issue(carpeta):
    archivos = list(carpeta.glob("*.json"))
    assert len(archivos) == 1, f"Tenía que haber 1 .json y hay {len(archivos)}"
    return json.loads(archivos[0].read_text(encoding="utf-8"))


def test_issue_minima():
    carpeta = nueva_carpeta()
    codigo = main(
        ["Pagar el monotributo", "--project", "Personal", "--bandeja", str(carpeta)]
    )
    assert codigo == 0
    datos = leer_unica_issue(carpeta)
    assert datos["title"] == "Pagar el monotributo"
    assert datos["project"] == "Personal"
    assert datos["status"] == "backlog"
    assert datos["labels"] == []


def test_issue_completa():
    carpeta = nueva_carpeta()
    codigo = main(
        [
            "Arreglar el login",
            "--project",
            "Orbit",
            "--details",
            "Falla con la sesión vencida",
            "--solution",
            "Renovar el token",
            "--status",
            "inProgress",
            "--priority",
            "3",
            "--due",
            "2026-11-10",
            "--label",
            "bug",
            "--label",
            "api",
            "--bandeja",
            str(carpeta),
        ]
    )
    assert codigo == 0
    datos = leer_unica_issue(carpeta)
    assert datos["details"] == "Falla con la sesión vencida"
    assert datos["solution"] == "Renovar el token"
    assert datos["status"] == "inProgress"
    assert datos["priority"] == 3
    assert datos["due_date"] == "2026-11-10"
    assert datos["labels"] == ["bug", "api"]


def test_prioridad_invalida_devuelve_1_y_no_escribe():
    carpeta = nueva_carpeta()
    codigo = main(["X", "--project", "P", "--priority", "9", "--bandeja", str(carpeta)])
    assert codigo == 1
    assert list(carpeta.glob("*.json")) == []


def test_status_invalido_devuelve_1():
    carpeta = nueva_carpeta()
    codigo = main(
        ["X", "--project", "P", "--status", "urgentisimo", "--bandeja", str(carpeta)]
    )
    assert codigo == 1


def test_titulo_vacio_devuelve_1():
    carpeta = nueva_carpeta()
    assert main(["", "--project", "P", "--bandeja", str(carpeta)]) == 1


def test_sin_project_argparse_corta():
    try:
        main(["X"])
    except SystemExit as error:
        assert error.code == 2, "argparse sale con código 2 cuando faltan argumentos"
    else:
        raise AssertionError("Sin --project tendría que cortar")


if __name__ == "__main__":
    test_issue_minima()
    test_issue_completa()
    test_prioridad_invalida_devuelve_1_y_no_escribe()
    test_status_invalido_devuelve_1()
    test_titulo_vacio_devuelve_1()
    test_sin_project_argparse_corta()
    print("¡Paso 6 completo! 🎉")
