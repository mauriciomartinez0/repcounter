"""Modo entrenador.

Un entrenador invita a un cliente con un código; al aceptarlo queda un vínculo
activo y el entrenador puede ver y escribir en la cuenta del cliente con las
mismas rutas que usa cada uno para lo suyo, bajo /trainer/clients/{cid}/...
(mismo código: app/routers/routines.py y sessions.py reciben un Scope).

- Sin vínculo activo (o si quien llama no es entrenador), cualquier ruta
  /trainer/clients/{cid}/... responde 404: no se revela si el cliente existe.
- Las rutinas que el entrenador asigna se copian a la cuenta del cliente.
- Terminar el vínculo (desde cualquiera de los dos lados) corta el acceso al
  instante; los datos se quedan en la cuenta del cliente.
"""

import secrets
from datetime import UTC, datetime, timedelta
from typing import Annotated
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import APIRouter, Depends, Path, Query, status
from psycopg import AsyncConnection

from app.deps import ClientScope, Conn, CurrentUser, Trainer
from app.errors import ApiError
from app.ratelimit import limit
from app.routers import routines, sessions
from app.routers.exercises import compute_progress
from app.routers.me import compute_exercise_summary
from app.schemas import (
    ExerciseSummary,
    Invitation,
    InvitationCreated,
    InvitationPreview,
    Metric,
    Person,
    Progress,
    ProgressRange,
    TrainerClient,
)
from app.security import hash_opaque_token

router = APIRouter(prefix="/trainer", tags=["entrenador"])
invitations_router = APIRouter(prefix="/invitations", tags=["entrenador"])

INVITATION_DAYS = 7
# Sin I, O, 0 ni 1 para que se pueda dictar. 8 caracteres = 40 bits; junto
# con el vencimiento y el límite de intentos basta para que no se adivinen.
_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
CODE_LENGTH = 8

# TODO: el límite de intentos vive en memoria y cuenta por proceso (ver
# app/ratelimit.py). Con varias instancias de la API, moverlo a Redis.
_invite_limit = Depends(limit("invitation", 20, 900))

Code = Annotated[str, Path(min_length=4, max_length=32)]


def _normalize(code: str) -> str:
    """El cliente puede escribirlo en minúsculas, con espacios o guiones."""
    return "".join(c for c in code.upper() if c.isalnum())


# --- Invitaciones (entrenador) ------------------------------------------------


@router.post("/invitations", status_code=status.HTTP_201_CREATED)
async def create_invitation(user: Trainer, conn: Conn) -> InvitationCreated:
    """Código de un solo uso que vence en 7 días. El código solo aparece en
    esta respuesta: el servidor guarda su hash."""
    code = "".join(secrets.choice(_ALPHABET) for _ in range(CODE_LENGTH))
    cur = await conn.execute(
        """
        INSERT INTO trainer_invitations (trainer_id, code_hash, expires_at)
        VALUES (%s, %s, now() + make_interval(days => %s))
        RETURNING id, expires_at
        """,
        (user["id"], hash_opaque_token(code), INVITATION_DAYS),
    )
    row = await cur.fetchone()
    return InvitationCreated(
        id=row["id"], code=code, url=f"repcounter://invite/{code}", expires_at=row["expires_at"]
    )


@router.get("/invitations")
async def list_invitations(user: Trainer, conn: Conn) -> list[Invitation]:
    """Invitaciones pendientes (sin usar y sin vencer). No incluye el código."""
    cur = await conn.execute(
        """
        SELECT id, created_at, expires_at FROM trainer_invitations
         WHERE trainer_id = %s AND used_at IS NULL AND expires_at > now()
         ORDER BY created_at
        """,
        (user["id"],),
    )
    return [Invitation(**r) for r in await cur.fetchall()]


