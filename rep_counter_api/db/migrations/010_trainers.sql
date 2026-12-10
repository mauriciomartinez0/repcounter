-- Modo entrenador: un usuario puede ser entrenador, cliente o las dos cosas.
--
-- * users.is_trainer: lo activa el propio usuario (PATCH /me).
-- * trainer_clients: vínculo entrenador → cliente. Terminar el vínculo (desde
--   cualquiera de los dos lados) no lo borra: pone ended_at, y desde ese
--   momento el entrenador ya no ve ni toca nada del cliente. Volver a
--   vincularse crea una fila nueva. Solo puede haber un vínculo activo por par.
-- * trainer_invitations: código que el entrenador comparte con el cliente. Se
--   guarda solo su HMAC con la clave del servidor (el código es corto y un
--   hash simple se podría revertir), vence y sirve una vez.

ALTER TABLE users ADD COLUMN is_trainer boolean NOT NULL DEFAULT false;

CREATE TABLE trainer_clients (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trainer_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  client_id  uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  linked_at  timestamptz NOT NULL DEFAULT now(),
  ended_at   timestamptz,
  -- Quién lo terminó (el entrenador o el cliente).
  ended_by   uuid REFERENCES users ON DELETE SET NULL,
  CHECK (trainer_id <> client_id),
  CHECK (ended_at IS NULL OR ended_at >= linked_at)
);

CREATE UNIQUE INDEX trainer_clients_active
  ON trainer_clients (trainer_id, client_id) WHERE ended_at IS NULL;
CREATE INDEX trainer_clients_client
  ON trainer_clients (client_id) WHERE ended_at IS NULL;

CREATE TABLE trainer_invitations (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trainer_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
  code_hash  bytea NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at    timestamptz,
  -- Null si nunca se usó o si el cliente borró su cuenta.
  used_by    uuid REFERENCES users ON DELETE SET NULL
);

CREATE INDEX trainer_invitations_trainer ON trainer_invitations (trainer_id, created_at);
