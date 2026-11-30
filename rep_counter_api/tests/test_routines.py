import uuid
from datetime import timedelta

import pytest

from tests.conftest import auth, make_routine, now, register


def test_put_creates_and_replay_is_harmless(client, user):
    rid = str(uuid.uuid4())
    body = make_routine()
    first = client.put(f"/routines/{rid}", headers=user, json=body)
    assert first.status_code == 200
    assert first.json()["applied"] is True
    # El teléfono no supo si llegó y lo manda otra vez.
    again = client.put(f"/routines/{rid}", headers=user, json=body)
    assert again.status_code == 200
    routines = client.get("/routines", headers=user).json()["routines"]
    assert len(routines) == 1
    assert routines[0]["items"][0] == {
        "exerciseId": "bench-press", "sets": 4, "reps": 8, "weightKg": 60.0, "restSeconds": 120,
        "alternativeIds": [], "supersetGroup": None,
    }


def test_items_keep_their_alternatives(client, user):
    rid = str(uuid.uuid4())
    item = {"exerciseId": "bench-press", "sets": 4, "reps": 8, "weightKg": 60, "restSeconds": 120}
    body = make_routine(items=[
        # Repetidas y el propio ejercicio principal se descartan.
        {**item, "alternativeIds": ["db-bench-press", "machine-chest-press", "db-bench-press", "bench-press"]},
        item,
    ])
    r = client.put(f"/routines/{rid}", headers=user, json=body)
    assert r.status_code == 200
    items = client.get(f"/routines/{rid}", headers=user).json()["items"]
    assert items[0]["alternativeIds"] == ["db-bench-press", "machine-chest-press"]
    # Un teléfono con la versión anterior no manda el campo.
    assert items[1]["alternativeIds"] == []

    bad = make_routine(items=[{**item, "alternativeIds": ["no-existe"]}])
    r = client.put(f"/routines/{rid}", headers=user, json=bad)
    assert r.status_code == 422
    assert r.json()["error"]["exerciseIds"] == ["no-existe"]


def superset_item(group=None, sets=3, exercise="bench-press", **extra) -> dict:
    return {"exerciseId": exercise, "sets": sets, "reps": 8, "restSeconds": 60, "supersetGroup": group, **extra}


def groups(routine: dict) -> list:
    return [i["supersetGroup"] for i in routine["items"]]


def test_supersets_round_trip(client, user):
    rid = str(uuid.uuid4())
    # Series desiguales: 4 y 2. Los números no tienen que ser consecutivos.
    body = make_routine(items=[
        superset_item(50, sets=4),
        superset_item(50, sets=2, exercise="db-bench-press"),
        superset_item(),
        superset_item(1),
        superset_item(1),
    ])
    expected = [50, 50, None, 1, 1]
    cursor = client.get("/routines", headers=user).json()["serverTime"]
    r = client.put(f"/routines/{rid}", headers=user, json=body)
    assert r.status_code == 200, r.text
    saved = r.json()["routine"]
    assert groups(saved) == expected
    assert [i["sets"] for i in saved["items"]] == [4, 2, 3, 3, 3]

    assert client.get(f"/routines/{rid}", headers=user).json() == saved
    assert client.get("/routines", headers=user).json()["routines"] == [saved]
    changed = client.get("/routines", headers=user, params={"since": cursor}).json()["routines"]
    assert changed == [saved]

    # Volver a guardar sin el campo separa la biserie, sin heurísticas.
    for item in body["items"]:
        del item["supersetGroup"]
    r = client.put(f"/routines/{rid}", headers=user, json={**body, "editedAt": now().isoformat()})
    assert groups(r.json()["routine"]) == [None] * 5


