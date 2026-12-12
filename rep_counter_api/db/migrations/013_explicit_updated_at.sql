-- updated_at explícito.
--
-- Hasta ahora el disparador ponía siempre now() (la hora de INICIO de la
-- transacción). Al aceptar un reclamo se mueven todas las rutinas y sesiones
-- de un cliente en una sola sentencia y todas quedaban con la misma hora:
-- con más de 200 iguales, la sincronización por páginas no avanzaba. Y si la
-- transacción esperó bloqueos, esa hora puede quedar antes del cursor que el
-- teléfono ya guardó.
--
-- Ahora, si una sentencia pone updated_at a mano con una hora igual o
-- posterior a now() (p. ej. clock_timestamp(), distinta en cada fila), se
-- respeta. En cualquier otro caso, como antes, now().
CREATE OR REPLACE FUNCTION touch_updated_at() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.updated_at IS NOT DISTINCT FROM OLD.updated_at OR NEW.updated_at < now() THEN
    NEW.updated_at := now();
  END IF;
  RETURN NEW;
END $$;
