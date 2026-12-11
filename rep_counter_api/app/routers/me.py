from uuid import UUID

from fastapi import APIRouter, status
from psycopg import AsyncConnection

from app.deps import Conn, CurrentUser
from app.errors import ApiError
from app.routers.auth import user_out
from app.schemas import (
    ChangePasswordIn,
    DeleteMeIn,
    ExerciseSummary,
    MyTrainer,
    UpdateMeIn,
    User,
)
from app.security import hash_password, verify_password

router = APIRouter(prefix="/me", tags=["cuenta"])


@router.get("")
async def get_me(user: CurrentUser) -> User:
    return user_out(user)


@router.patch("")
async def update_me(body: UpdateMeIn, user: CurrentUser, conn: Conn) -> User:
    """Cambia el nombre y/o activa o desactiva el modo entrenador
    (`isTrainer`). Lo que no venga no cambia. Desactivarlo termina los
    vínculos con sus clientes invitados (sus datos se quedan en la cuenta de
    cada cliente) y anula las invitaciones pendientes.

    Los clientes administrados (sin la app) no se tocan: siguen vinculados,
    pero no se pueden ver hasta volver a activarlo. Sus códigos para reclamar
    la cuenta tampoco se borran; mientras tanto responden 404 y, si no
    vencieron, vuelven a servir al reactivarlo."""
    cur = await conn.execute(
        """
        UPDATE users SET name = COALESCE(%s, name), is_trainer = COALESCE(%s, is_trainer)
         WHERE id = %s RETURNING *
        """,
        (body.name, body.is_trainer, user["id"]),
    )
    updated = await cur.fetchone()
    if user["is_trainer"] and not updated["is_trainer"]:
        # GREATEST: un vínculo aceptado mientras esta petición esperaba el
        # bloqueo de la fila tiene linked_at posterior a now() (inicio de esta
        # transacción). Lo mismo al terminar vínculos en las otras rutas.
        await conn.execute(
            """
            UPDATE trainer_clients l
               SET ended_at = GREATEST(now(), l.linked_at), ended_by = %(me)s
             WHERE l.trainer_id = %(me)s AND l.ended_at IS NULL
               AND NOT EXISTS (
                 SELECT 1 FROM users c WHERE c.id = l.client_id AND c.managed_by = %(me)s
               )
            """,
            {"me": user["id"]},
        )
        await conn.execute(
            "DELETE FROM trainer_invitations WHERE trainer_id = %s AND used_at IS NULL",
            (user["id"],),
        )
    return user_out(updated)


@router.put("/password", status_code=status.HTTP_204_NO_CONTENT)
async def change_password(body: ChangePasswordIn, user: CurrentUser, conn: Conn) -> None:
    if user["password_hash"] is not None and not verify_password(
        user["password_hash"], body.current_password or ""
    ):
        raise ApiError(403, "wrong_password", "La contraseña actual no es correcta.")
    await conn.execute(
        "UPDATE users SET password_hash = %s WHERE id = %s",
        (hash_password(body.new_password), user["id"]),
    )


@router.delete("", status_code=status.HTTP_204_NO_CONTENT)
async def delete_me(body: DeleteMeIn, user: CurrentUser, conn: Conn) -> None:
    """Borra la cuenta y todos sus datos (rutinas, sesiones, favoritos). Si
    es entrenador, también sus clientes administrados (sin la app) con todos
    sus datos; los invitados conservan los suyos."""
    if user["password_hash"] is not None and not verify_password(
        user["password_hash"], body.password or ""
    ):
        raise ApiError(403, "wrong_password", "La contraseña no es correcta.")
    await conn.execute("DELETE FROM users WHERE id = %s", (user["id"],))


async def compute_exercise_summary(conn: AsyncConnection, owner_id: UUID) -> list[ExerciseSummary]:
    """Resumen de `owner_id` (el usuario o, desde las rutas del entrenador, su
    cliente)."""
    cur = await conn.execute(
        """
        SELECT DISTINCT ON (r.exercise_id)
               r.exercise_id,
               s.started_at AS last_done_at,
               (SELECT r2.weight_kg
                  FROM set_records r2
                  JOIN workout_sessions s2 ON s2.id = r2.session_id
                 WHERE s2.user_id = s.user_id
                   AND s2.deleted_at IS NULL
                   AND r2.exercise_id = r.exercise_id
                   AND r2.weight_kg IS NOT NULL
                 ORDER BY s2.started_at DESC, r2.position DESC
                 LIMIT 1) AS last_weight_kg
          FROM set_records r
          JOIN workout_sessions s ON s.id = r.session_id
         WHERE s.user_id = %s
           AND s.deleted_at IS NULL
         ORDER BY r.exercise_id, s.started_at DESC
        """,
        (owner_id,),
    )
    rows = await cur.fetchall()
    rows.sort(key=lambda r: r["last_done_at"], reverse=True)
    return [ExerciseSummary(**r) for r in rows]


@router.get("/exercise-summary")
async def exercise_summary(user: CurrentUser, conn: Conn) -> list[ExerciseSummary]:
    """Por ejercicio: cuándo se hizo por última vez y con qué peso. Alimenta
    "Recientes" y "Peso · última vez" sin descargar todo el historial."""
    return await compute_exercise_summary(conn, user["id"])


# --- Mis entrenadores ---------------------------------------------------------


@router.get("/trainers", tags=["entrenador"])
async def my_trainers(user: CurrentUser, conn: Conn) -> list[MyTrainer]:
    """Entrenadores con vínculo activo."""
    cur = await conn.execute(
        """
        SELECT u.id, u.name, l.linked_at
          FROM trainer_clients l
          JOIN users u ON u.id = l.trainer_id AND u.is_trainer
         WHERE l.client_id = %s AND l.ended_at IS NULL
         ORDER BY l.linked_at
        """,
        (user["id"],),
    )
    return [MyTrainer(**r) for r in await cur.fetchall()]


@router.delete("/trainers/{trainer_id}", status_code=status.HTTP_204_NO_CONTENT, tags=["entrenador"])
async def leave_trainer(trainer_id: UUID, user: CurrentUser, conn: Conn) -> None:
    """Termina el vínculo con ese entrenador. Desde ese momento no ve ni toca
    nada de esta cuenta; lo que grabó o asignó se queda aquí y ya se puede
    editar. Idempotente."""
    await conn.execute(
        """
        UPDATE trainer_clients SET ended_at = GREATEST(now(), linked_at), ended_by = %(me)s
         WHERE trainer_id = %(trainer)s AND client_id = %(me)s AND ended_at IS NULL
        """,
        {"me": user["id"], "trainer": trainer_id},
    )
