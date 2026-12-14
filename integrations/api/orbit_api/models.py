"""
models.py: los modelos Pydantic y los enums de las issues.

Pydantic valida los datos que llegan (por la API o por el script de línea de
comandos) antes de escribirlos en la bandeja de Orbit. Los enums espejan los
de Orbit (que está hecho en Swift), así que los valores tienen que coincidir
exactamente con los de allá.
"""

from datetime import date
from enum import Enum

from pydantic import BaseModel, Field


class IssueStatus(str, Enum):
    """Estado de una issue. Los valores son los strings que usa Orbit."""

    backlog = "backlog"
    todo = "todo"
    # El nombre en Python es in_progress, pero el valor es "inProgress" porque
    # así se llama el raw value en el enum de Swift.
    in_progress = "inProgress"
    done = "done"
    cancelled = "cancelled"


class IssuePriority(int, Enum):
    """Prioridad de una issue, de 0 (ninguna) a 4 (urgente), como en Orbit."""

    none = 0
    low = 1
    medium = 2
    high = 3
    urgent = 4


class NewIssue(BaseModel):
    """Datos para crear una issue nueva.

    Solo `title` y `project` son obligatorios; el resto tiene un valor por defecto.
    """

    title: str = Field(min_length=1)  # no se permite un título vacío
    project: str
    details: str = ""
    status: IssueStatus = IssueStatus.backlog
    priority: IssuePriority = IssuePriority.none
    # Puede ser una fecha o None; por defecto es None (sin fecha).
    due_date: date | None = None
    solution: str = ""
    labels: list[str] = []


class IssueUpdate(BaseModel):
    """Datos para editar una issue: todos opcionales, en un PATCH solo viene lo que cambia.

    Por eso el default es None. Para distinguir "no lo mandó" de "mandó null"
    (ej. borrar la fecha) se usa exclude_unset en main.py.
    """

    title: str | None = Field(default=None, min_length=1)
    project: str | None = None
    details: str | None = None
    status: IssueStatus | None = None
    priority: IssuePriority | None = None
    due_date: date | None = None
    solution: str | None = None
    labels: list[str] | None = None
