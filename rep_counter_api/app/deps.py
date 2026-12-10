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
    cur = await conn.execute("SELECT * FROM users WHERE id = %s", (user_id,))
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

    FOR SHARE: si el cliente termina el vínculo a la vez, su UPDATE espera a
    que termine esta petición del entrenador."""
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
    raise ApiError(404, "client_not_found", "Ese cliente no existe.")


OwnScope = Annotated[Scope, Depends(own_scope)]
ClientScope = Annotated[Scope, Depends(client_scope)]


async def require_trainer(user: CurrentUser) -> dict:
    if not user["is_trainer"]:
        raise ApiError(403, "not_trainer", "Activa el modo entrenador primero.")
    return user


Trainer = Annotated[dict, Depends(require_trainer)]
