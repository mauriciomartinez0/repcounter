"""Reclamar la cuenta de un cliente administrado.

Un cliente administrado es un cliente sin la app que creó el entrenador
(POST /trainer/clients): una fila de users con managed_by = entrenador, sin
forma de iniciar sesión. Cuando la persona descarga la app, el entrenador le
da un código (POST /trainer/clients/{cid}/claim-code) y la persona:

- Crea su cuenta con él (POST /auth/register o /auth/google con `claimCode`):
  el usuario administrado SE CONVIERTE en su cuenta. Mismo id, mismo
  historial, el vínculo con el entrenador sigue activo.
- O lo acepta desde la cuenta que ya tenía (POST /claims/{code}/accept): sus
  rutinas y sesiones pasan a esa cuenta, el usuario administrado se borra y
  queda en client_moves a qué id se movió (las rutas del entrenador con el id
  viejo responden 410 `client_moved`).

Orden de los bloqueos (para que dos operaciones a la vez esperen en lugar de
trabarse): fila del entrenador (compartido) → vínculo del cliente
administrado → código → usuario administrado. Las rutas del entrenador
bloquean el vínculo en modo compartido (ClientScope), así que aceptar espera a
que terminen las que están en curso y las siguientes ya ven el 410.
"""

from datetime import UTC, datetime
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Path
from psycopg import AsyncConnection, errors

from app.deps import Conn, CurrentUser
from app.errors import ApiError
from app.ratelimit import limit
from app.schemas import ClaimAccepted, ClaimPreview, NameOnly, Person
from app.security import hash_claim_code

router = APIRouter(prefix="/claims", tags=["entrenador"])

CLAIM_DAYS = 7

# TODO: igual que las invitaciones, el límite vive en memoria (app/ratelimit.py).
_claim_limit = Depends(limit("claim", 20, 900))

Code = Annotated[str, Path(min_length=4, max_length=32)]


def normalize(code: str) -> str:
    """El cliente puede escribirlo en minúsculas, con espacios o guiones."""
    return "".join(c for c in code.upper() if c.isalnum())


async def _find(
    conn: AsyncConnection, code: str, lock: bool = False, any_trainer: bool = False
) -> dict:
    """El código con los nombres del entrenador y del cliente. 404 si no
    existe, si se anuló o si quien lo creó ya no es entrenador (vuelve a
    servir si reactiva el modo entrenador y no venció).

    Con `lock`, bloquea en modo compartido la fila del entrenador (así no
    desactiva el modo entrenador a la mitad) y después el código.

    Con `any_trainer`, no exige que siga siendo entrenador (quien llama lo
    revisa después)."""
    code_hash = hash_claim_code(normalize(code))
    if lock:
        await conn.execute(
            """
            SELECT 1 FROM users
             WHERE id = (SELECT trainer_id FROM client_claims WHERE code_hash = %s)
               FOR SHARE
            """,
            (code_hash,),
        )
    cur = await conn.execute(
        f"""
        SELECT c.*, t.name AS trainer_name, t.is_trainer, u.name AS client_name
          FROM client_claims c
          JOIN users t ON t.id = c.trainer_id
          LEFT JOIN users u ON u.id = c.client_id AND u.managed_by = c.trainer_id
         WHERE c.code_hash = %s
         {"FOR UPDATE OF c" if lock else ""}
        """,
        (code_hash,),
    )
    claim = await cur.fetchone()
    if claim is None or not (any_trainer or claim["is_trainer"]):
        raise ApiError(404, "claim_not_found", "Ese código no existe.")
    return claim


def _ensure_usable(claim: dict) -> None:
    if claim["used_at"] is not None:
        raise ApiError(410, "claim_used", "Ese código ya se usó.")
    if claim["expires_at"] <= datetime.now(UTC):
        raise ApiError(410, "claim_expired", "Ese código ya venció. Pide otro.")
    if claim["client_name"] is None:
        # El cliente se borró o ya no es administrado.
        raise ApiError(404, "claim_not_found", "Ese código no existe.")


