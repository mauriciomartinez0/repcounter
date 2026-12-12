"""Sesiones de entrenamiento.

El teléfono guarda cada sesión terminada en una cola local y la sube cuando
hay internet. Como la red puede caerse después de que el servidor guardó pero
antes de que llegue la respuesta, el teléfono va a reintentar sesiones que ya
están guardadas. Por eso:

- El id lo genera el teléfono al empezar el entrenamiento.
- Subir un id que ya existe no vuelve a guardar nada: responde "duplicate"
  con la versión guardada, y el teléfono la saca de la cola igual que con
  "created".
- Desde el historial se pueden corregir (PUT, gana la edición posterior,
  como en las rutinas) y borrar (DELETE deja una "lápida" para que el borrado
  llegue a los demás teléfonos por la sincronización).

Las mismas rutas existen para el entrenador en /trainer/clients/{cid}/sessions
(ver make_router): las sesiones que sube quedan en la cuenta del cliente con
`recordedBy` = entrenador. El cliente puede corregir o borrar cualquiera de
sus sesiones; el entrenador, solo las que grabó él.
"""

import base64
from datetime import UTC, datetime, timedelta
from typing import Any, Literal
from uuid import UUID

from fastapi import APIRouter, Query, Response, status
from psycopg import AsyncConnection, errors
from psycopg.types.json import Jsonb
from pydantic import ValidationError

from app.config import get_settings
from app.deps import Conn, OwnScope, Scope
from app.errors import ApiError
from app.routers.routines import check_exercises
from app.schemas import (
    Session,
    SessionBatchIn,
    SessionBatchItem,
    SessionBatchResult,
    SessionChanges,
    SessionEdit,
    SessionIn,
    SessionPage,
    SessionUploadResult,
    SessionWriteResult,
    SetRecord,
)

MAX_CLOCK_SKEW = timedelta(hours=24)
SYNC_PAGE = 200

_SELECT = """
SELECT s.*,
       COALESCE(t.volume_kg, 0)::float AS volume_kg,
       COALESCE(
         (SELECT json_agg(json_build_object(
                   'exerciseId', r.exercise_id, 'setNumber', r.set_number,
                   'reps', r.reps, 'targetReps', r.target_reps,
                   'weightKg', r.weight_kg, 'meanVelocity', r.mean_velocity,
                   'rangeDegrees', r.range_degrees, 'completedAt', r.completed_at,
                   'trace', r.trace)
                   ORDER BY r.position)
            FROM set_records r WHERE r.session_id = s.id),
         '[]') AS sets
  FROM workout_sessions s
  LEFT JOIN session_totals t ON t.session_id = s.id
"""


def _session(row: dict) -> Session:
    return Session(
        id=row["id"],
        routine_id=row["routine_id"],
        title=row["title"],
        started_at=row["started_at"],
        ended_at=row["ended_at"],
        planned_exercises=row["planned_exercises"],
        received_at=row["received_at"],
        edited_at=row["edited_at"],
        deleted_at=row["deleted_at"],
        volume_kg=row["volume_kg"],
        recorded_by=row["recorded_by"],
        sets=[SetRecord.model_validate(s) for s in row["sets"]],
    )


async def _load_one(conn: AsyncConnection, session_id: UUID) -> Session:
    cur = await conn.execute(_SELECT + " WHERE s.id = %s", (session_id,))
    return _session(await cur.fetchone())


async def _existing_owner(conn: AsyncConnection, session_id: UUID) -> UUID | None:
    cur = await conn.execute("SELECT user_id FROM workout_sessions WHERE id = %s", (session_id,))
    row = await cur.fetchone()
    return row["user_id"] if row else None