@router.delete("/invitations/{invitation_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_invitation(invitation_id: UUID, user: CurrentUser, conn: Conn) -> None:
    """Anula una invitación. Idempotente."""
    await conn.execute(
        "DELETE FROM trainer_invitations WHERE id = %s AND trainer_id = %s",
        (invitation_id, user["id"]),
    )


# --- Invitaciones (cliente) ---------------------------------------------------


async def _find_invitation(
    conn: AsyncConnection, code: str, me: UUID, for_update: bool = False
) -> tuple[dict, bool]:
    """Devuelve (invitación con el nombre del entrenador, ya la aceptó este
    mismo usuario y el vínculo sigue activo)."""
    cur = await conn.execute(
        f"""
        SELECT i.*, u.name AS trainer_name, u.is_trainer,
               EXISTS (SELECT 1 FROM trainer_clients l
                        WHERE l.trainer_id = i.trainer_id AND l.client_id = %(me)s
                          AND l.ended_at IS NULL) AS linked
          FROM trainer_invitations i
          JOIN users u ON u.id = i.trainer_id
         WHERE i.code_hash = %(hash)s
         {"FOR UPDATE OF i" if for_update else ""}
        """,
        {"hash": hash_opaque_token(_normalize(code)), "me": me},
    )
    inv = await cur.fetchone()
    if inv is None or not inv["is_trainer"]:
        raise ApiError(404, "invitation_not_found", "Ese código de invitación no existe.")
    if inv["trainer_id"] == me:
        raise ApiError(422, "own_invitation", "No puedes aceptar tu propia invitación.")
    if inv["used_at"] is not None:
        # Reintento de quien ya la aceptó: se responde igual que la primera vez.
        if inv["used_by"] == me and inv["linked"]:
            return inv, True
        raise ApiError(410, "invitation_used", "Esa invitación ya se usó.")
    if inv["expires_at"] <= datetime.now(UTC):
        raise ApiError(410, "invitation_expired", "Esa invitación ya venció. Pide otra.")
    return inv, False


@invitations_router.get("/{code}", dependencies=[_invite_limit])
async def preview_invitation(code: Code, user: CurrentUser, conn: Conn) -> InvitationPreview:
    """Quién invita, para confirmar antes de aceptar."""
    inv, _ = await _find_invitation(conn, code, user["id"])
    return InvitationPreview(trainer=Person(id=inv["trainer_id"], name=inv["trainer_name"]))


@invitations_router.post("/{code}/accept", dependencies=[_invite_limit])
async def accept_invitation(code: Code, user: CurrentUser, conn: Conn) -> InvitationPreview:
    """Crea el vínculo con el entrenador. Repetirla (la respuesta se perdió)
    responde lo mismo."""
    inv, already = await _find_invitation(conn, code, user["id"], for_update=True)
    if not already:
        await conn.execute(
            "UPDATE trainer_invitations SET used_at = now(), used_by = %s WHERE id = %s",
            (user["id"], inv["id"]),
        )
        # Si ya estaban vinculados (otra invitación), se deja el vínculo que hay.
        await conn.execute(
            """
            INSERT INTO trainer_clients (trainer_id, client_id) VALUES (%s, %s)
            ON CONFLICT (trainer_id, client_id) WHERE ended_at IS NULL DO NOTHING
            """,
            (inv["trainer_id"], user["id"]),
        )
    return InvitationPreview(trainer=Person(id=inv["trainer_id"], name=inv["trainer_name"]))


# --- Clientes -----------------------------------------------------------------


def _week_start(tz: str) -> datetime:
    try:
        zone = ZoneInfo(tz)
    except (ZoneInfoNotFoundError, ValueError):
        raise ApiError(422, "invalid_timezone", "Zona horaria desconocida.") from None
    local = datetime.now(zone)
    monday = (local - timedelta(days=local.weekday())).replace(
        hour=0, minute=0, second=0, microsecond=0
    )
    return monday


async def _clients(
    conn: AsyncConnection, trainer_id: UUID, tz: str, client_id: UUID | None = None
) -> list[TrainerClient]:
    cur = await conn.execute(
        """
        SELECT u.id, u.name, l.linked_at,
               (SELECT max(s.started_at) FROM workout_sessions s
                 WHERE s.user_id = u.id AND s.deleted_at IS NULL) AS last_session_at,
               (SELECT count(*) FROM workout_sessions s
                 WHERE s.user_id = u.id AND s.deleted_at IS NULL
                   AND s.started_at >= %(week)s) AS sessions_this_week
          FROM trainer_clients l
          JOIN users u ON u.id = l.client_id
         WHERE l.trainer_id = %(trainer)s AND l.ended_at IS NULL
           AND (%(client)s::uuid IS NULL OR l.client_id = %(client)s)
         ORDER BY lower(u.name), u.id
        """,
        {"trainer": trainer_id, "client": client_id, "week": _week_start(tz)},
    )
    return [TrainerClient(**r) for r in await cur.fetchall()]


TimeZone = Annotated[
    str,
    Query(max_length=64, description="Zona horaria para contar la semana (empieza el lunes)."),
]


@router.get("/clients")
async def list_clients(user: Trainer, conn: Conn, tz: TimeZone = "UTC") -> list[TrainerClient]:
    """Clientes con vínculo activo. `sessionsThisWeek` cuenta desde el lunes a
    las 00:00 en la zona `tz` (por omisión UTC). No incluye el correo."""
    return await _clients(conn, user["id"], tz)


@router.get("/clients/{cid}")
async def get_client(scope: ClientScope, conn: Conn, tz: TimeZone = "UTC") -> TrainerClient:
    return (await _clients(conn, scope.trainer_id, tz, scope.owner_id))[0]


@router.delete("/clients/{cid}", status_code=status.HTTP_204_NO_CONTENT)
async def end_client(cid: UUID, user: CurrentUser, conn: Conn) -> None:
    """Termina el vínculo. Las rutinas y sesiones que escribió el entrenador se
    quedan en la cuenta del cliente. Idempotente."""
    await conn.execute(
        """
        UPDATE trainer_clients SET ended_at = now(), ended_by = %(me)s
         WHERE trainer_id = %(me)s AND client_id = %(client)s AND ended_at IS NULL
        """,
        {"me": user["id"], "client": cid},
    )


@router.get("/clients/{cid}/exercises/{exercise_id}/progress")
async def client_progress(
    exercise_id: str,
    scope: ClientScope,
    conn: Conn,
    metric: Metric = Metric.weight,
    range: ProgressRange = ProgressRange.weeks12,
) -> Progress:
    return await compute_progress(conn, scope.owner_id, exercise_id, metric, range)


@router.get("/clients/{cid}/exercise-summary")
async def client_exercise_summary(scope: ClientScope, conn: Conn) -> list[ExerciseSummary]:
    return await compute_exercise_summary(conn, scope.owner_id)


router.include_router(routines.make_router(ClientScope, prefix="/clients/{cid}/routines"))
router.include_router(sessions.make_router(ClientScope, prefix="/clients/{cid}/sessions"))
