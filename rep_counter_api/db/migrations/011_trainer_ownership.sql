-- Qué escribió el entrenador en la cuenta del cliente.
--
-- Las rutinas que asigna un entrenador se COPIAN a la cuenta del cliente
-- (user_id = cliente): las sesiones referencian (user_id, routine_id), así que
-- una rutina compartida no podría usarse en las sesiones del cliente.
--
-- * routines.assigned_by: el entrenador que la asignó o la creó. Solo él la
--   puede editar o borrar desde sus rutas. Mientras el vínculo siga activo, el cliente no puede editarla ni
--   borrarla (sí duplicarla).
-- * routines.source_routine_id: la plantilla del entrenador de la que salió.
-- * workout_sessions.recorded_by: el entrenador que la grabó para el cliente;
--   null si la grabó el propio cliente.
--
-- Terminar el vínculo conserva estos campos. Borrar la cuenta del entrenador
-- los deja en null (y el cliente conserva sus rutinas y sesiones).

ALTER TABLE routines
  ADD COLUMN assigned_by       uuid REFERENCES users ON DELETE SET NULL,
  ADD COLUMN source_routine_id uuid REFERENCES routines ON DELETE SET NULL;

CREATE INDEX routines_assigned_by ON routines (assigned_by) WHERE assigned_by IS NOT NULL;
CREATE INDEX routines_source ON routines (source_routine_id) WHERE source_routine_id IS NOT NULL;

ALTER TABLE workout_sessions
  ADD COLUMN recorded_by uuid REFERENCES users ON DELETE SET NULL;

CREATE INDEX workout_sessions_recorded_by
  ON workout_sessions (recorded_by) WHERE recorded_by IS NOT NULL;
