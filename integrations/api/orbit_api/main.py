"""
main.py: la API HTTP (FastAPI) para cargar y manejar issues de Orbit.

Acá viven solo las cosas de HTTP: rutas, códigos de estado y errores
(HTTPException). Todo lo que tiene que ver con archivos está en bandeja.py.

Cómo se conecta con Orbit (detalle en bandeja.py):

    cliente (curl / Claude) ─► esta API ─► Inbox/*.json ─► Orbit las aplica
                                  ▲
                                  └──────── Export/issues.json ◄─ Orbit

  - Para crear, editar o borrar, la API deja una orden en la bandeja
    (BANDEJA). Orbit la aplica después, por eso PATCH y DELETE responden 202.
  - Para leer issues, la API lee el snapshot que Orbit escribe (EXPORT).

Los endpoints leen BANDEJA y EXPORT de este módulo y se los pasan a las
funciones de bandeja.py. Los tests reemplazan `main.BANDEJA` / `main.EXPORT`
por carpetas temporales para no escribir nunca en la bandeja real.
"""

from fastapi import FastAPI, HTTPException, status

from .bandeja import (
    BANDEJA,
    EXPORT,
    delete_issue,
    get_all_issues,
    get_issue,
    get_issue_pendientes,
    guardar_en_bandeja,
    update_issue,
)
from .models import IssueUpdate, NewIssue

app = FastAPI()


@app.post("/issues", status_code=status.HTTP_201_CREATED)
async def create_issue(issue: NewIssue):
    """Crea una issue nueva: deja la orden en la bandeja para que Orbit la importe.

    Body: NewIssue (FastAPI lo valida solo; si es inválido responde 422).
    Responde 201 con la issue y su "id".
    """
    return guardar_en_bandeja(issue, BANDEJA)


@app.get("/issues")
async def get_issues():
    """Devuelve todas las issues que Orbit tiene (según su último export).

    Responde 200 con una lista; vacía si el export todavía no existe.
    """
    return get_all_issues(EXPORT)


# Esta ruta tiene que declararse ANTES de "/issues/{code}": FastAPI prueba las
# rutas de arriba para abajo, y si no, "pendientes" se interpretaría como un code.
@app.get("/issues/pendientes")
async def read_issue():
    """Devuelve las órdenes que están en la bandeja y Orbit todavía no aplicó.

    Responde 200 con una lista; vacía si no hay ninguna.
    """
    return get_issue_pendientes(BANDEJA)


@app.get("/issues/{code}")
async def get_ticket(code):
    """Devuelve una issue por su código (ej. "ORB-1"; no distingue mayúsculas).

    Responde 200 con la issue, o 404 si no está en el export de Orbit.
    """
    ticket = get_issue(EXPORT, code)
    if ticket is None:
        raise HTTPException(status_code=404, detail="No se ha encontrado el ticket")
    return ticket


@app.patch("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def update_ticket(code: str, cambios: IssueUpdate):
    """Pide a Orbit que edite una issue; solo cambia los campos que mandes.

    Body: IssueUpdate (todos los campos opcionales).
    Responde 202 (Accepted: Orbit la aplica después) con la orden escrita,
    404 si el code no existe, o 422 si el body no trae ningún campo.
    """
    # exclude_unset=True: deja solo los campos que el cliente mandó de verdad.
    # Sin esto irían todos, y los que no mandó pisarían los valores de Orbit
    # con None. Un "due_date": null explícito sí cuenta: significa "borrale la
    # fecha". mode="json" es para que fechas y enums se puedan escribir como JSON.
    datos = cambios.model_dump(mode="json", exclude_unset=True)
    if not datos:
        raise HTTPException(
            status_code=422, detail="No mandaste ningún campo para cambiar"
        )
    orden = update_issue(code, datos, EXPORT, BANDEJA)
    if orden is None:
        raise HTTPException(status_code=404, detail="No existe ese ticket")
    return orden


@app.delete("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def delete_ticket(code):
    """Pide a Orbit que borre una issue.

    Responde 202 (Accepted: Orbit la borra después) con la orden escrita,
    o 404 si el code no existe.
    """
    deleted = delete_issue(code, EXPORT, BANDEJA)
    if deleted is None:
        raise HTTPException(status_code=404, detail="No existe ese ticket")
    return deleted
