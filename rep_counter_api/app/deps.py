from dataclasses import dataclass
from typing import Annotated
from uuid import UUID

from fastapi import Depends
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from psycopg import AsyncConnection

from app.db import get_conn
from app.errors import ApiError
from app.security import decode_access_token

Conn = Annotated[AsyncConnection, Depends(get_conn)]

_bearer = HTTPBearer(auto_error=False)


async def current_user(
    conn: Conn,
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
) -> dict:
    """Usuario del token de acceso. 401 si falta, venció o la cuenta ya no
    existe; la app responde renovando con el refresh token."""
    user_id = decode_access_token(credentials.credentials) if credentials else None
    if user_id is None:
        raise ApiError(401, "unauthorized", "Inicia sesión de nuevo.",)
    # Un cliente administrado no puede tener tokens; el filtro es por si acaso.
    cur = await conn.execute(
        "SELECT * FROM users WHERE id = %s AND managed_by IS NULL", (user_id,)
    )
    user = await cur.fetchone()
    if user is None:
        raise ApiError(401, "unauthorized", "Inicia sesión de nuevo.")
    return user


CurrentUser = Annotated[dict, Depends(current_user)]


# --- Entrenador ---------------------------------------------------------------


@dataclass(frozen=True)
class Scope:
    """De quién son los datos que toca una petición y quién la hace.

    Las rutas propias (/routines, /sessions...) y las del entrenador
    (/trainer/clients/{cid}/...) comparten el mismo código; solo cambia el
    Scope que reciben."""

    # Dueño de las rutinas y sesiones: el usuario o su cliente.
    owner_id: UUID
    # El entrenador que actúa sobre la cuenta del cliente; None en las rutas propias.
    trainer_id: UUID | None = None


async def own_scope(user: CurrentUser) -> Scope:
    return Scope(owner_id=user["id"])


async def client_scope(cid: UUID, user: CurrentUser, conn: Conn) -> Scope:
    """Exige que quien llama sea entrenador y tenga un vínculo ACTIVO con el
    cliente `cid`. Si no, 404 (nunca 403): no se revela si el cliente existe.

    Si `cid` era un cliente administrado de este entrenador y la persona lo
    reclamó desde una cuenta que ya tenía, responde 410 `client_moved` con el
    id nuevo (mientras el vínculo con ese id siga activo).

    FOR SHARE: si el cliente termina el vínculo (o acepta el reclamo) a la
    vez, su cambio espera a que termine esta petición del entrenador."""
    if user["is_trainer"]:
        cur = await conn.execute(
            """
            SELECT 1 FROM trainer_clients
             WHERE trainer_id = %s AND client_id = %s AND ended_at IS NULL
               FOR SHARE
            """,
            (user["id"], cid),
        )
        if await cur.fetchone() is not None:
            return Scope(owner_id=cid, trainer_id=user["id"])
        await raise_if_moved(conn, cid, user["id"])
    raise ApiError(404, "client_not_found", "Ese cliente no existe.")


async def raise_if_moved(conn: AsyncConnection, cid: UUID, trainer_id: UUID) -> None:
    """410 `client_moved` si `cid` era un cliente administrado de este
    entrenador que se movió a una cuenta existente y el vínculo con esa cuenta
    sigue activo."""
    cur = await conn.execute(
        """
        SELECT m.new_id, u.name
          FROM client_moves m
          JOIN users u ON u.id = m.new_id
          JOIN trainer_clients l
            ON l.trainer_id = m.trainer_id AND l.client_id = m.new_id AND l.ended_at IS NULL
         WHERE m.old_id = %s AND m.trainer_id = %s
        """,
        (cid, trainer_id),
    )
    moved = await cur.fetchone()
    if moved is not None:
        raise ApiError(
            410,
            "client_moved",
            "Este cliente ahora usa su propia cuenta.",
            clientId=str(moved["new_id"]),
            name=moved["name"],
        )


OwnScope = Annotated[Scope, Depends(own_scope)]
ClientScope = Annotated[Scope, Depends(client_scope)]


async def require_trainer(user: CurrentUser) -> dict:
    if not user["is_trainer"]:
        raise ApiError(403, "not_trainer", "Activa el modo entrenador primero.")
    return user


Trainer = Annotated[dict, Depends(require_trainer)]