async def store_session(
    conn: AsyncConnection, user_id: UUID, body: SessionIn, recorded_by: UUID | None = None
) -> tuple[Literal["created", "duplicate"], Session]:
    """Guarda la sesión en la cuenta `user_id`. `recorded_by`: el entrenador
    que la sube por su cliente (None si la sube el propio usuario)."""
    # Primero, ¿es un reintento? Así un reintento siempre se acepta aunque
    # algo de lo que referencia haya cambiado desde la primera subida. Un
    # entrenador que reintenta una sesión de su cliente también cae aquí: el
    # dueño es el cliente en los dos casos.
    owner = await _existing_owner(conn, body.id)
    if owner is not None:
        if owner != user_id:
            raise ApiError(409, "id_conflict", "Ese id ya está en uso. Genera otro.")
        return "duplicate", await _load_one(conn, body.id)

    if body.started_at > datetime.now(UTC) + MAX_CLOCK_SKEW:
        raise ApiError(422, "clock_skew", "La hora del teléfono no es correcta.")
    await check_exercises(conn, {s.exercise_id for s in body.sets})
    if body.routine_id is not None:
        # Las rutinas borradas siguen en la base como "lápida", así que una
        # sesión con una rutina borrada después también entra.
        cur = await conn.execute(
            "SELECT 1 FROM routines WHERE id = %s AND user_id = %s",
            (body.routine_id, user_id),
        )
        if await cur.fetchone() is None:
            raise ApiError(
                422,
                "unknown_routine",
                "La rutina de esta sesión no está en el servidor. Sube las "
                "rutinas antes que las sesiones.",
            )

    cur = await conn.execute(
        """
        INSERT INTO workout_sessions
          (id, user_id, routine_id, title, started_at, ended_at, planned_exercises,
           recorded_by)
        VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
        ON CONFLICT (id) DO NOTHING
        RETURNING id
        """,
        (
            body.id, user_id, body.routine_id, body.title,
            body.started_at, body.ended_at, body.planned_exercises, recorded_by,
        ),
    )
    if await cur.fetchone() is None:
        # Otra petición con la misma sesión ganó la carrera hace un instante.
        if await _existing_owner(conn, body.id) != user_id:
            raise ApiError(409, "id_conflict", "Ese id ya está en uso. Genera otro.")
        return "duplicate", await _load_one(conn, body.id)

    await _insert_sets(conn, body.id, body.sets)
    return "created", await _load_one(conn, body.id)


async def _insert_sets(conn: AsyncConnection, session_id: UUID, sets: list[SetRecord]) -> None:
    async with conn.cursor() as c:
        await c.executemany(
            """
            INSERT INTO set_records
              (session_id, position, exercise_id, set_number, reps, target_reps,
               weight_kg, mean_velocity, range_degrees, completed_at, trace)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
            """,
            [
                (
                    session_id, pos, s.exercise_id, s.set_number, s.reps, s.target_reps,
                    s.weight_kg, s.mean_velocity, s.range_degrees, s.completed_at,
                    Jsonb(s.trace.model_dump(by_alias=True)) if s.trace else None,
                )
                for pos, s in enumerate(sets, start=1)
            ],
        )


def _encode_cursor(started_at: datetime, session_id: UUID) -> str:
    raw = f"{started_at.isoformat()}|{session_id}"
    return base64.urlsafe_b64encode(raw.encode()).decode()


def _decode_cursor(cursor: str) -> tuple[datetime, UUID]:
    try:
        started, sid = base64.urlsafe_b64decode(cursor.encode()).decode().split("|")
        return datetime.fromisoformat(started), UUID(sid)
    except ValueError:
        raise ApiError(400, "invalid_cursor", "El cursor no es válido.") from None


# --- Núcleo: cada función recibe de quién son los datos (Scope) ---------------


async def upload_batch(
    conn: AsyncConnection, scope: Scope, body: SessionBatchIn
) -> SessionBatchResult:
    limit = get_settings().max_batch_sessions
    if len(body.sessions) > limit:
        raise ApiError(413, "batch_too_large", f"Máximo {limit} sesiones por envío.")

    results: list[SessionBatchItem] = []
    for raw in body.sessions:
        try:
            session = SessionIn.model_validate(raw)
        except ValidationError as exc:
            try:
                raw_id = UUID(str(raw.get("id")))
            except ValueError:
                raise ApiError(
                    422, "validation_error", "Una sesión del lote no tiene un id válido."
                ) from None
            results.append(SessionBatchItem(
                id=raw_id,
                status="rejected",
                error={"code": "validation_error", "message": str(exc.errors()[0]["msg"])},
            ))
            continue
        try:
            # Punto de guardado: si esta sesión falla, solo se deshace ella.
            async with conn.transaction():
                result, _ = await store_session(conn, scope.owner_id, session, scope.trainer_id)
            results.append(SessionBatchItem(id=session.id, status=result))
        except ApiError as exc:
            results.append(SessionBatchItem(
                id=session.id, status="rejected", error={"code": exc.code, "message": exc.message}
            ))
        except errors.IntegrityError:
            results.append(SessionBatchItem(
                id=session.id,
                status="rejected",
                error={"code": "invalid_session", "message": "La sesión tiene datos inválidos."},
            ))
    return SessionBatchResult(results=results)


