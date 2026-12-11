import hashlib
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta

import psycopg
import pytest

from tests.conftest import TEST_URL, auth, make_routine, make_session, now, register


def me(client, headers) -> dict:
    return client.get("/me", headers=headers).json()


@pytest.fixture
def trainer(client) -> dict:
    h = auth(register(client, email="tomas@correo.com", name="Tomás"))
    r = client.patch("/me", headers=h, json={"isTrainer": True})
    assert r.status_code == 200, r.text
    return h


@pytest.fixture
def athlete(client) -> dict:
    return auth(register(client, email="ana@correo.com", name="Ana"))


def invite(client, trainer) -> dict:
    r = client.post("/trainer/invitations", headers=trainer)
    assert r.status_code == 201, r.text
    return r.json()


def link(client, trainer, athlete) -> str:
    code = invite(client, trainer)["code"]
    r = client.post(f"/invitations/{code}/accept", headers=athlete)
    assert r.status_code == 200, r.text
    return me(client, athlete)["id"]


@pytest.fixture
def cid(client, trainer, athlete) -> str:
    return link(client, trainer, athlete)


def base(cid: str) -> str:
    return f"/trainer/clients/{cid}"


def expire_invitations():
    with psycopg.connect(TEST_URL, autocommit=True) as conn:
        conn.execute("UPDATE trainer_invitations SET created_at = now() - interval '9 days', "
                     "expires_at = now() - interval '1 day'")


# --- Rol ----------------------------------------------------------------------


def test_becoming_a_trainer(client):
    tokens = register(client)
    assert tokens["user"]["isTrainer"] is False
    h = auth(tokens)
    r = client.patch("/me", headers=h, json={"isTrainer": True})
    assert r.status_code == 200
    assert r.json()["isTrainer"] is True
    assert r.json()["name"] == "Camila"
    assert me(client, h)["isTrainer"] is True
    # Cambiar solo el nombre no toca el modo entrenador.
    r = client.patch("/me", headers=h, json={"name": "Cami"})
    assert r.json() | {"name": None} == me(client, h) | {"name": None}
    assert r.json()["isTrainer"] is True


def test_non_trainers_cannot_use_trainer_routes(client, athlete):
    for method, path in [("post", "/trainer/invitations"), ("get", "/trainer/invitations"),
                         ("get", "/trainer/clients")]:
        r = client.request(method, path, headers=athlete)
        assert r.status_code == 403, path
        assert r.json()["error"]["code"] == "not_trainer"


# --- Invitaciones ------------------------------------------------------------


def test_invitation_create_preview_accept(client, trainer, athlete):
    inv = invite(client, trainer)
    code = inv["code"]
    assert len(code) == 8 and code.isalnum() and code.isupper()
    assert inv["url"] == f"repcounter://invite/{code}"
    pending = client.get("/trainer/invitations", headers=trainer).json()
    assert [p["id"] for p in pending] == [inv["id"]]
    assert "code" not in pending[0]

    # Se acepta escrito a mano: minúsculas y con guion.
    typed = code[:4].lower() + "-" + code[4:].lower()
    r = client.get(f"/invitations/{typed}", headers=athlete)
    assert r.status_code == 200
    trainer_id = me(client, trainer)["id"]
    assert r.json() == {"trainer": {"id": trainer_id, "name": "Tomás"}}

    r = client.post(f"/invitations/{code}/accept", headers=athlete)
    assert r.status_code == 200
    assert r.json() == {"trainer": {"id": trainer_id, "name": "Tomás"}}
    # Reintento (la respuesta se perdió): igual.
    again = client.post(f"/invitations/{code}/accept", headers=athlete)
    assert again.status_code == 200
    assert again.json() == r.json()

    assert client.get("/trainer/invitations", headers=trainer).json() == []
    mine = client.get("/me/trainers", headers=athlete).json()
    assert [(t["id"], t["name"]) for t in mine] == [(trainer_id, "Tomás")]
    assert mine[0]["linkedAt"]

    # Nadie más puede usarla.
    other = auth(register(client, email="otro@correo.com"))
    r = client.post(f"/invitations/{code}/accept", headers=other)
    assert r.status_code == 410
    assert r.json()["error"]["code"] == "invitation_used"
    assert client.get(f"/invitations/{code}", headers=other).status_code == 410