async def _lock_managed(conn: AsyncConnection, claim: dict) -> None:
    cur = await conn.execute(
        "SELECT 1 FROM users WHERE id = %s AND managed_by = %s FOR UPDATE",
        (claim["client_id"], claim["trainer_id"]),
    )
    if await cur.fetchone() is None:
        raise ApiError(404, "claim_not_found", "Ese código no existe.")


async def _link(conn: AsyncConnection, trainer_id: UUID, client_id: UUID) -> None:
    """Vínculo activo entrenador → cliente; si ya había uno, se deja ese."""
    await conn.execute(
        """
        INSERT INTO trainer_clients (trainer_id, client_id) VALUES (%s, %s)
        ON CONFLICT (trainer_id, client_id) WHERE ended_at IS NULL DO NOTHING
        """,
        (trainer_id, client_id),
    )


# --- Cuenta nueva (lo usa app/routers/auth.py) ---------------------------------


async def become_account(
    conn: AsyncConnection,
    code: str,
    *,
    name: str,
    email: str,
    password_hash: str | None = None,
    google_sub: str | None = None,
) -> dict:
    """El cliente administrado del código pasa a ser una cuenta normal con
    estas credenciales. Devuelve la fila de users. Si el correo ya tiene
    cuenta, 409 `email_taken` y (como toda la petición se deshace) el código
    sigue sin usar."""
    claim = await _find(conn, code, lock=True)
    _ensure_usable(claim)
    await _lock_managed(conn, claim)
    try:
        cur = await conn.execute(
            """
            UPDATE users
               SET name = %s, email = %s, password_hash = %s, google_sub = %s,
                   managed_by = NULL
             WHERE id = %s
            RETURNING *
            """,
            (name, email, password_hash, google_sub, claim["client_id"]),
        )
    except errors.UniqueViolation:
        raise ApiError(409, "email_taken", "Ya existe una cuenta con ese correo.") from None
    user = await cur.fetchone()
    await conn.execute(
        "UPDATE client_claims SET used_at = now(), used_by = %s WHERE id = %s",
        (user["id"], claim["id"]),
    )
    await _link(conn, claim["trainer_id"], user["id"])
    return user


# --- Rutas ------------------------------------------------------------------


@router.get("/{code}", dependencies=[_claim_limit])
async def preview_claim(code: Code, conn: Conn) -> ClaimPreview:
    """Sin sesión iniciada: la app lo muestra antes de crear la cuenta o de
    entrar a la que ya tiene."""
    claim = await _find(conn, code)
    _ensure_usable(claim)
    cur = await conn.execute(
        "SELECT count(*) AS n FROM workout_sessions WHERE user_id = %s AND deleted_at IS NULL",
        (claim["client_id"],),
    )
    return ClaimPreview(
        trainer=NameOnly(name=claim["trainer_name"]),
        client=NameOnly(name=claim["client_name"]),
        sessions=(await cur.fetchone())["n"],
    )


