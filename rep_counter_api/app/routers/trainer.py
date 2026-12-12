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

Clientes administrados (sin la app): el entrenador los crea él mismo
(POST /trainer/clients). Son un usuario sin forma de iniciar sesión más un
vínculo activo, así que usan las mismas rutas. Borrarlos borra sus datos. La
persona puede reclamar la cuenta después con un código (ver
app/routers/claims.py).
"""

import secrets
from datetime import UTC, datetime, timedelta
from typing import Annotated
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import APIRouter, Depends, Path, Query, Response, status
from psycopg import AsyncConnection

from app.deps import ClientScope, Conn, CurrentUser, Trainer, raise_if_moved
from app.errors import ApiError
from app.ratelimit import limit
from app.routers import claims, routines, sessions
from app.routers.exercises import compute_progress
from app.routers.me import compute_exercise_summary
from app.schemas import (
    ClaimCreated,
    ExerciseSummary,
    Invitation,
    InvitationCreated,
    InvitationPreview,
    ManagedClientIn,
    ManagedClientRename,
    Metric,
    Person,
    Progress,
    ProgressRange,
    TrainerClient,
)
from app.security import hash_claim_code, hash_invitation_code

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
    # Bloquea la fila del entrenador: si a la vez desactiva el modo
    # entrenador (PATCH /me), una de las dos espera a la otra y no queda una
    # invitación viva de alguien que ya no es entrenador.
    cur = await conn.execute(
        "SELECT is_trainer FROM users WHERE id = %s FOR SHARE", (user["id"],)
    )
    if not (await cur.fetchone())["is_trainer"]:
        raise ApiError(403, "not_trainer", "Activa el modo entrenador primero.")
    code = "".join(secrets.choice(_ALPHABET) for _ in range(CODE_LENGTH))
    cur = await conn.execute(
        """
        INSERT INTO trainer_invitations (trainer_id, code_hash, expires_at)
        VALUES (%s, %s, now() + make_interval(days => %s))
        RETURNING id, expires_at
        """,
        (user["id"], hash_invitation_code(code), INVITATION_DAYS),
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
    mismo usuario y el vínculo sigue activo).

    Al aceptar (for_update) bloquea, en modo compartido, la fila del
    entrenador y después la invitación: si este desactiva el modo entrenador
    a la vez (PATCH /me bloquea las mismas filas en ese orden), una de las
    dos espera y nunca queda un vínculo activo con quien ya no es entrenador."""
    code_hash = hash_invitation_code(_normalize(code))
    if for_update:
        await conn.execute(
            """
            SELECT 1 FROM users
             WHERE id = (SELECT trainer_id FROM trainer_invitations WHERE code_hash = %s)
               FOR SHARE
            """,
            (code_hash,),
        )
    cur = await conn.execute(
        f"""
        SELECT i.*, u.name AS trainer_name, u.is_trainer
          FROM trainer_invitations i
          JOIN users u ON u.id = i.trainer_id
         WHERE i.code_hash = %s
         {"FOR UPDATE OF i" if for_update else ""}
        """,
        (code_hash,),
    )
    inv = await cur.fetchone()
    if inv is None or not inv["is_trainer"]:
        raise ApiError(404, "invitation_not_found", "Ese código de invitación no existe.")
    if inv["trainer_id"] == me:
        raise ApiError(422, "own_invitation", "No puedes aceptar tu propia invitación.")
    if inv["used_at"] is not None:
        # Reintento de quien ya la aceptó: se responde igual que la primera
        # vez. El vínculo se consulta aparte: si la otra aceptación terminó
        # mientras esta esperaba el bloqueo, solo una consulta nueva lo ve.
        if inv["used_by"] == me:
            cur = await conn.execute(
                """
                SELECT 1 FROM trainer_clients
                 WHERE trainer_id = %s AND client_id = %s AND ended_at IS NULL
                """,
                (inv["trainer_id"], me),
            )
            if await cur.fetchone() is not None:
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
               COALESCE(u.managed_by = l.trainer_id, false) AS managed,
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


@router.post(
    "/clients",
    status_code=status.HTTP_201_CREATED,
    responses={200: {"description": "Ya existía (reintento)"}},
)
async def create_managed_client(
    body: ManagedClientIn, user: Trainer, conn: Conn, response: Response, tz: TimeZone = "UTC"
) -> TrainerClient:
    """Crea un cliente sin la app, administrado por el entrenador. El id lo
    genera el teléfono: repetirlo devuelve el mismo cliente (200). Si el id ya
    lo usa otra cuenta, 409 `id_conflict`."""
    cur = await conn.execute(
        "SELECT is_trainer FROM users WHERE id = %s FOR SHARE", (user["id"],)
    )
    if not (await cur.fetchone())["is_trainer"]:
        raise ApiError(403, "not_trainer", "Activa el modo entrenador primero.")
    # Un id que ya se movió a otra cuenta tampoco se reutiliza: el teléfono
    # del entrenador lo conoce como "cliente movido".
    cur = await conn.execute(
        """
        INSERT INTO users (id, name, managed_by)
        SELECT %(id)s, %(name)s, %(me)s
         WHERE NOT EXISTS (SELECT 1 FROM client_moves WHERE old_id = %(id)s)
        ON CONFLICT (id) DO NOTHING
        RETURNING id
        """,
        {"id": body.id, "name": body.name, "me": user["id"]},
    )
    if await cur.fetchone() is not None:
        await conn.execute(
            "INSERT INTO trainer_clients (trainer_id, client_id) VALUES (%s, %s)",
            (user["id"], body.id),
        )
        return (await _clients(conn, user["id"], tz, body.id))[0]
    found = await _clients(conn, user["id"], tz, body.id)
    if not found or not found[0].managed:
        raise ApiError(409, "id_conflict", "Ese id ya está en uso. Genera otro.")
    response.status_code = status.HTTP_200_OK
    return found[0]