def test_invitation_expired_unknown_own_and_revoked(client, trainer, athlete):
    code = invite(client, trainer)["code"]
    r = client.post(f"/invitations/{code}/accept", headers=trainer)
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "own_invitation"

    expire_invitations()
    for method, path in [("get", f"/invitations/{code}"), ("post", f"/invitations/{code}/accept")]:
        r = client.request(method, path, headers=athlete)
        assert r.status_code == 410
        assert r.json()["error"]["code"] == "invitation_expired"
    assert client.get("/trainer/invitations", headers=trainer).json() == []

    r = client.get("/invitations/ZZZZZZZZ", headers=athlete)
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "invitation_not_found"

    inv = invite(client, trainer)
    r = client.delete(f"/trainer/invitations/{inv['id']}", headers=trainer)
    assert r.status_code == 204
    assert client.post(f"/invitations/{inv['code']}/accept", headers=athlete).status_code == 404
    # Sin sesión iniciada no se puede ni ver.
    assert client.get(f"/invitations/{inv['code']}").status_code == 401


def test_guessing_invitation_codes_is_rate_limited(client, athlete, monkeypatch):
    from app import ratelimit
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "rate_limit_enabled", True)
    ratelimit.reset()
    codes = [client.get(f"/invitations/AAAA{n:04d}", headers=athlete).status_code for n in range(21)]
    assert codes[:20] == [404] * 20
    assert codes[20] == 429
    assert client.post("/invitations/AAAAAAAA/accept", headers=athlete).status_code == 429
    ratelimit.reset()


def test_client_list_has_activity_but_no_email(client, trainer, athlete, cid):
    clients = client.get("/trainer/clients", headers=trainer).json()
    assert clients == [{
        "id": cid, "name": "Ana", "linkedAt": clients[0]["linkedAt"],
        "lastSessionAt": None, "sessionsThisWeek": 0, "managed": False,
    }]

    recent = make_session(start=now() - timedelta(minutes=70))
    client.post("/sessions", headers=athlete, json=recent)
    old = make_session(start=now() - timedelta(days=20))
    client.post("/sessions", headers=athlete, json=old)
    deleted = make_session(start=now() - timedelta(minutes=10))
    client.post("/sessions", headers=athlete, json=deleted)
    client.delete(f"/sessions/{deleted['id']}", headers=athlete)

    one = client.get(base(cid), headers=trainer).json()
    assert one["sessionsThisWeek"] in (0, 1)  # 0 si justo es lunes a la 1 am
    assert one["lastSessionAt"].startswith(recent["startedAt"][:19])
    assert client.get("/trainer/clients?tz=America/Mexico_City", headers=trainer).status_code == 200
    r = client.get("/trainer/clients?tz=Marte/Olympus", headers=trainer)
    assert r.status_code == 422


# --- Acceso -------------------------------------------------------------------


def test_unlinked_clients_are_not_found(client, trainer, athlete):
    athlete_id = me(client, athlete)["id"]
    stranger = auth(register(client, email="x@correo.com"))
    paths = ["", "/routines", "/sessions", "/exercise-summary",
             "/exercises/bench-press/progress", f"/sessions/{uuid.uuid4()}"]
    # Entrenador sin vínculo, usuario que no es entrenador, cliente inexistente.
    for headers, target in [(trainer, athlete_id), (stranger, athlete_id),
                            (trainer, str(uuid.uuid4()))]:
        for path in paths:
            r = client.get(base(target) + path, headers=headers)
            assert r.status_code == 404, (path, r.text)
        r = client.put(f"{base(target)}/routines/{uuid.uuid4()}", headers=headers,
                       json=make_routine())
        assert r.status_code == 404
        r = client.post(f"{base(target)}/sessions", headers=headers, json=make_session())
        assert r.status_code == 404