async def list_sessions(
    conn: AsyncConnection, scope: Scope, cursor: str | None, limit: int
) -> SessionPage:
    if cursor is None:
        where, params = "s.user_id = %s AND s.deleted_at IS NULL", (scope.owner_id,)
    else:
        started, sid = _decode_cursor(cursor)
        where = "s.user_id = %s AND s.deleted_at IS NULL AND (s.started_at, s.id) < (%s, %s)"
        params = (scope.owner_id, started, sid)
    cur = await conn.execute(
        _SELECT + f" WHERE {where} ORDER BY s.started_at DESC, s.id DESC LIMIT %s",
        (*params, limit + 1),
    )
    rows = await cur.fetchall()
    page = rows[:limit]
    next_cursor = (
        _encode_cursor(page[-1]["started_at"], page[-1]["id"]) if len(rows) > limit else None
    )
    return SessionPage(sessions=[_session(r) for r in page], next_cursor=next_cursor)


async def sync_sessions(conn: AsyncConnection, scope: Scope, since: datetime) -> SessionChanges:
    cur = await conn.execute("SELECT clock_timestamp() - interval '1 minute' AS t")
    server_time = (await cur.fetchone())["t"]
    cur = await conn.execute(
        _SELECT + " WHERE s.user_id = %s AND s.updated_at >= %s ORDER BY s.updated_at LIMIT %s",
        (scope.owner_id, since, SYNC_PAGE),
    )
    rows = await cur.fetchall()
    has_more = len(rows) == SYNC_PAGE
    if has_more:
        # La página nunca termina a la mitad de un grupo con la misma hora: se
        # agregan todas las que faltan de ese grupo (sin límite) y el cursor
        # siguiente empieza justo después. Si no, con más de SYNC_PAGE filas
        # iguales la sincronización repetiría la misma página para siempre.
        last = rows[-1]["updated_at"]
        cur = await conn.execute(
            _SELECT + " WHERE s.user_id = %s AND s.updated_at = %s AND NOT (s.id = ANY(%s))",
            (scope.owner_id, last, [r["id"] for r in rows]),
        )
        rows += await cur.fetchall()
        server_time = last + timedelta(microseconds=1)
    return SessionChanges(
        sessions=[_session(r) for r in rows], server_time=server_time, has_more=has_more
    )


async def get_session(conn: AsyncConnection, scope: Scope, session_id: UUID) -> Session:
    cur = await conn.execute(
        _SELECT + " WHERE s.id = %s AND s.user_id = %s AND s.deleted_at IS NULL",
        (session_id, scope.owner_id),
    )
    row = await cur.fetchone()
    if row is None:
        raise ApiError(404, "session_not_found", "Esa sesión no existe.")
    return _session(row)


def _ensure_may_write(scope: Scope, existing: dict) -> None:
    """El cliente puede corregir o borrar cualquiera de sus sesiones; el
    entrenador, solo las que grabó él."""
    if scope.trainer_id is not None and existing["recorded_by"] != scope.trainer_id:
        raise ApiError(
            403,
            "session_not_recorded_by_trainer",
            "Solo puedes cambiar las sesiones que grabaste tú.",
        )


async def edit_session(
    conn: AsyncConnection, scope: Scope, session_id: UUID, body: SessionEdit
) -> SessionWriteResult:
    if body.edited_at > datetime.now(UTC) + MAX_CLOCK_SKEW:
        raise ApiError(422, "clock_skew", "La hora del teléfono no es correcta.")
    if body.started_at is not None and body.started_at > datetime.now(UTC) + MAX_CLOCK_SKEW:
        raise ApiError(422, "clock_skew", "La sesión no puede empezar en el futuro.")
    await check_exercises(conn, {s.exercise_id for s in body.sets})

    cur = await conn.execute(
        """
        SELECT user_id, edited_at, deleted_at, recorded_by
          FROM workout_sessions WHERE id = %s FOR UPDATE
        """,
        (session_id,),
    )
    existing = await cur.fetchone()
    if existing is None or existing["user_id"] != scope.owner_id:
        raise ApiError(404, "session_not_found", "Esa sesión no existe.")
    if existing["deleted_at"] is not None:
        raise ApiError(410, "session_deleted", "Esa sesión se borró en otro dispositivo.")
    _ensure_may_write(scope, existing)
    if existing["edited_at"] is not None and existing["edited_at"] > body.edited_at:
        # El servidor tiene una edición posterior: gana esa.
        return SessionWriteResult(session=await _load_one(conn, session_id), applied=False)

    await conn.execute(
        """
        UPDATE workout_sessions
           SET edited_at = %s,
               started_at = COALESCE(%s, started_at),
               ended_at = COALESCE(%s, ended_at),
               title = COALESCE(%s, title)
         WHERE id = %s
        """,
        (body.edited_at, body.started_at, body.ended_at, body.title, session_id),
    )
    await conn.execute("DELETE FROM set_records WHERE session_id = %s", (session_id,))
    await _insert_sets(conn, session_id, body.sets)
    return SessionWriteResult(session=await _load_one(conn, session_id), applied=True)


