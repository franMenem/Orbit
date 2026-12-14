"""
nueva_issue.py: script de línea de comandos para crear una issue en Orbit.

Sirve para cargar issues sin tener el servidor FastAPI corriendo. Hace lo
mismo que POST /issues: valida los datos con NewIssue y deja la orden en la
bandeja (ver bandeja.py), de donde Orbit la importa.

Ejemplo:
    uv run python nueva_issue.py "Arreglar login" --project Web --priority 3
"""

import argparse
import pathlib
import sys

from pydantic import ValidationError

from .bandeja import BANDEJA, guardar_en_bandeja
from .models import NewIssue


def main(argumentos) -> int:
    """Crea una issue a partir de los argumentos de la línea de comandos.

    - argumentos: lista de strings (como sys.argv[1:]). Se recibe por parámetro
      y no se lee sys.argv adentro para que los tests puedan llamar a main()
      directamente.
    Devuelve 0 si guardó la issue, 1 si los datos no son válidos. Si faltan
    argumentos obligatorios, argparse termina solo con código 2.
    """
    parser = argparse.ArgumentParser(description="Crea un nuevo issue")
    parser.add_argument("title")
    parser.add_argument("--project", required=True)
    parser.add_argument("--details")
    parser.add_argument("--solution")
    parser.add_argument("--status")
    parser.add_argument("--priority", type=int)
    # dest=: el nombre del atributo en argparse pasa a coincidir con el campo
    # de NewIssue (due_date, labels), así después se puede hacer NewIssue(**...).
    parser.add_argument("--due", dest="due_date")
    # action="append": se puede repetir (--label a --label b) y arma una lista.
    parser.add_argument("--label", action="append", dest="labels")
    # Existe para los tests: les permite apuntar a una carpeta temporal en vez
    # de la bandeja real.
    parser.add_argument("--bandeja", type=pathlib.Path, default=BANDEJA)

    valores = vars(parser.parse_args(argumentos))
    # Sacamos los None (opciones que no se pasaron) para que NewIssue use sus
    # propios defaults en vez de recibir un None explícito. "bandeja" también
    # se saca porque no es un campo de NewIssue.
    new_issue = {
        clave: valor
        for clave, valor in valores.items()
        if valor is not None and clave != "bandeja"
    }
    print(f"el nuevo issue es {new_issue}")
    try:
        ticket = NewIssue(**new_issue)
        print(f"El ticket es {ticket}")

    except ValidationError as error:
        # Mensaje legible en vez del traceback; devolvemos 1 para avisarle al shell.
        print(f"El error fue {error}")
        return 1
    else:
        issue = guardar_en_bandeja(ticket, valores["bandeja"])
        print(f"El id del issue es {issue['id']}")
        return 0


if __name__ == "__main__":
    # sys.exit pasa el valor que devuelve main() como código de salida al shell
    # (0 = ok, distinto de 0 = error).
    sys.exit(main(sys.argv[1:]))