@pytest.mark.parametrize("side", ["trainer", "client"])
def test_ending_the_link_from_either_side(client, trainer, athlete, cid, side):
    rid = str(uuid.uuid4())
    client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=make_routine())
    trainer_id = me(client, trainer)["id"]
    if side == "trainer":
        r = client.delete(base(cid), headers=trainer)
    else:
        r = client.delete(f"/me/trainers/{trainer_id}", headers=athlete)
    assert r.status_code == 204

    assert client.get(f"{base(cid)}/routines", headers=trainer).status_code == 404
    assert client.get(base(cid), headers=trainer).status_code == 404
    assert client.get("/trainer/clients", headers=trainer).json() == []
    assert client.get("/me/trainers", headers=athlete).json() == []
    # Los datos se quedan con el cliente, con quién los escribió.
    routine = client.get(f"/routines/{rid}", headers=athlete).json()
    assert routine["assignedBy"] == trainer_id
    # Idempotente.
    assert client.delete(base(cid), headers=trainer).status_code == 204

    # Se pueden volver a vincular.
    link(client, trainer, athlete)
    assert client.get(f"{base(cid)}/routines", headers=trainer).status_code == 200


def test_turning_trainer_mode_off_ends_links(client, trainer, athlete, cid):
    invite(client, trainer)
    client.patch("/me", headers=trainer, json={"isTrainer": False})
    assert client.get("/me/trainers", headers=athlete).json() == []
    client.patch("/me", headers=trainer, json={"isTrainer": True})
    assert client.get(base(cid), headers=trainer).status_code == 404
    assert client.get("/trainer/invitations", headers=trainer).json() == []


# --- Rutinas ------------------------------------------------------------------


def test_assign_copies_the_template_and_is_idempotent(client, trainer, athlete, cid):
    template = str(uuid.uuid4())
    items = [
        {"exerciseId": "bench-press", "sets": 4, "reps": 8, "weightKg": 60, "restSeconds": 90,
         "supersetGroup": 1, "alternativeIds": ["db-bench-press"]},
        {"exerciseId": "db-bench-press", "sets": 3, "reps": 12, "restSeconds": 90, "supersetGroup": 1},
    ]
    client.put(f"/routines/{template}", headers=trainer, json=make_routine(name="Pecho", items=items))
    new_id = str(uuid.uuid4())
    body = {"templateId": template, "newId": new_id}

    r = client.post(f"{base(cid)}/routines/assign", headers=trainer, json=body)
    assert r.status_code == 201, r.text
    copy = r.json()
    trainer_id = me(client, trainer)["id"]
    assert copy["id"] == new_id
    assert copy["name"] == "Pecho"
    assert copy["assignedBy"] == trainer_id
    assert copy["sourceRoutineId"] == template
    template_items = client.get(f"/routines/{template}", headers=trainer).json()["items"]
    assert copy["items"] == template_items

    again = client.post(f"{base(cid)}/routines/assign", headers=trainer, json=body)
    assert again.status_code == 200
    assert again.json() == copy

    mine = client.get("/routines", headers=athlete).json()["routines"]
    assert [r["id"] for r in mine] == [new_id]
    # La plantilla sigue siendo solo del entrenador.
    assert client.get(f"/routines/{template}", headers=athlete).status_code == 404
    assert [r["id"] for r in client.get("/routines", headers=trainer).json()["routines"]] == [template]

    # newId ya usado por otra rutina.
    r = client.post(f"{base(cid)}/routines/assign", headers=trainer,
                    json={"templateId": template, "newId": template})
    assert r.status_code == 409
    # Plantilla que no es del entrenador.
    other = str(uuid.uuid4())
    client.put(f"/routines/{other}", headers=athlete, json=make_routine())
    r = client.post(f"{base(cid)}/routines/assign", headers=trainer,
                    json={"templateId": other, "newId": str(uuid.uuid4())})
    assert r.status_code == 404


