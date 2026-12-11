"""Forma del JSON de la API. Usa camelCase y los mismos nombres de campo que
los modelos de la app (lib/data/models.dart)."""

from datetime import datetime
from enum import StrEnum
from typing import Annotated, Any, Literal
from uuid import UUID

from pydantic import (
    AwareDatetime,
    BaseModel,
    ConfigDict,
    EmailStr,
    Field,
    StringConstraints,
    model_validator,
)
from pydantic.alias_generators import to_camel


class Model(BaseModel):
    model_config = ConfigDict(alias_generator=to_camel, populate_by_name=True)


Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
Password = Annotated[str, StringConstraints(min_length=8, max_length=128)]
ExerciseId = Annotated[str, StringConstraints(pattern=r"^[a-z0-9]+(-[a-z0-9]+)*$", max_length=64)]
WeightKg = Annotated[float, Field(gt=0, le=500)]


# --- Cuenta -----------------------------------------------------------------


class User(Model):
    id: UUID
    name: str
    email: str
    has_password: bool
    has_google: bool
    # Modo entrenador activado (PATCH /me).
    is_trainer: bool = False
    created_at: datetime


class AuthResponse(Model):
    user: User
    access_token: str
    refresh_token: str
    token_type: Literal["Bearer"] = "Bearer"
    # Segundos de vida del access token.
    expires_in: int


# Código para reclamar la cuenta de un cliente administrado (ver
# app/routers/claims.py). Se acepta escrito a mano: minúsculas, espacios, guiones.
ClaimCode = Annotated[str, StringConstraints(min_length=4, max_length=32)]


class RegisterIn(Model):
    name: Name
    email: EmailStr
    password: Password
    # Con código, la cuenta nueva es el cliente que creó el entrenador (mismo
    # id, con su historial) en vez de una cuenta vacía.
    claim_code: ClaimCode | None = None


class LoginIn(Model):
    email: EmailStr
    password: Annotated[str, StringConstraints(min_length=1, max_length=128)]


class GoogleIn(Model):
    id_token: Annotated[str, StringConstraints(min_length=10)]
    # Igual que en RegisterIn.
    claim_code: ClaimCode | None = None


class RefreshIn(Model):
    refresh_token: Annotated[str, StringConstraints(min_length=10, max_length=200)]


class ForgotPasswordIn(Model):
    email: EmailStr


class ResetPasswordIn(Model):
    token: Annotated[str, StringConstraints(min_length=10, max_length=200)]
    new_password: Password


class UpdateMeIn(Model):
    # Los dos son opcionales; lo que no venga no cambia.
    name: Name | None = None
    # Desactivarlo termina los vínculos con sus clientes y anula sus
    # invitaciones pendientes.
    is_trainer: bool | None = None


class ChangePasswordIn(Model):
    # Opcional para cuentas que solo tenían Google y agregan contraseña.
    current_password: str | None = None
    new_password: Password


class DeleteMeIn(Model):
    # Obligatoria si la cuenta tiene contraseña.
    password: str | None = None


class ExerciseSummary(Model):
    exercise_id: str
    last_done_at: datetime
    last_weight_kg: float | None


# --- Catálogo ---------------------------------------------------------------


class MuscleGroup(StrEnum):
    chest = "chest"
    back = "back"
    legs = "legs"
    shoulders = "shoulders"
    arms = "arms"
    core = "core"


class Equipment(StrEnum):
    barbell = "barbell"
    dumbbell = "dumbbell"
    machine = "machine"
    bodyweight = "bodyweight"
    cable = "cable"


class SensorPlacement(StrEnum):
    arm = "arm"
    body = "body"
    equipment = "equipment"


class Exercise(Model):
    id: str
    name: str
    muscle_group: MuscleGroup
    equipment: Equipment
    placement: SensorPlacement
    placement_note: str
    firmware_profile: int
    threshold_degrees: int
    tutorial_steps: list[str]
    tutorial_seconds: int
    video_url: str | None
    # Los retirados se siguen enviando para que el historial muestre su nombre;
    # la app no los ofrece para entrenamientos nuevos.
    active: bool


class Catalog(Model):
    version: str
    exercises: list[Exercise]


# --- Rutinas ----------------------------------------------------------------