@router.get("/clients/{cid}")
async def get_client(scope: ClientScope, conn: Conn, tz: TimeZone = "UTC") -> TrainerClient:
    return (await _clients(conn, scope.trainer_id, tz, scope.owner_id))[0]


def _not_managed() -> ApiError:
    return ApiError(
        403, "client_not_managed", "Solo se puede hacer con clientes que no usan la app."
    )


@router.patch("/clients/{cid}")
async def rename_managed_client(
    body: ManagedClientRename, scope: ClientScope, conn: Conn, tz: TimeZone = "UTC"
) -> TrainerClient:
    """Cambia el nombre de un cliente administrado. Los invitados ponen su
    propio nombre: 403 `client_not_managed`."""
    cur = await conn.execute(
        "UPDATE users SET name = %s WHERE id = %s AND managed_by = %s RETURNING id",
        (body.name, scope.owner_id, scope.trainer_id),
    )
    if await cur.fetchone() is None:
        raise _not_managed()
    return (await _clients(conn, scope.trainer_id, tz, scope.owner_id))[0]


@router.post("/clients/{cid}/claim-code", status_code=status.HTTP_201_CREATED)
async def create_claim_code(scope: ClientScope, conn: Conn) -> ClaimCreated:
    """Código para que el cliente administrado reclame su cuenta al descargar
    la app. Vence en 7 días y sirve una vez; crear otro anula el anterior. El
    código solo aparece en esta respuesta: el servidor guarda su hash."""
    # Dos pedidos a la vez para el mismo cliente se turnan (si no, los dos
    # insertarían un código pendiente y uno chocaría con el índice único). Es
    # un candado aparte, y no el de la fila del cliente, porque registrarse con
    # un código bloquea primero el código y después al cliente: tomarlos al
    # revés aquí podría trabar las dos peticiones.
    await conn.execute(
        "SELECT pg_advisory_xact_lock(hashtextextended('claim-code:' || %s::text, 0))",
        (scope.owner_id,),
    )
    # Después se anula el anterior (bloquea su fila: si alguien lo está usando
    # justo ahora, se espera a que termine) y al final se revisa que el
    # cliente siga siendo administrado.
    await conn.execute(
        "DELETE FROM client_claims WHERE client_id = %s AND used_at IS NULL",
        (scope.owner_id,),
    )
    cur = await conn.execute(
        "SELECT 1 FROM users WHERE id = %s AND managed_by = %s",
        (scope.owner_id, scope.trainer_id),
    )
    if await cur.fetchone() is None:
        raise _not_managed()
    code = "".join(secrets.choice(_ALPHABET) for _ in range(CODE_LENGTH))
    cur = await conn.execute(
        """
        INSERT INTO client_claims (trainer_id, client_id, code_hash, expires_at)
        VALUES (%s, %s, %s, now() + make_interval(days => %s))
        RETURNING expires_at
        """,
        (scope.trainer_id, scope.owner_id, hash_claim_code(code), claims.CLAIM_DAYS),
    )
    row = await cur.fetchone()
    return ClaimCreated(code=code, url=f"repcounter://claim/{code}", expires_at=row["expires_at"])


@router.delete("/clients/{cid}", status_code=status.HTTP_204_NO_CONTENT)
async def end_client(cid: UUID, user: CurrentUser, conn: Conn) -> None:
    """Cliente invitado: termina el vínculo. Las rutinas y sesiones que
    escribió el entrenador se quedan en la cuenta del cliente.

    Cliente administrado: lo BORRA con todos sus datos. Si justo lo reclamó
    con una cuenta nueva, ya no es administrado: se termina el vínculo como
    con un invitado y sus datos se quedan.

    Idempotente, salvo con el id viejo de un cliente que se movió a una
    cuenta existente: 410 `client_moved`, como las demás rutas."""
    # Mismo orden de bloqueos que al aceptar un reclamo (app/routers/claims.py):
    # vínculo, códigos, usuario.
    cur = await conn.execute(
        """
        SELECT u.managed_by = %(me)s AS managed
          FROM trainer_clients l JOIN users u ON u.id = l.client_id
         WHERE l.trainer_id = %(me)s AND l.client_id = %(client)s AND l.ended_at IS NULL
           FOR UPDATE OF l
        """,
        {"me": user["id"], "client": cid},
    )
    link = await cur.fetchone()
    if link is None:
        if user["is_trainer"]:
            await raise_if_moved(conn, cid, user["id"])
        return
    if link["managed"]:
        # Primero los códigos pendientes (si alguien se está registrando con
        # uno, se espera a que termine) y después se vuelve a leer al cliente,
        # ya bloqueado: un registro que terminó entretanto lo dejó sin
        # managed_by.
        await conn.execute(
            "DELETE FROM client_claims WHERE client_id = %s AND used_at IS NULL", (cid,)
        )
        cur = await conn.execute(
            "SELECT managed_by = %s AS managed FROM users WHERE id = %s FOR UPDATE",
            (user["id"], cid),
        )
        row = await cur.fetchone()
        if row is not None and row["managed"]:
            await conn.execute("DELETE FROM users WHERE id = %s", (cid,))
            return
    await conn.execute(
        """
        UPDATE trainer_clients SET ended_at = GREATEST(now(), linked_at), ended_by = %(me)s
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