def test_trainer_crud_on_client_routines(client, trainer, athlete, cid):
    trainer_id = me(client, trainer)["id"]
    rid = str(uuid.uuid4())
    r = client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=make_routine(name="Pierna"))
    assert r.status_code == 200
    assert r.json()["routine"]["assignedBy"] == trainer_id
    assert r.json()["routine"]["sourceRoutineId"] is None

    later = make_routine(name="Pierna pesada", edited_at=now() + timedelta(minutes=1))
    r = client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=later)
    assert r.json()["applied"] is True
    stale = make_routine(name="Vieja", edited_at=now() - timedelta(hours=1))
    assert client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=stale).json()["applied"] is False

    listed = client.get(f"{base(cid)}/routines", headers=trainer).json()["routines"]
    assert [(x["id"], x["name"]) for x in listed] == [(rid, "Pierna pesada")]
    assert client.get(f"{base(cid)}/routines/{rid}", headers=trainer).json()["name"] == "Pierna pesada"
    # La del cliente aparece en su cuenta, no en la del entrenador.
    assert client.get(f"/routines/{rid}", headers=athlete).status_code == 200
    assert client.get(f"/routines/{rid}", headers=trainer).status_code == 404

    since = (now() - timedelta(minutes=5)).isoformat()
    assert client.delete(f"{base(cid)}/routines/{rid}", headers=trainer).status_code == 204
    changes = client.get("/routines", headers=athlete, params={"since": since}).json()["routines"]
    assert changes[0]["id"] == rid and changes[0]["deletedAt"] is not None


def test_trainer_cannot_take_over_client_routines(client, trainer, athlete, cid):
    own = str(uuid.uuid4())
    client.put(f"/routines/{own}", headers=athlete, json=make_routine(name="Mía"))
    # La puede ver...
    assert client.get(f"{base(cid)}/routines/{own}", headers=trainer).json()["name"] == "Mía"
    listed = client.get(f"{base(cid)}/routines", headers=trainer).json()["routines"]
    assert [r["id"] for r in listed] == [own]
    # ...pero no cambiarla ni borrarla.
    edit = make_routine(name="Del entrenador", edited_at=now() + timedelta(minutes=1))
    r = client.put(f"{base(cid)}/routines/{own}", headers=trainer, json=edit)
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "routine_not_assigned_by_trainer"
    r = client.delete(f"{base(cid)}/routines/{own}", headers=trainer)
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "routine_not_assigned_by_trainer"
    routine = client.get(f"/routines/{own}", headers=athlete).json()
    assert (routine["name"], routine["assignedBy"], routine["deletedAt"]) == ("Mía", None, None)

    # Tampoco las que asignó otro entrenador.
    other = auth(register(client, email="otro.entrenador@correo.com", name="Otro"))
    client.patch("/me", headers=other, json={"isTrainer": True})
    link(client, other, athlete)
    theirs = str(uuid.uuid4())
    client.put(f"{base(cid)}/routines/{theirs}", headers=other, json=make_routine())
    r = client.put(f"{base(cid)}/routines/{theirs}", headers=trainer, json=edit)
    assert r.status_code == 403
    assert client.delete(f"{base(cid)}/routines/{theirs}", headers=trainer).status_code == 403
    # Lo que no existe sigue siendo idempotente.
    assert client.delete(f"{base(cid)}/routines/{uuid.uuid4()}", headers=trainer).status_code == 204


