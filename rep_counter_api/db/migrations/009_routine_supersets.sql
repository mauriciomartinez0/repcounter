-- Biseries: dos ítems contiguos de una rutina con el mismo número se hacen
-- alternados (A1, B1, descanso, A2, B2...). Null si el ítem va solo. Que el
-- grupo tenga exactamente dos ítems contiguos lo asegura la API al guardar.
ALTER TABLE routine_items
  ADD COLUMN superset_group smallint CHECK (superset_group BETWEEN 1 AND 50);