@router.post("/{code}/accept", dependencies=[_claim_limit])
async def accept_claim(code: Code, user: CurrentUser, conn: Conn) -> ClaimAccepted:
    """Mueve las rutinas y sesiones (con sus series) del cliente administrado
    a esta cuenta, deja un vínculo activo con el entrenador (el que ya hubiera,
    si había) y borra al cliente administrado. Repetirla (la respuesta se
    perdió) responde lo mismo."""
    me = user["id"]
    code_hash = hash_claim_code(normalize(code))
    await conn.execute(
        """
        SELECT 1 FROM users
         WHERE id = (SELECT trainer_id FROM client_claims WHERE code_hash = %s)
           FOR SHARE
        """,
        (code_hash,),
    )
    # Espera a que terminen las peticiones del entrenador sobre este cliente
    # que ya empezaron (tienen el vínculo en modo compartido); las siguientes
    # esperan a esta y ven el 410 client_moved.
    await conn.execute(
        """
        SELECT 1 FROM trainer_clients
         WHERE client_id = (SELECT client_id FROM client_claims WHERE code_hash = %s)
           AND trainer_id = (SELECT trainer_id FROM client_claims WHERE code_hash = %s)
           AND ended_at IS NULL
           FOR UPDATE
        """,
        (code_hash, code_hash),
    )
    claim = await _find(conn, code, lock=True, any_trainer=True)
    trainer = Person(id=claim["trainer_id"], name=claim["trainer_name"])
    if claim["used_at"] is not None and claim["used_by"] == me:
        cur = await conn.execute(
            "SELECT * FROM client_moves WHERE claim_id = %s AND new_id = %s",
            (claim["id"], me),
        )
        move = await cur.fetchone()
        if move is not None:
            return ClaimAccepted(
                trainer=trainer,
                moved_routines=move["moved_routines"],
                moved_sessions=move["moved_sessions"],
            )
    # El reintento responde igual aunque el entrenador haya apagado el modo
    # entrenador entretanto; un código sin usar, no.
    if not claim["is_trainer"]:
        raise ApiError(404, "claim_not_found", "Ese código no existe.")
    if claim["trainer_id"] == me:
        raise ApiError(422, "own_claim", "No puedes reclamar a tu propio cliente.")
    _ensure_usable(claim)
    await _lock_managed(conn, claim)
    old = claim["client_id"]

    # Las sesiones referencian (user_id, routine_id): se cambia el dueño de
    # las dos tablas y la llave se revisa al final (ver 012_managed_clients.sql).
    # updated_at = clock_timestamp(): cada fila con su propia hora, posterior a
    # la espera de los bloqueos, para que la sincronización por páginas avance
    # y el teléfono de quien acepta las reciba (ver 013_explicit_updated_at.sql).
    await conn.execute("SET CONSTRAINTS workout_sessions_user_id_routine_id_fkey DEFERRED")
    cur = await conn.execute(
        """
        WITH moved AS (UPDATE routines SET user_id = %s, updated_at = clock_timestamp()
           WHERE user_id = %s RETURNING deleted_at)
        SELECT count(*) FILTER (WHERE deleted_at IS NULL) AS n FROM moved
        """,
        (me, old),
    )
    moved_routines = (await cur.fetchone())["n"]
    # Las series siguen a su sesión (set_records.session_id).
    cur = await conn.execute(
        """
        WITH moved AS (
          UPDATE workout_sessions SET user_id = %s, updated_at = clock_timestamp()
           WHERE user_id = %s RETURNING deleted_at
        )
        SELECT count(*) FILTER (WHERE deleted_at IS NULL) AS n FROM moved
        """,
        (me, old),
    )
    moved_sessions = (await cur.fetchone())["n"]
    await conn.execute("SET CONSTRAINTS workout_sessions_user_id_routine_id_fkey IMMEDIATE")

    await _link(conn, claim["trainer_id"], me)
    await conn.execute(
        "UPDATE client_claims SET used_at = now(), used_by = %s WHERE id = %s",
        (me, claim["id"]),
    )
    await conn.execute(
        """
        INSERT INTO client_moves
          (old_id, new_id, trainer_id, claim_id, moved_routines, moved_sessions)
        VALUES (%s, %s, %s, %s, %s, %s)
        """,
        (old, me, claim["trainer_id"], claim["id"], moved_routines, moved_sessions),
    )
    # Se lleva su vínculo, sus códigos pendientes (no hay otro: este ya se
    # usó) y nada más: sus datos ya no son suyos.
    await conn.execute("DELETE FROM users WHERE id = %s", (old,))
    return ClaimAccepted(
        trainer=trainer, moved_routines=moved_routines, moved_sessions=moved_sessions
    )