def test_client_cannot_edit_assigned_routine_while_linked(client, trainer, athlete, cid):
    rid = str(uuid.uuid4())
    client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=make_routine())

    edit = make_routine(name="Mía", edited_at=now() + timedelta(minutes=1))
    r = client.put(f"/routines/{rid}", headers=athlete, json=edit)
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "routine_managed_by_trainer"
    r = client.delete(f"/routines/{rid}", headers=athlete)
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "routine_managed_by_trainer"

    # Duplicarla es una rutina nueva, suya.
    dup = str(uuid.uuid4())
    r = client.put(f"/routines/{dup}", headers=athlete, json=make_routine(name="Copia"))
    assert r.status_code == 200
    assert r.json()["routine"]["assignedBy"] is None
    # Sus propias rutinas las sigue editando.
    assert client.put(f"/routines/{dup}", headers=athlete, json=edit).status_code == 200

    trainer_id = me(client, trainer)["id"]
    client.delete(f"/me/trainers/{trainer_id}", headers=athlete)
    r = client.put(f"/routines/{rid}", headers=athlete, json=edit)
    assert r.status_code == 200
    assert r.json()["routine"]["name"] == "Mía"
    assert r.json()["routine"]["assignedBy"] == trainer_id
    assert client.delete(f"/routines/{rid}", headers=athlete).status_code == 204


# --- Sesiones -----------------------------------------------------------------


def test_trainer_records_sessions_for_the_client(client, trainer, athlete, cid):
    trainer_id = me(client, trainer)["id"]
    rid = str(uuid.uuid4())
    client.put(f"/routines/{rid}", headers=athlete, json=make_routine())

    session = make_session(routine_id=rid)
    r = client.post(f"{base(cid)}/sessions", headers=trainer, json=session)
    assert r.status_code == 201, r.text
    assert r.json()["session"]["recordedBy"] == trainer_id
    # Reintento del mismo entrenador: no es un conflicto.
    retry = client.post(f"{base(cid)}/sessions", headers=trainer, json=session)
    assert retry.status_code == 200
    assert retry.json()["status"] == "duplicate"
    assert retry.json()["session"] == r.json()["session"]

    # Va a la cuenta del cliente, no a la del entrenador.
    history = client.get("/sessions", headers=athlete).json()["sessions"]
    assert [(s["id"], s["recordedBy"]) for s in history] == [(session["id"], trainer_id)]
    assert client.get("/sessions", headers=trainer).json()["sessions"] == []
    # Por su propia ruta, ese id es de otra cuenta.
    assert client.post("/sessions", headers=trainer, json=session).status_code == 409

    second = make_session()
    bad = make_session(routine_id=str(uuid.uuid4()))
    r = client.post(f"{base(cid)}/sessions/batch", headers=trainer,
                    json={"sessions": [session, second, bad]})
    assert [x["status"] for x in r.json()["results"]] == ["duplicate", "created", "rejected"]

    page = client.get(f"{base(cid)}/sessions", headers=trainer).json()
    assert {s["id"] for s in page["sessions"]} == {session["id"], second["id"]}
    since = (now() - timedelta(minutes=5)).isoformat()
    synced = client.get(f"{base(cid)}/sessions/sync", headers=trainer, params={"since": since}).json()
    assert {s["id"] for s in synced["sessions"]} == {session["id"], second["id"]}
    got = client.get(f"{base(cid)}/sessions/{second['id']}", headers=trainer).json()
    assert got["recordedBy"] == trainer_id
    # El cliente que la grabó él mismo deja recordedBy en null.
    own = make_session()
    assert client.post("/sessions", headers=athlete, json=own).json()["session"]["recordedBy"] is None


def edit_body(reps=5, minutes=1) -> dict:
    return {
        "editedAt": (now() + timedelta(minutes=minutes)).isoformat(),
        "sets": [{"exerciseId": "bench-press", "setNumber": 1, "reps": reps, "weightKg": 50,
                  "completedAt": now().isoformat()}],
    }


def test_client_may_edit_and_delete_trainer_recorded_sessions(client, trainer, athlete, cid):
    first, second = make_session(), make_session()
    client.post(f"{base(cid)}/sessions/batch", headers=trainer, json={"sessions": [first, second]})
    r = client.put(f"/sessions/{first['id']}", headers=athlete, json=edit_body())
    assert r.status_code == 200 and r.json()["applied"] is True
    assert client.delete(f"/sessions/{second['id']}", headers=athlete).status_code == 204
    assert client.get(f"{base(cid)}/sessions/{second['id']}", headers=trainer).status_code == 404