class RoutineItem(Model):
    exercise_id: ExerciseId
    sets: Annotated[int, Field(ge=1, le=20)]
    reps: Annotated[int, Field(ge=1, le=100)]
    weight_kg: WeightKg | None = None
    rest_seconds: Annotated[int, Field(ge=0, le=900)]
    # Ejercicios que pueden hacerse en lugar de `exercise_id`, con el mismo
    # plan. Un teléfono con una versión anterior no lo manda y queda vacío.
    alternative_ids: Annotated[list[ExerciseId], Field(max_length=10)] = []
    # Biserie: dos ítems contiguos con el mismo número. Null si va solo.
    superset_group: Annotated[int, Field(ge=1, le=50)] | None = None

    @model_validator(mode="after")
    def _alternatives_are_distinct(self) -> "RoutineItem":
        # Sin repetidos ni el ejercicio principal, conservando el orden.
        seen = {self.exercise_id}
        self.alternative_ids = [a for a in self.alternative_ids if not (a in seen or seen.add(a))]
        return self


class RoutineIn(Model):
    name: Name
    items: Annotated[list[RoutineItem], Field(max_length=50)]
    # Cuándo editó el usuario en el teléfono. Si el servidor ya tiene una
    # edición posterior, gana esa.
    edited_at: AwareDatetime

    @model_validator(mode="after")
    def _supersets_are_pairs(self) -> "RoutineIn":
        # Un grupo que no sea exactamente dos ítems contiguos se deshace en
        # vez de rechazar la rutina: un 422 la sacaría de la cola del teléfono.
        groups: dict[int, list[int]] = {}
        for pos, item in enumerate(self.items):
            if item.superset_group is not None:
                groups.setdefault(item.superset_group, []).append(pos)
        for positions in groups.values():
            if len(positions) != 2 or positions[1] != positions[0] + 1:
                for pos in positions:
                    self.items[pos].superset_group = None
        return self


class Routine(Model):
    id: UUID
    name: str
    items: list[RoutineItem]
    created_at: datetime
    edited_at: datetime
    updated_at: datetime
    # Presente cuando la rutina se borró: el teléfono debe quitarla.
    deleted_at: datetime | None
    # Entrenador que la asignó o editó; mientras el vínculo siga activo el
    # cliente no puede editarla ni borrarla. Solo lectura.
    assigned_by: UUID | None = None
    # Plantilla del entrenador de la que se copió. Solo lectura.
    source_routine_id: UUID | None = None


class RoutineWriteResult(Model):
    routine: Routine
    # False si el servidor ya tenía una versión editada después y se quedó
    # con ella; la app debe reemplazar su copia por `routine`.
    applied: bool


class RoutineChanges(Model):
    routines: list[Routine]
    # Pasar como `since` en la siguiente sincronización.
    server_time: datetime


# --- Sesiones ---------------------------------------------------------------


class SetTrace(Model):
    """Curva de la serie, grabada por el teléfono con los paquetes de la placa."""

    # "height": altura de la pila de pesas en cm. "angle": ángulo en grados.
    kind: Literal["height", "angle"]
    sample_hz: Annotated[int, Field(ge=1, le=50)]
    # Diez minutos a 10 Hz como máximo.
    values: Annotated[list[Annotated[float, Field(ge=-1000, le=1000)]], Field(max_length=6000)]


class SetRecord(Model):
    exercise_id: ExerciseId
    set_number: Annotated[int, Field(ge=1, le=100)]
    reps: Annotated[int, Field(ge=0, le=1000)]
    target_reps: Annotated[int, Field(ge=1, le=1000)] | None = None
    weight_kg: WeightKg | None = None
    mean_velocity: Annotated[float, Field(ge=0, le=10)] | None = None
    range_degrees: Annotated[float, Field(ge=0, le=180)] | None = None
    completed_at: AwareDatetime
    trace: SetTrace | None = None


class SessionIn(Model):
    # Generado por el teléfono al empezar el entrenamiento. Reenviar la misma
    # sesión con el mismo id no la duplica.
    id: UUID
    routine_id: UUID | None = None
    title: Name
    started_at: AwareDatetime
    ended_at: AwareDatetime
    planned_exercises: Annotated[int, Field(ge=0, le=100)] = 0
    sets: Annotated[list[SetRecord], Field(min_length=1, max_length=300)]

    @model_validator(mode="after")
    def _times(self):
        if self.ended_at < self.started_at:
            raise ValueError("endedAt no puede ser anterior a startedAt")
        return self


class Session(Model):
    id: UUID
    routine_id: UUID | None
    title: str
    started_at: datetime
    ended_at: datetime
    planned_exercises: int
    received_at: datetime
    # Última corrección desde el historial; null si nunca se editó.
    edited_at: datetime | None
    # Solo en la sincronización: la sesión se borró y la app debe quitarla.
    deleted_at: datetime | None
    volume_kg: float
    # Entrenador que la grabó para el cliente; null si la grabó el cliente.
    recorded_by: UUID | None = None
    sets: list[SetRecord]


