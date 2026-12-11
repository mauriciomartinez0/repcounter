-- Clientes administrados: clientes sin la app.
--
-- El entrenador crea al cliente él mismo (POST /trainer/clients). Es una fila
-- normal de users con managed_by = entrenador, sin correo ni contraseña ni
-- Google (no puede iniciar sesión), más un vínculo activo en trainer_clients
-- creado a la vez. Así todas las rutas /trainer/clients/{cid}/... sirven sin
-- cambios.
--
-- Cuando la persona descarga la app, "reclama" la cuenta con un código que le
-- da el entrenador (client_claims):
--   * Cuenta nueva (registro o Google con claimCode): el usuario administrado
--     SE CONVIERTE en la cuenta (mismo id; se le ponen credenciales y se
--     limpia managed_by).
--   * Cuenta existente (POST /claims/{code}/accept): sus rutinas y sesiones se
--     mueven a la cuenta de quien acepta, el usuario administrado se borra y
--     queda un registro en client_moves para que el teléfono del entrenador
--     sepa a qué id se movió (410 client_moved).

-- ---------------------------------------------------------------------------
-- users.managed_by
-- ---------------------------------------------------------------------------

-- Borrar la cuenta del entrenador borra a sus clientes administrados.
ALTER TABLE users ADD COLUMN managed_by uuid REFERENCES users ON DELETE CASCADE;

CREATE INDEX users_managed_by ON users (managed_by) WHERE managed_by IS NOT NULL;

ALTER TABLE users ALTER COLUMN email DROP NOT NULL;

-- Una cuenta normal necesita correo y una forma de entrar. Una administrada no
-- tiene NINGUNA: así ninguna ruta de acceso (login, Google, contraseña
-- olvidada) puede encontrarla aunque una consulta olvide filtrar managed_by.
ALTER TABLE users DROP CONSTRAINT users_has_login;
ALTER TABLE users
  ADD CONSTRAINT users_has_login CHECK (
    CASE WHEN managed_by IS NULL
      THEN email IS NOT NULL AND (password_hash IS NOT NULL OR google_sub IS NOT NULL)
      ELSE email IS NULL AND password_hash IS NULL AND google_sub IS NULL AND NOT is_trainer
    END
  ),
  ADD CONSTRAINT users_managed_by_other CHECK (managed_by <> id);

-- ---------------------------------------------------------------------------
-- Códigos para reclamar la cuenta
-- ---------------------------------------------------------------------------

-- Igual que trainer_invitations: solo el HMAC del código (con otro prefijo,
-- así un código de invitación no sirve como código de reclamo), vence y sirve
-- una vez. Crear uno nuevo borra el anterior sin usar del mismo cliente.
CREATE TABLE client_claims (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trainer_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  -- El cliente administrado. Queda en null si se borra (al aceptar el
  -- reclamo desde una cuenta existente, el administrado desaparece).
  client_id  uuid REFERENCES users ON DELETE SET NULL,
  code_hash  bytea NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at    timestamptz,
  -- Quién lo usó: el mismo cliente (registro) o la cuenta existente.
  used_by    uuid REFERENCES users ON DELETE SET NULL
);

CREATE UNIQUE INDEX client_claims_pending ON client_claims (client_id) WHERE used_at IS NULL;
CREATE INDEX client_claims_trainer ON client_claims (trainer_id);

-- ---------------------------------------------------------------------------
-- Clientes movidos a una cuenta existente
-- ---------------------------------------------------------------------------

-- old_id ya no existe en users (se borró), por eso no tiene llave foránea.
CREATE TABLE client_moves (
  old_id         uuid PRIMARY KEY,
  new_id         uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  trainer_id     uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  moved_at       timestamptz NOT NULL DEFAULT now(),
  -- Para responder igual si se repite la aceptación.
  claim_id       uuid REFERENCES client_claims ON DELETE SET NULL,
  moved_routines integer NOT NULL DEFAULT 0,
  moved_sessions integer NOT NULL DEFAULT 0
);

CREATE INDEX client_moves_trainer ON client_moves (trainer_id, old_id);
CREATE INDEX client_moves_new ON client_moves (new_id);

-- ---------------------------------------------------------------------------
-- Mover rutinas y sesiones a otra cuenta
-- ---------------------------------------------------------------------------

-- Las sesiones referencian (user_id, routine_id). Para cambiar el dueño de
-- las dos tablas, la revisión se deja para el final de la transacción (SET
-- CONSTRAINTS ... DEFERRED, solo al aceptar un reclamo). En el resto de los
-- casos se sigue revisando en cada sentencia, como antes.
ALTER TABLE workout_sessions
  ALTER CONSTRAINT workout_sessions_user_id_routine_id_fkey DEFERRABLE INITIALLY IMMEDIATE;