@pytest.mark.parametrize(
    ("sent", "stored"),
    [
        ([1], [None]),
        ([1, 1, 1], [None, None, None]),
        ([1, None, 1], [None, None, None]),
        ([1, 2, 1], [None, None, None]),
        # Dos parejas con el mismo número son un grupo de cuatro.
        ([1, 1, None, 1, 1], [None] * 5),
        # Un grupo inválido no afecta a los demás.
        ([1, 2, 2, 3], [None, 2, 2, None]),
    ],
)
def test_groups_that_are_not_adjacent_pairs_are_dissolved(client, user, sent, stored):
    rid = str(uuid.uuid4())
    r = client.put(
        f"/routines/{rid}", headers=user, json=make_routine(items=[superset_item(g) for g in sent])
    )
    assert r.status_code == 200, r.text
    assert groups(r.json()["routine"]) == stored
    assert groups(client.get(f"/routines/{rid}", headers=user).json()) == stored


@pytest.mark.parametrize("group", [0, 51, -1])
def test_superset_group_out_of_range_is_rejected(client, user, group):
    rid = str(uuid.uuid4())
    body = make_routine(items=[superset_item(group), superset_item(group)])
    assert client.put(f"/routines/{rid}", headers=user, json=body).status_code == 422
    assert client.get(f"/routines/{rid}", headers=user).status_code == 404


def test_latest_edit_wins_between_phones(client, user):
    rid = str(uuid.uuid4())
    t0 = now() - timedelta(hours=2)
    client.put(f"/routines/{rid}", headers=user, json=make_routine(t0))

    # Teléfono A edita a las t0+60, teléfono B editó a las t0+30 pero sube después.
    client.put(f"/routines/{rid}", headers=user, json=make_routine(t0 + timedelta(minutes=60), name="Empuje A"))
    r = client.put(f"/routines/{rid}", headers=user, json=make_routine(t0 + timedelta(minutes=30), name="Empuje B"))
    assert r.status_code == 200
    assert r.json()["applied"] is False
    assert r.json()["routine"]["name"] == "Empuje A"


def test_delete_leaves_a_tombstone_for_other_phones(client, user):
    rid = str(uuid.uuid4())
    client.put(f"/routines/{rid}", headers=user, json=make_routine())
    sync = client.get("/routines", headers=user).json()
    cursor = sync["serverTime"]

    assert client.delete(f"/routines/{rid}", headers=user).status_code == 204
    assert client.delete(f"/routines/{rid}", headers=user).status_code == 204  # idempotente

    # Lista completa: ya no aparece.
    assert client.get("/routines", headers=user).json()["routines"] == []
    # Sincronización incremental: aparece como borrada.
    changed = client.get("/routines", headers=user, params={"since": cursor}).json()["routines"]
    assert [r["id"] for r in changed] == [rid]
    assert changed[0]["deletedAt"] is not None

    # Un teléfono atrasado que intenta editarla se entera de que se borró.
    r = client.put(f"/routines/{rid}", headers=user, json=make_routine(now()))
    assert r.status_code == 410


def test_cannot_touch_another_users_routine(client, user):
    rid = str(uuid.uuid4())
    client.put(f"/routines/{rid}", headers=user, json=make_routine())
    other = auth(register(client, email="otra@correo.com"))

    assert client.put(f"/routines/{rid}", headers=other, json=make_routine()).status_code == 409
    assert client.get(f"/routines/{rid}", headers=other).status_code == 404
    client.delete(f"/routines/{rid}", headers=other)
    assert client.get(f"/routines/{rid}", headers=user).json()["deletedAt"] is None


def test_rejects_unknown_exercises_and_future_clocks(client, user):
    rid = str(uuid.uuid4())
    bad = make_routine(items=[{"exerciseId": "no-existe", "sets": 3, "reps": 10, "restSeconds": 60}])
    r = client.put(f"/routines/{rid}", headers=user, json=bad)
    assert r.status_code == 422
    assert r.json()["error"]["exerciseIds"] == ["no-existe"]

    r = client.put(f"/routines/{rid}", headers=user, json=make_routine(now() + timedelta(days=3)))
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "clock_skew"
