"""Rutinas con sincronización para uso sin conexión.

- El teléfono crea el UUID y escribe con PUT /routines/{id}: crear y editar
  son la misma operación, y repetirla da el mismo resultado.
- Si dos teléfonos editaron sin conexión, gana la edición más reciente según
  `editedAt` (la hora del teléfono al editar).
- Borrar deja una "lápida": GET /routines?since=... la devuelve con
  `deletedAt` para que los demás teléfonos también la quiten.

Las mismas rutas existen para el entrenador en
/trainer/clients/{cid}/routines (ver make_router y app/routers/trainer.py):
lo que escribe el entrenador queda con `assignedBy` y, mientras el vínculo
siga activo, el cliente no puede editarlo ni borrarlo.
"""

from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import UUID

from fastapi import APIRouter, Response, status
from psycopg import AsyncConnection

from app.deps import Conn, OwnScope, Scope
from app.errors import ApiError
from app.schemas import (
    AssignRoutineIn,
    Routine,
    RoutineChanges,
    RoutineIn,
    RoutineItem,
    RoutineWriteResult,
)

# Margen para no perder cambios de transacciones que terminaron justo
# mientras se leía; repetir algunos en la siguiente sincronización no hace daño.
SYNC_OVERLAP = timedelta(minutes=1)

# Un teléfono con la hora muy adelantada ganaría todas las ediciones.
MAX_CLOCK_SKEW = timedelta(hours=24)


async def _load(conn: AsyncConnection, where: str, params: tuple) -> list[Routine]:
    cur = await conn.execute(
        f"""
        SELECT r.*,
               COALESCE(
                 json_agg(json_build_object(
                   'exerciseId', i.exercise_id, 'sets', i.sets, 'reps', i.reps,
                   'weightKg', i.weight_kg, 'restSeconds', i.rest_seconds,
                   'alternativeIds', i.alternative_ids,
                   'supersetGroup', i.superset_group)
                   ORDER BY i.position) FILTER (WHERE i.routine_id IS NOT NULL),
                 '[]') AS items
          FROM routines r
          LEFT JOIN routine_items i ON i.routine_id = r.id
         WHERE {where}
         GROUP BY r.id
         ORDER BY r.created_at
        """,
        params,
    )
    return [
        Routine(
            id=r["id"],
            name=r["name"],
            items=[RoutineItem.model_validate(i) for i in r["items"]],
            created_at=r["created_at"],
            edited_at=r["edited_at"],
            updated_at=r["updated_at"],
            deleted_at=r["deleted_at"],
            assigned_by=r["assigned_by"],
            source_routine_id=r["source_routine_id"],
        )
        for r in await cur.fetchall()
    ]


async def check_exercises(conn: AsyncConnection, ids: set[str]) -> None:
    if not ids:
        return
    cur = await conn.execute("SELECT id FROM exercises WHERE id = ANY(%s)", (list(ids),))
    missing = ids - {r["id"] for r in await cur.fetchall()}
    if missing:
        raise ApiError(
            422, "unknown_exercise", "Hay ejercicios que no existen.", exerciseIds=sorted(missing)
        )


async def _ensure_may_write(conn: AsyncConnection, scope: Scope, existing: dict) -> None:
    """Quién puede editar o borrar una rutina que ya existe:

    - El entrenador, solo las que asignó él; las que creó el cliente (u otro
      entrenador) las puede ver pero no cambiar.
    - El cliente, cualquiera salvo las de un entrenador con el que el vínculo
      siga activo. Al terminar el vínculo, también esas."""
    if scope.trainer_id is not None:
        if existing["assigned_by"] != scope.trainer_id:
            raise ApiError(
                403,
                "routine_not_assigned_by_trainer",
                "Solo puedes cambiar las rutinas que asignaste tú.",
            )
        return
    if existing["assigned_by"] is None:
        return
    cur = await conn.execute(
        """
        SELECT 1 FROM trainer_clients l
          JOIN users t ON t.id = l.trainer_id AND t.is_trainer
         WHERE l.trainer_id = %s AND l.client_id = %s AND l.ended_at IS NULL
        """,
        (existing["assigned_by"], scope.owner_id),
    )
    if await cur.fetchone() is not None:
        raise ApiError(
            403,
            "routine_managed_by_trainer",
            "Esta rutina la administra tu entrenador. Puedes duplicarla para cambiarla.",
        )


# --- Núcleo: cada función recibe de quién son los datos (Scope) ---------------