async def delete_session(conn: AsyncConnection, scope: Scope, session_id: UUID) -> None:
    cur = await conn.execute(
        """
        SELECT recorded_by FROM workout_sessions
         WHERE id = %s AND user_id = %s AND deleted_at IS NULL
           FOR UPDATE
        """,
        (session_id, scope.owner_id),
    )
    existing = await cur.fetchone()
    if existing is None:
        return
    _ensure_may_write(scope, existing)
    await conn.execute(
        "UPDATE workout_sessions SET deleted_at = now() WHERE id = %s", (session_id,)
    )
    await conn.execute("DELETE FROM set_records WHERE session_id = %s", (session_id,))


# --- Rutas ------------------------------------------------------------------


def make_router(scope_dep: Any, **kwargs) -> APIRouter:
    """Las rutas de sesiones para un tipo de Scope: OwnScope en /sessions,
    ClientScope en /trainer/clients/{cid}/sessions."""
    router = APIRouter(**kwargs)

    @router.post("", responses={200: {"description": "Ya existía (reintento)"}})
    async def upload_session_route(
        body: SessionIn, scope: scope_dep, conn: Conn, response: Response
    ) -> SessionUploadResult:
        """201 si se guardó ahora, 200 si ya estaba guardada (reintento)."""
        result, session = await store_session(conn, scope.owner_id, body, scope.trainer_id)
        response.status_code = (
            status.HTTP_201_CREATED if result == "created" else status.HTTP_200_OK
        )
        return SessionUploadResult(status=result, session=session)

    @router.post("/batch")
    async def upload_batch_route(
        body: SessionBatchIn, scope: scope_dep, conn: Conn
    ) -> SessionBatchResult:
        """Sube la cola completa de una vez. Cada sesión se guarda o se rechaza
        por separado; el teléfono saca de la cola las "created", "duplicate" y
        "rejected" (estas últimas avisando al usuario)."""
        return await upload_batch(conn, scope, body)

    @router.get("")
    async def list_sessions_route(
        scope: scope_dep,
        conn: Conn,
        cursor: str | None = None,
        limit: int = Query(default=20, ge=1, le=100),
    ) -> SessionPage:
        """Historial, de la más reciente a la más antigua, por páginas."""
        return await list_sessions(conn, scope, cursor, limit)

    @router.get("/sync")
    async def sync_sessions_route(scope: scope_dep, conn: Conn, since: datetime) -> SessionChanges:
        """Sesiones que cambiaron en el servidor desde `since`: las que subió otro
        teléfono, las corregidas y las borradas (con `deletedAt` y sin series).
        Puede repetir alguna ya recibida; como el id es el mismo, el teléfono
        simplemente la reemplaza."""
        return await sync_sessions(conn, scope, since)

    @router.get("/{session_id}")
    async def get_session_route(session_id: UUID, scope: scope_dep, conn: Conn) -> Session:
        return await get_session(conn, scope, session_id)

    @router.put("/{session_id}")
    async def edit_session_route(
        session_id: UUID, body: SessionEdit, scope: scope_dep, conn: Conn
    ) -> SessionWriteResult:
        """Corrige una sesión ya subida: reemplaza todas sus series y, si vienen,
        la hora de inicio y de fin y el nombre. Para dejarla sin series, se borra
        con DELETE. El entrenador solo puede corregir las que grabó él (403
        `session_not_recorded_by_trainer`)."""
        return await edit_session(conn, scope, session_id, body)

    @router.delete("/{session_id}", status_code=status.HTTP_204_NO_CONTENT)
    async def delete_session_route(session_id: UUID, scope: scope_dep, conn: Conn) -> None:
        """Idempotente. Si la sesión nunca llegó al servidor, también responde 204.
        Sus series se borran, así que deja de contar en el progreso."""
        await delete_session(conn, scope, session_id)

    return router


router = make_router(OwnScope, prefix="/sessions", tags=["sesiones"])