class SessionEdit(Model):
    """Corrección desde el historial: las series completas, como quedaron."""

    sets: Annotated[list[SetRecord], Field(min_length=1, max_length=300)]
    # Cuándo se editó en el teléfono. Si el servidor ya tiene una edición
    # posterior, gana esa.
    edited_at: AwareDatetime
    # Fecha y hora corregidas (una sesión agregada a mano con la fecha
    # equivocada). Van las dos o ninguna; sin ellas se conservan las de antes.
    started_at: AwareDatetime | None = None
    ended_at: AwareDatetime | None = None
    # Nombre corregido ("Entrenamiento libre" → "Pierna en casa"). Sin él se
    # conserva el de antes.
    title: Name | None = None

    @model_validator(mode="after")
    def _times(self):
        if (self.started_at is None) != (self.ended_at is None):
            raise ValueError("startedAt y endedAt van juntos")
        if self.started_at is not None and self.ended_at < self.started_at:
            raise ValueError("endedAt no puede ser anterior a startedAt")
        return self


class SessionWriteResult(Model):
    session: Session
    # False si el servidor ya tenía una edición posterior y se quedó con ella;
    # la app debe reemplazar su copia por `session`.
    applied: bool


class SessionUploadResult(Model):
    # "created": se guardó ahora. "duplicate": ya estaba (reintento), no se
    # tocó nada y `session` es la versión guardada.
    status: Literal["created", "duplicate"]
    session: Session


class SessionBatchIn(Model):
    # Se valida cada una por separado: una sesión mal formada se rechaza sola
    # sin bloquear al resto de la cola.
    sessions: Annotated[list[dict[str, Any]], Field(min_length=1)]


class SessionBatchItem(Model):
    id: UUID
    # "rejected": no se guardará nunca así; la app debe sacarla de la cola y
    # avisar. Los errores temporales (red, 5xx) no llegan aquí.
    status: Literal["created", "duplicate", "rejected"]
    error: dict | None = None


class SessionBatchResult(Model):
    results: list[SessionBatchItem]


class SessionPage(Model):
    sessions: list[Session]
    # Pasar como `cursor` para la página siguiente; null si no hay más.
    next_cursor: str | None


class SessionChanges(Model):
    sessions: list[Session]
    # Pasar como `since` en la siguiente llamada.
    server_time: datetime
    # True si hay más: volver a llamar enseguida con el nuevo `since`.
    has_more: bool


# --- Progreso ---------------------------------------------------------------


class Metric(StrEnum):
    weight = "weight"
    reps = "reps"
    volume = "volume"
    one_rep_max = "oneRepMax"
    velocity = "velocity"
    range = "range"


class ProgressRange(StrEnum):
    weeks4 = "4w"
    weeks12 = "12w"
    all = "all"


class ProgressPoint(Model):
    date: datetime
    value: float


class Progress(Model):
    exercise_id: str
    metric: Metric
    range: ProgressRange
    points: list[ProgressPoint]
    latest: ProgressPoint | None
    best: ProgressPoint | None
    average: float | None
    # Último punto menos el primero del periodo.
    change: float | None


# --- Entrenador -------------------------------------------------------------


class Person(Model):
    id: UUID
    name: str


class InvitationCreated(Model):
    id: UUID
    # Solo se muestra aquí: el servidor guarda únicamente su hash.
    code: str
    url: str
    expires_at: datetime


class Invitation(Model):
    id: UUID
    created_at: datetime
    expires_at: datetime


class InvitationPreview(Model):
    trainer: Person


class TrainerClient(Model):
    id: UUID
    name: str
    linked_at: datetime
    last_session_at: datetime | None
    sessions_this_week: int
    # Cliente sin la app, creado y administrado por el entrenador.
    managed: bool = False


class MyTrainer(Model):
    id: UUID
    name: str
    linked_at: datetime


class AssignRoutineIn(Model):
    # Rutina del entrenador que se copia.
    template_id: UUID
    # Id de la copia, generado por el teléfono: repetir la petición con el
    # mismo newId devuelve la copia ya hecha.
    new_id: UUID


# --- Clientes administrados -------------------------------------------------

ManagedName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]


class ManagedClientIn(Model):
    # Generado por el teléfono: repetir la petición con el mismo id devuelve
    # el mismo cliente.
    id: UUID
    name: ManagedName


class ManagedClientRename(Model):
    name: ManagedName


class ClaimCreated(Model):
    # Solo se muestra aquí: el servidor guarda únicamente su hash.
    code: str
    url: str
    expires_at: datetime


class NameOnly(Model):
    name: str


class ClaimPreview(Model):
    trainer: NameOnly
    client: NameOnly
    # Sesiones que trae el historial.
    sessions: int


class ClaimAccepted(Model):
    trainer: Person
    moved_routines: int
    moved_sessions: int