async def list_routines(
    conn: AsyncConnection, scope: Scope, since: datetime | None
) -> RoutineChanges:
    cur = await conn.execute("SELECT clock_timestamp() AS now")
    server_time = (await cur.fetchone())["now"] - SYNC_OVERLAP
    if since is None:
        routines = await _load(
            conn, "r.user_id = %s AND r.deleted_at IS NULL", (scope.owner_id,)
        )
    else:
        routines = await _load(
            conn, "r.user_id = %s AND r.updated_at > %s", (scope.owner_id, since)
        )
    return RoutineChanges(routines=routines, server_time=server_time)


async def get_routine(conn: AsyncConnection, scope: Scope, routine_id: UUID) -> Routine:
    found = await _load(conn, "r.id = %s AND r.user_id = %s", (routine_id, scope.owner_id))
    if not found:
        raise ApiError(404, "routine_not_found", "Esa rutina no existe.")
    return found[0]


async def put_routine(
    conn: AsyncConnection, scope: Scope, routine_id: UUID, body: RoutineIn
) -> RoutineWriteResult:
    if body.edited_at > datetime.now(UTC) + MAX_CLOCK_SKEW:
        raise ApiError(422, "clock_skew", "La hora del teléfono no es correcta.")
    await check_exercises(
        conn, {e for i in body.items for e in (i.exercise_id, *i.alternative_ids)}
    )

    cur = await conn.execute(
        """
        SELECT user_id, edited_at, deleted_at, assigned_by
          FROM routines WHERE id = %s FOR UPDATE
        """,
        (routine_id,),
    )
    existing = await cur.fetchone()
    if existing is not None:
        if existing["user_id"] != scope.owner_id:
            # Un UUID repetido entre usuarios no debería pasar nunca; no se
            # dice de quién es.
            raise ApiError(409, "id_conflict", "Ese id ya está en uso. Genera otro.")
        if existing["deleted_at"] is not None:
            raise ApiError(410, "routine_deleted", "Esa rutina se borró en otro dispositivo.")
        await _ensure_may_write(conn, scope, existing)
        if existing["edited_at"] > body.edited_at:
            # El servidor tiene una edición posterior: gana esa.
            current = await _load(conn, "r.id = %s", (routine_id,))
            return RoutineWriteResult(routine=current[0], applied=False)
        # assigned_by no cambia: el entrenador solo edita las suyas, y el
        # cliente (ya sin vínculo) conserva quién la asignó.
        await conn.execute(
            "UPDATE routines SET name = %s, edited_at = %s WHERE id = %s",
            (body.name, body.edited_at, routine_id),
        )
        await conn.execute("DELETE FROM routine_items WHERE routine_id = %s", (routine_id,))
    else:
        await conn.execute(
            """
            INSERT INTO routines (id, user_id, name, edited_at, assigned_by)
            VALUES (%s, %s, %s, %s, %s)
            """,
            (routine_id, scope.owner_id, body.name, body.edited_at, scope.trainer_id),
        )

    if body.items:
        async with conn.cursor() as cur:
            await cur.executemany(
                """
                INSERT INTO routine_items
                  (routine_id, position, exercise_id, sets, reps, weight_kg, rest_seconds,
                   alternative_ids, superset_group)
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
                """,
                [
                    (routine_id, pos, i.exercise_id, i.sets, i.reps, i.weight_kg, i.rest_seconds,
                     i.alternative_ids, i.superset_group)
                    for pos, i in enumerate(body.items, start=1)
                ],
            )
    saved = await _load(conn, "r.id = %s", (routine_id,))
    return RoutineWriteResult(routine=saved[0], applied=True)


async def delete_routine(conn: AsyncConnection, scope: Scope, routine_id: UUID) -> None:
    cur = await conn.execute(
        """
        SELECT assigned_by FROM routines
         WHERE id = %s AND user_id = %s AND deleted_at IS NULL
           FOR UPDATE
        """,
        (routine_id, scope.owner_id),
    )
    existing = await cur.fetchone()
    if existing is None:
        return
    await _ensure_may_write(conn, scope, existing)
    await conn.execute("UPDATE routines SET deleted_at = now() WHERE id = %s", (routine_id,))
    await conn.execute("DELETE FROM routine_items WHERE routine_id = %s", (routine_id,))