def test_trainer_edits_only_sessions_it_recorded(client, trainer, athlete, cid):
    own = make_session()
    client.post("/sessions", headers=athlete, json=own)
    r = client.put(f"{base(cid)}/sessions/{own['id']}", headers=trainer, json=edit_body())
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "session_not_recorded_by_trainer"
    r = client.delete(f"{base(cid)}/sessions/{own['id']}", headers=trainer)
    assert r.status_code == 403
    assert client.get(f"/sessions/{own['id']}", headers=athlete).json()["sets"][0]["reps"] == 8

    mine = make_session()
    client.post(f"{base(cid)}/sessions", headers=trainer, json=mine)
    r = client.put(f"{base(cid)}/sessions/{mine['id']}", headers=trainer, json=edit_body(reps=3))
    assert r.status_code == 200
    assert r.json()["session"]["sets"][0]["reps"] == 3
    assert client.delete(f"{base(cid)}/sessions/{mine['id']}", headers=trainer).status_code == 204
    # Idempotente y sin revelar nada de lo que no existe.
    assert client.delete(f"{base(cid)}/sessions/{mine['id']}", headers=trainer).status_code == 204
    assert client.delete(f"{base(cid)}/sessions/{uuid.uuid4()}", headers=trainer).status_code == 204


def test_progress_and_summary_through_trainer_routes(client, trainer, athlete, cid):
    start = now() - timedelta(days=2)
    client.post("/sessions", headers=athlete, json=make_session(start=start))
    heavier = make_session(start=now() - timedelta(hours=2), sets=[{
        "exerciseId": "bench-press", "setNumber": 1, "reps": 5, "weightKg": 80,
        "completedAt": now().isoformat()}])
    client.post(f"{base(cid)}/sessions", headers=trainer, json=heavier)

    own = client.get("/exercises/bench-press/progress", headers=athlete).json()
    via = client.get(f"{base(cid)}/exercises/bench-press/progress", headers=trainer).json()
    assert via == own
    assert [p["value"] for p in via["points"]] == [60.0, 80.0]

    summary = client.get(f"{base(cid)}/exercise-summary", headers=trainer).json()
    assert summary == client.get("/me/exercise-summary", headers=athlete).json()
    assert summary[0]["lastWeightKg"] == 80.0
    # El entrenador no tiene historial propio.
    assert client.get("/me/exercise-summary", headers=trainer).json() == []
    r = client.get(f"{base(cid)}/exercises/no-existe/progress", headers=trainer)
    assert r.status_code == 404


# --- Borrar la cuenta del entrenador -----------------------------------------


def test_deleting_the_trainer_account_keeps_client_data(client, trainer, athlete, cid):
    template = str(uuid.uuid4())
    client.put(f"/routines/{template}", headers=trainer, json=make_routine())
    rid = str(uuid.uuid4())
    client.post(f"{base(cid)}/routines/assign", headers=trainer,
                json={"templateId": template, "newId": rid})
    session = make_session()
    client.post(f"{base(cid)}/sessions", headers=trainer, json=session)

    assert client.request("DELETE", "/me", headers=trainer, json={"password": "12345678"}).status_code == 204

    routine = client.get(f"/routines/{rid}", headers=athlete).json()
    assert routine["assignedBy"] is None and routine["sourceRoutineId"] is None
    assert client.get(f"/sessions/{session['id']}", headers=athlete).json()["recordedBy"] is None
    assert client.get("/me/trainers", headers=athlete).json() == []
    edit = make_routine(name="Ya es mía", edited_at=now() + timedelta(minutes=1))
    assert client.put(f"/routines/{rid}", headers=athlete, json=edit).status_code == 200
    with psycopg.connect(TEST_URL) as conn:
        assert conn.execute("SELECT count(*) FROM trainer_clients").fetchone()[0] == 0
        assert conn.execute("SELECT count(*) FROM trainer_invitations").fetchone()[0] == 0


# --- Concurrencia y defensa ---------------------------------------------------


def test_simultaneous_accepts_by_the_same_client_all_succeed(client, trainer, athlete):
    code = invite(client, trainer)["code"]
    with ThreadPoolExecutor(max_workers=4) as pool:
        responses = list(pool.map(
            lambda _: client.post(f"/invitations/{code}/accept", headers=athlete), range(4)))
    assert [r.status_code for r in responses] == [200] * 4
    with psycopg.connect(TEST_URL) as conn:
        assert conn.execute("SELECT count(*) FROM trainer_clients").fetchone()[0] == 1


def test_accept_racing_trainer_mode_off_never_leaves_a_link(client, trainer):
    athletes = [auth(register(client, email=f"a{n}@correo.com")) for n in range(6)]
    for athlete in athletes:
        client.patch("/me", headers=trainer, json={"isTrainer": True})
        code = invite(client, trainer)["code"]
        with ThreadPoolExecutor(max_workers=2) as pool:
            accepted = pool.submit(client.post, f"/invitations/{code}/accept", headers=athlete)
            off = pool.submit(client.patch, "/me", headers=trainer, json={"isTrainer": False})
            assert off.result().status_code == 200
            assert accepted.result().status_code in (200, 404)
        with psycopg.connect(TEST_URL) as conn:
            dangling = conn.execute(
                """
                SELECT count(*) FROM trainer_clients l JOIN users u ON u.id = l.trainer_id
                 WHERE l.ended_at IS NULL AND NOT u.is_trainer
                """
            ).fetchone()[0]
            live = conn.execute(
                """
                SELECT count(*) FROM trainer_invitations i JOIN users u ON u.id = i.trainer_id
                 WHERE i.used_at IS NULL AND NOT u.is_trainer
                """
            ).fetchone()[0]
        assert (dangling, live) == (0, 0)


def test_links_to_someone_no_longer_trainer_do_not_count(client, trainer, athlete, cid):
    rid = str(uuid.uuid4())
    client.put(f"{base(cid)}/routines/{rid}", headers=trainer, json=make_routine())
    # Como si el modo entrenador se hubiera desactivado sin terminar el vínculo.
    with psycopg.connect(TEST_URL, autocommit=True) as conn:
        conn.execute("UPDATE users SET is_trainer = false")
    assert client.get("/me/trainers", headers=athlete).json() == []
    edit = make_routine(name="Mía", edited_at=now() + timedelta(minutes=1))
    assert client.put(f"/routines/{rid}", headers=athlete, json=edit).status_code == 200
    assert client.get(f"{base(cid)}/routines", headers=trainer).status_code == 404


def test_assign_retry_after_the_copy_was_deleted(client, trainer, athlete, cid):
    template = str(uuid.uuid4())
    client.put(f"/routines/{template}", headers=trainer, json=make_routine())
    body = {"templateId": template, "newId": str(uuid.uuid4())}
    assert client.post(f"{base(cid)}/routines/assign", headers=trainer, json=body).status_code == 201
    client.delete(f"{base(cid)}/routines/{body['newId']}", headers=trainer)
    r = client.post(f"{base(cid)}/routines/assign", headers=trainer, json=body)
    assert r.status_code == 410
    assert r.json()["error"]["code"] == "routine_deleted"


def test_invitation_codes_are_stored_as_hmac(client, trainer):
    from app.security import hash_invitation_code

    code = invite(client, trainer)["code"]
    with psycopg.connect(TEST_URL) as conn:
        stored = bytes(conn.execute("SELECT code_hash FROM trainer_invitations").fetchone()[0])
    assert stored == hash_invitation_code(code)
    assert stored != hashlib.sha256(code.encode()).digest()