async def assign_routine(
    conn: AsyncConnection, scope: Scope, body: AssignRoutineIn
) -> tuple[bool, Routine]:
    """Copia una rutina del entrenador a la cuenta del cliente. Devuelve
    (creada ahora, copia). Repetir con el mismo newId devuelve la misma copia."""
    assert scope.trainer_id is not None
    cur = await conn.execute(
        "SELECT user_id, source_routine_id, deleted_at FROM routines WHERE id = %s",
        (body.new_id,),
    )
    existing = await cur.fetchone()
    if existing is not None:
        if existing["user_id"] == scope.owner_id and existing["source_routine_id"] == body.template_id:
            if existing["deleted_at"] is not None:
                raise ApiError(410, "routine_deleted", "Esa rutina ya se borró. Asígnala con otro id.")
            return False, (await _load(conn, "r.id = %s", (body.new_id,)))[0]
        raise ApiError(409, "id_conflict", "Ese id ya está en uso. Genera otro.")

    cur = await conn.execute(
        "SELECT name FROM routines WHERE id = %s AND user_id = %s AND deleted_at IS NULL",
        (body.template_id, scope.trainer_id),
    )
    template = await cur.fetchone()
    if template is None:
        raise ApiError(404, "routine_not_found", "Esa rutina no existe.")

    cur = await conn.execute(
        """
        INSERT INTO routines (id, user_id, name, edited_at, assigned_by, source_routine_id)
        VALUES (%s, %s, %s, now(), %s, %s)
        ON CONFLICT (id) DO NOTHING
        RETURNING id
        """,
        (body.new_id, scope.owner_id, template["name"], scope.trainer_id, body.template_id),
    )
    if await cur.fetchone() is None:
        # Otra petición con el mismo newId ganó la carrera hace un instante.
        return await assign_routine(conn, scope, body)
    await conn.execute(
        """
        INSERT INTO routine_items
          (routine_id, position, exercise_id, sets, reps, weight_kg, rest_seconds,
           alternative_ids, superset_group)
        SELECT %s, position, exercise_id, sets, reps, weight_kg, rest_seconds,
               alternative_ids, superset_group
          FROM routine_items WHERE routine_id = %s
        """,
        (body.new_id, body.template_id),
    )
    return True, (await _load(conn, "r.id = %s", (body.new_id,)))[0]


# --- Rutas ------------------------------------------------------------------


def make_router(scope_dep: Any, **kwargs) -> APIRouter:
    """Las rutas de rutinas para un tipo de Scope: OwnScope en /routines,
    ClientScope en /trainer/clients/{cid}/routines."""
    router = APIRouter(**kwargs)

    @router.get("")
    async def list_routines_route(
        scope: scope_dep, conn: Conn, since: datetime | None = None
    ) -> RoutineChanges:
        """Sin `since`: todas las rutinas vigentes. Con `since` (el `serverTime`
        de la sincronización anterior): solo las que cambiaron, borradas incluidas."""
        return await list_routines(conn, scope, since)

    if scope_dep is not OwnScope:

        @router.post("/assign", status_code=status.HTTP_201_CREATED,
                     responses={200: {"description": "Ya estaba asignada (reintento)"}})
        async def assign_routine_route(
            body: AssignRoutineIn, scope: scope_dep, conn: Conn, response: Response
        ) -> Routine:
            """Copia una rutina del entrenador (`templateId`) a la cuenta del
            cliente con el id `newId`. 201 si se copió ahora, 200 si ya estaba."""
            created, routine = await assign_routine(conn, scope, body)
            if not created:
                response.status_code = status.HTTP_200_OK
            return routine

    @router.get("/{routine_id}")
    async def get_routine_route(routine_id: UUID, scope: scope_dep, conn: Conn) -> Routine:
        return await get_routine(conn, scope, routine_id)

    @router.put("/{routine_id}")
    async def put_routine_route(
        routine_id: UUID, body: RoutineIn, scope: scope_dep, conn: Conn
    ) -> RoutineWriteResult:
        """Crea o edita. 403 `routine_managed_by_trainer` si el cliente intenta
        editar una rutina de su entrenador mientras el vínculo sigue activo."""
        return await put_routine(conn, scope, routine_id, body)

    @router.delete("/{routine_id}", status_code=status.HTTP_204_NO_CONTENT)
    async def delete_routine_route(routine_id: UUID, scope: scope_dep, conn: Conn) -> None:
        """Idempotente. Si la rutina nunca llegó al servidor (se creó y borró sin
        conexión), también responde 204. Las sesiones hechas con ella se
        conservan."""
        await delete_routine(conn, scope, routine_id)

    return router


router = make_router(OwnScope, prefix="/routines", tags=["rutinas"])
